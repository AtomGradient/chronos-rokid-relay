// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
// Copyright (c) 2026 AtomGradient. All rights reserved.

#if os(iOS)
#if canImport(RokidRelayCore)
import RokidRelayCore
#endif
import CoreBluetooth
import CryptoKit
import Darwin
import Foundation
import UIKit

enum BLEL2CAPSyncOutcome: Sendable {
    case noObservations
    case upToDate(generationId: Int32)
    case bundle(generationId: Int32, data: Data)
}

/// Automatic hotspot-free BLE discovery & L2CAP stream transport between paired Rokid Glasses and iPhone.
/// Advertises/discovers the `chrpk1`-derived GATT service in the background, reads the 10-byte
/// `{l2capPSM, generationId, optionalWifiIPv4}` beacon, and transfers X25519-encrypted `.v9b` bundles
/// directly over BLE L2CAP Connection-Oriented Channels without requiring Wi-Fi or Personal Hotspot.
@MainActor
final class AccessoryWake: NSObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    private let devicePubkeyToken: String
    private let serviceID: CBUUID
    private let endpointID = CBUUID(string: RokidRelayConstants.bleEndpointCharacteristicUUID)
    private let onBeacon: (RokidBLEEndpointBeacon) -> Void
    private let status: (String) -> Void
    private var central: CBCentralManager!
    private var peer: CBPeripheral?
    private var endpointChar: CBCharacteristic?
    private var pendingL2CAPOpen: CheckedContinuation<CBL2CAPChannel, Error>?
    private var openTimeoutWork: DispatchWorkItem?

    private(set) var latestBeacon: RokidBLEEndpointBeacon?

    var isBLEConnected: Bool {
        peer?.state == .connected
    }

    init(
        devicePubkeyToken: String,
        onBeacon: @escaping (RokidBLEEndpointBeacon) -> Void,
        status: @escaping (String) -> Void
    ) throws {
        let trimmed = devicePubkeyToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let uuidBytes = try RokidRelayCrypto.deriveBLEWakeServiceUUIDBytes(devicePubkeyToken: trimmed)
        self.devicePubkeyToken = trimmed
        self.serviceID = CBUUID(data: uuidBytes)
        self.onBeacon = onBeacon
        self.status = status
        super.init()
        self.central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [
                CBCentralManagerOptionRestoreIdentifierKey: "com.atomgradient.rokidpeer.accessory.v1",
                CBCentralManagerOptionShowPowerAlertKey: false,
            ]
        )
    }

    func refreshEndpointBeacon() {
        if let p = peer, p.state == .connected, let ch = endpointChar {
            p.readValue(for: ch)
        } else if central.state == .poweredOn, peer == nil {
            scan()
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if let peer, peer.state == .connected {
                discover(peer)
            } else if let peer {
                central.connect(peer)
            } else {
                scan()
            }
        case .unauthorized:
            status("permission")
        case .poweredOff:
            status("off")
        default:
            break
        }
    }

    private func scan() {
        guard central.state == .poweredOn, !central.isScanning else { return }
        status("searching")
        central.scanForPeripherals(withServices: [serviceID])
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        if let devices = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
           let p = devices.first {
            peer = p
            p.delegate = self
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover p: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard peer == nil else { return }
        peer = p
        p.delegate = self
        central.stopScan()
        central.connect(p)
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        status("connected")
        discover(p)
    }

    private func discover(_ p: CBPeripheral) {
        p.delegate = self
        p.discoverServices([serviceID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        failPendingL2CAP(PeerFailure.message("蓝牙连接眼镜失败，正在自动重试"))
        peer = nil
        endpointChar = nil
        latestBeacon = nil
        scan()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        failPendingL2CAP(PeerFailure.message("眼镜蓝牙连接已断开，正在自动重连"))
        peer = nil
        endpointChar = nil
        latestBeacon = nil
        scan()
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let service = p.services?.first(where: { $0.uuid == serviceID }) else {
            central.cancelPeripheralConnection(p)
            return
        }
        p.discoverCharacteristics([endpointID], for: service)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil, let c = service.characteristics?.first(where: { $0.uuid == endpointID }) else {
            central.cancelPeripheralConnection(p)
            return
        }
        endpointChar = c
        p.setNotifyValue(true, for: c)
        p.readValue(for: c)
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        if c.uuid == endpointID && c.isNotifying {
            status("subscribed")
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard error == nil, c.uuid == endpointID, let data = c.value,
              let beacon = RokidBLEEndpointBeacon.decode(data) else {
            return
        }
        latestBeacon = beacon
        onBeacon(beacon)
    }

    func peripheral(_ p: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: Error?) {
        openTimeoutWork?.cancel()
        openTimeoutWork = nil
        guard let cont = pendingL2CAPOpen else { return }
        pendingL2CAPOpen = nil
        if let error {
            cont.resume(throwing: error)
        } else if let channel {
            cont.resume(returning: channel)
        } else {
            cont.resume(throwing: PeerFailure.message("无法打开眼镜蓝牙数据通道"))
        }
    }

    private func failPendingL2CAP(_ error: Error) {
        openTimeoutWork?.cancel()
        openTimeoutWork = nil
        if let cont = pendingL2CAPOpen {
            pendingL2CAPOpen = nil
            cont.resume(throwing: error)
        }
    }

    private func openChannel(psm: UInt16) async throws -> CBL2CAPChannel {
        guard let p = peer, p.state == .connected, psm > 0 else {
            throw PeerFailure.message("眼镜蓝牙尚未就绪")
        }
        if pendingL2CAPOpen != nil {
            throw PeerFailure.message("蓝牙通道正在传输中")
        }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<CBL2CAPChannel, Error>) in
            self.pendingL2CAPOpen = cont
            let timeout = DispatchWorkItem { [weak self] in
                self?.failPendingL2CAP(PeerFailure.message("打开眼镜蓝牙通道超时"))
            }
            self.openTimeoutWork = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 7.0, execute: timeout)
            p.openL2CAPChannel(CBL2CAPPSM(psm))
        }
    }

    func fetchBundleOverL2CAP(psm: UInt16, knownGeneration: Int32) async throws -> BLEL2CAPSyncOutcome {
        let reqFrame = try RokidBLEL2CAPWire.buildSyncRequestFrame(
            devicePubkeyToken: devicePubkeyToken,
            knownGeneration: knownGeneration
        )
        let channel = try await openChannel(psm: psm)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                // Keep `channel` strongly retained for the entire stream transfer lifetime!
                let retainedChannel = channel
                guard let inStream = retainedChannel.inputStream,
                      let outStream = retainedChannel.outputStream else {
                    continuation.resume(throwing: PeerFailure.message("眼镜蓝牙读写流不可用"))
                    return
                }
                inStream.open()
                outStream.open()
                defer {
                    inStream.close()
                    outStream.close()
                }
                do {
                    try Self.writeAll(outStream, data: reqFrame, timeoutSec: 8.0)
                    let hdrData = try Self.readExact(
                        inStream,
                        count: RokidBLEL2CAPWire.responseHeaderLength,
                        timeoutSec: 12.0
                    )
                    let hdr = try RokidBLEL2CAPWire.parseResponseHeader(hdrData)
                    switch hdr.status {
                    case .noObservations:
                        try? Self.writeAll(outStream, data: Data([RokidBLEL2CAPWire.clientAckByte]), timeoutSec: 1.5)
                        continuation.resume(returning: .noObservations)
                    case .upToDate:
                        try? Self.writeAll(outStream, data: Data([RokidBLEL2CAPWire.clientAckByte]), timeoutSec: 1.5)
                        continuation.resume(returning: .upToDate(generationId: hdr.generationId))
                    case .bundleFollows:
                        let payload = try Self.readExact(inStream, count: hdr.bundleLength, timeoutSec: 40.0)
                        try? Self.writeAll(outStream, data: Data([RokidBLEL2CAPWire.clientAckByte]), timeoutSec: 1.5)
                        let digest = Data(SHA256.hash(data: payload))
                        guard digest == hdr.bundleSha256 else {
                            throw PeerFailure.message("蓝牙画面记录完整性校验失败，将自动重试")
                        }
                        continuation.resume(returning: .bundle(generationId: hdr.generationId, data: payload))
                    case .error:
                        throw PeerFailure.message("眼镜蓝牙同步返回错误")
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private nonisolated static func writeAll(_ stream: OutputStream, data: Data, timeoutSec: TimeInterval) throws {
        let deadline = CFAbsoluteTimeGetCurrent() + timeoutSec
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var sent = 0
            while sent < data.count {
                if CFAbsoluteTimeGetCurrent() > deadline {
                    throw PeerFailure.message("蓝牙发送请求超时")
                }
                if stream.streamStatus == .error || stream.streamStatus == .closed {
                    throw stream.streamError ?? PeerFailure.message("蓝牙发送通道已关闭")
                }
                if stream.hasSpaceAvailable {
                    let n = stream.write(base.advanced(by: sent), maxLength: data.count - sent)
                    if n > 0 {
                        sent += n
                        continue
                    } else if n < 0 {
                        throw stream.streamError ?? PeerFailure.message("蓝牙写入失败")
                    }
                }
                Darwin.usleep(4_000)
            }
        }
    }

    private nonisolated static func readExact(_ stream: InputStream, count: Int, timeoutSec: TimeInterval) throws -> Data {
        guard count > 0 else { return Data() }
        let deadline = CFAbsoluteTimeGetCurrent() + timeoutSec
        var out = Data(count: count)
        var got = 0
        try out.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            while got < count {
                if CFAbsoluteTimeGetCurrent() > deadline {
                    throw PeerFailure.message("蓝牙接收画面记录超时")
                }
                if stream.hasBytesAvailable {
                    let n = stream.read(base.advanced(by: got), maxLength: count - got)
                    if n > 0 {
                        got += n
                        continue
                    } else if n == 0 && (stream.streamStatus == .atEnd || stream.streamStatus == .closed) {
                        throw PeerFailure.message("蓝牙传输提前结束（已收 \(got)/\(count) 字节）")
                    } else if n < 0 {
                        throw stream.streamError ?? PeerFailure.message("蓝牙读取失败")
                    }
                } else if stream.streamStatus == .atEnd || stream.streamStatus == .closed {
                    throw PeerFailure.message("蓝牙通道已断开（已收 \(got)/\(count) 字节）")
                } else if stream.streamStatus == .error {
                    throw stream.streamError ?? PeerFailure.message("蓝牙通道异常")
                }
                Darwin.usleep(4_000)
            }
        }
        return out
    }
}

@MainActor
final class RokidAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        PeerModel.shared.startAccessory()
        return true
    }
}
#endif
