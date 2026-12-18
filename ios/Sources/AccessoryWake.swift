// SPDX-License-Identifier: Apache-2.0
// Copyright (c) 2026 AtomGradient. All rights reserved.

#if os(iOS)
#if canImport(RokidRelayCore)
import RokidRelayCore
#endif
import CoreBluetooth
import Foundation
import UIKit

/// Paired Rokid Glasses announce newly committed generations and their current RFC1918 Wi-Fi IPv4 address over BLE.
/// BLE carries zero observations, zero On-Device Encrypted Memory bundles, zero keys, and zero prompts.
@MainActor
final class AccessoryWake: NSObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    private let serviceID: CBUUID
    private let endpointID = CBUUID(string: RokidRelayConstants.bleEndpointCharacteristicUUID)
    private let hint: (String) -> Void
    private let status: (String) -> Void
    private var central: CBCentralManager!
    private var peer: CBPeripheral?

    init(devicePubkeyToken: String, hint: @escaping (String) -> Void, status: @escaping (String) -> Void) throws {
        let uuidBytes = try RokidRelayCrypto.deriveBLEWakeServiceUUIDBytes(devicePubkeyToken: devicePubkeyToken)
        self.serviceID = CBUUID(data: uuidBytes)
        self.hint = hint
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
        discover(p)
    }

    private func discover(_ p: CBPeripheral) {
        p.delegate = self
        p.discoverServices([serviceID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        peer = nil
        scan()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        peer = nil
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
        p.setNotifyValue(true, for: c)
        p.readValue(for: c)
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        if c.uuid == endpointID && c.isNotifying {
            status("subscribed")
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard error == nil, c.uuid == endpointID, let data = c.value, data.count == 4 else { return }
        let ip = Array(data).map(String.init).joined(separator: ".")
        guard RokidRelayCrypto.isRFC1918OrLinkLocalIPv4(ip) else { return }
        hint(ip)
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
