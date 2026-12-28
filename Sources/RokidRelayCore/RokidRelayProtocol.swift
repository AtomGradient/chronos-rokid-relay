// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
// Copyright (c) 2026 AtomGradient. All rights reserved.

import CryptoKit
import Foundation

public enum RokidRelayError: LocalizedError, Equatable {
    case invalidArgument(String)
    case cryptoFailure(code: Int32, message: String)
    case emptyTimeWindow(String)
    case modelNotFound(String)
    case verificationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArgument(let msg),
             .emptyTimeWindow(let msg),
             .modelNotFound(let msg),
             .verificationFailed(let msg):
            return msg
        case .cryptoFailure(let code, let msg):
            return "\(msg) (rc=\(code))"
        }
    }
}

public enum RokidRelayConstants {
    public static let httpsPort: Int = 47833
    public static let bleEndpointCharacteristicUUID = "BD96BB20-64DA-4632-96DA-3E56F53F9FD7"
    public static let bleWakeDomainPrefix = "rokid.wifi.wake.v1"
    public static let bleL2CAPAuthDomainPrefix = "rokid.relay.ble.l2cap.v1:"
    public static let wifiBearerDomainPrefix = "rokid.relay.wifi.v1:"
    public static let devicePubkeyPrefix = "chrpk1_"
    public static let devicePubkeyTokenLength = 50
    public static let glassesCameraSource = "camera:rokid"
    public static let bleL2CAPMaxBundleBytes = 16 * 1024 * 1024
}

public struct RokidBLEEndpointBeacon: Equatable, Sendable {
    public let l2capPSM: UInt16
    public let generationId: Int32
    public let wifiHost: String?

    public init(l2capPSM: UInt16, generationId: Int32, wifiHost: String?) {
        self.l2capPSM = l2capPSM
        self.generationId = generationId
        self.wifiHost = wifiHost
    }

    public func encode10Bytes() -> Data {
        var out = Data(capacity: 10)
        out.append(UInt8((l2capPSM >> 8) & 0xFF))
        out.append(UInt8(l2capPSM & 0xFF))
        let uGen = UInt32(bitPattern: max(0, generationId))
        out.append(UInt8((uGen >> 24) & 0xFF))
        out.append(UInt8((uGen >> 16) & 0xFF))
        out.append(UInt8((uGen >> 8) & 0xFF))
        out.append(UInt8(uGen & 0xFF))
        if let host = wifiHost, RokidRelayCrypto.isRFC1918OrLinkLocalIPv4(host) {
            let octets = host.split(separator: ".").compactMap { UInt8($0) }
            if octets.count == 4 {
                out.append(contentsOf: octets)
                return out
            }
        }
        out.append(contentsOf: [0, 0, 0, 0])
        return out
    }

    public static func decode(_ data: Data) -> RokidBLEEndpointBeacon? {
        if data.count == 10 {
            let b = [UInt8](data)
            let psm = (UInt16(b[0]) << 8) | UInt16(b[1])
            let rawGen = (UInt32(b[2]) << 24) | (UInt32(b[3]) << 16) | (UInt32(b[4]) << 8) | UInt32(b[5])
            let gen = max(0, Int32(bitPattern: rawGen))
            let ipBytes = Array(b[6..<10])
            var wifi: String? = nil
            if ipBytes != [0, 0, 0, 0] {
                let ip = ipBytes.map(String.init).joined(separator: ".")
                if RokidRelayCrypto.isRFC1918OrLinkLocalIPv4(ip) {
                    wifi = ip
                }
            }
            guard psm > 0 || wifi != nil else { return nil }
            return RokidBLEEndpointBeacon(l2capPSM: psm, generationId: gen, wifiHost: wifi)
        } else if data.count == 4 {
            let ip = Array(data).map(String.init).joined(separator: ".")
            guard RokidRelayCrypto.isRFC1918OrLinkLocalIPv4(ip) else { return nil }
            return RokidBLEEndpointBeacon(l2capPSM: 0, generationId: 0, wifiHost: ip)
        }
        return nil
    }
}

public enum RokidBLEL2CAPStatus: UInt8, Equatable, Sendable {
    case noObservations = 0
    case upToDate = 1
    case bundleFollows = 2
    case error = 0xFF
}

public struct RokidBLEL2CAPResponseHeader: Equatable, Sendable {
    public let status: RokidBLEL2CAPStatus
    public let generationId: Int32
    public let bundleLength: Int
    public let bundleSha256: Data
}

public enum RokidBLEL2CAPWire {
    public static let requestFrameLength = 40
    public static let responseHeaderLength = 48
    public static let clientAckByte: UInt8 = 0x06

    public static func deriveAuthTag28(devicePubkeyToken: String) throws -> Data {
        let trimmed = devicePubkeyToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard RokidRelayCrypto.isValidDevicePubkeyToken(trimmed) else {
            throw RokidRelayError.invalidArgument("Invalid Chronos device pubkey token")
        }
        let digest = SHA256.hash(data: Data((RokidRelayConstants.bleL2CAPAuthDomainPrefix + trimmed).utf8))
        return Data(digest.prefix(28))
    }

    public static func buildSyncRequestFrame(devicePubkeyToken: String, knownGeneration: Int32) throws -> Data {
        let tag = try deriveAuthTag28(devicePubkeyToken: devicePubkeyToken)
        var frame = Data(capacity: requestFrameLength)
        frame.append(contentsOf: [0x52, 0x4B, 0x4C, 0x32]) // "RKL2"
        frame.append(0x01) // SYNC_IF_NEWER
        frame.append(contentsOf: [0x00, 0x00, 0x00])
        let uGen = UInt32(bitPattern: max(0, knownGeneration))
        frame.append(UInt8((uGen >> 24) & 0xFF))
        frame.append(UInt8((uGen >> 16) & 0xFF))
        frame.append(UInt8((uGen >> 8) & 0xFF))
        frame.append(UInt8(uGen & 0xFF))
        frame.append(tag)
        return frame
    }

    public static func parseResponseHeader(_ header: Data) throws -> RokidBLEL2CAPResponseHeader {
        guard header.count == responseHeaderLength else {
            throw RokidRelayError.verificationFailed("蓝牙同步响应头长度不完整")
        }
        let b = [UInt8](header)
        guard b[0] == 0x52, b[1] == 0x4B, b[2] == 0x42, b[3] == 0x32 else { // "RKB2"
            throw RokidRelayError.verificationFailed("蓝牙同步协议标识不匹配")
        }
        guard let status = RokidBLEL2CAPStatus(rawValue: b[4]), status != .error else {
            throw RokidRelayError.verificationFailed("眼镜蓝牙同步返回错误状态")
        }
        let rawGen = (UInt32(b[8]) << 24) | (UInt32(b[9]) << 16) | (UInt32(b[10]) << 8) | UInt32(b[11])
        let rawLen = (UInt32(b[12]) << 24) | (UInt32(b[13]) << 16) | (UInt32(b[14]) << 8) | UInt32(b[15])
        let gen = Int32(bitPattern: rawGen)
        let len = Int(rawLen)
        guard gen >= 0, len >= 0, len <= RokidRelayConstants.bleL2CAPMaxBundleBytes else {
            throw RokidRelayError.verificationFailed("蓝牙同步包大小超出安全上限")
        }
        if status == .bundleFollows && len == 0 {
            throw RokidRelayError.verificationFailed("蓝牙同步包内容为空")
        }
        return RokidBLEL2CAPResponseHeader(
            status: status,
            generationId: gen,
            bundleLength: len,
            bundleSha256: Data(b[16..<48])
        )
    }
}

public enum RokidViewScope: String, CaseIterable, Codable, Sendable {
    case recent = "最近记录"
    case history = "最近一小时"
    case current = "当前视野"
    case interval = "指定时段"
    case free = "自由提问"
}

public struct RokidRelayStatusPayload: Codable, Equatable, Sendable {
    public let generation_id: Int32
    public let bundle_bytes: Int
    public let bundle_sha256: String
    public let hot_sha256: String
    public let cold_sha256: String

    public init(
        generation_id: Int32,
        bundle_bytes: Int,
        bundle_sha256: String,
        hot_sha256: String,
        cold_sha256: String
    ) {
        self.generation_id = generation_id
        self.bundle_bytes = bundle_bytes
        self.bundle_sha256 = bundle_sha256
        self.hot_sha256 = hot_sha256
        self.cold_sha256 = cold_sha256
    }
}

public struct RokidSpatialAnswer: Codable, Equatable, Sendable {
    public let answer: String
    public let display_capsule: String
    public let routed_slot_count: Int
    public let generated_tokens: Int
    public let finish_reason: String
    public let tool_name: String
    public let matched_count: Int?
    public var timeZoneIdentifier: String?
    public let zero_gate_active: Bool
    public let reembedded_count: Int

    public init(
        answer: String,
        display_capsule: String,
        routed_slot_count: Int,
        generated_tokens: Int,
        finish_reason: String,
        tool_name: String,
        matched_count: Int? = nil,
        timeZoneIdentifier: String? = nil,
        zero_gate_active: Bool = false,
        reembedded_count: Int = 0
    ) {
        self.answer = answer
        self.display_capsule = display_capsule
        self.routed_slot_count = routed_slot_count
        self.generated_tokens = generated_tokens
        self.finish_reason = finish_reason
        self.tool_name = tool_name
        self.matched_count = matched_count
        self.timeZoneIdentifier = timeZoneIdentifier
        self.zero_gate_active = zero_gate_active
        self.reembedded_count = reembedded_count
    }
}

public enum RokidRelayCrypto {
    public static func base64URLNoPad(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decodeBase64URL(_ encoded: String) -> Data? {
        var b64 = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem == 1 {
            return nil
        }
        if rem > 0 {
            b64.append(String(repeating: "=", count: 4 - rem))
        }
        return Data(base64Encoded: b64)
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Validates a sovereign `ChronosLearn` device public key token (`chrpk1_<43-char-base64url>` -> 32 non-zero X25519 bytes).
    public static func isValidDevicePubkeyToken(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == RokidRelayConstants.devicePubkeyTokenLength,
              trimmed.hasPrefix(RokidRelayConstants.devicePubkeyPrefix) else {
            return false
        }
        let payload = String(trimmed.dropFirst(RokidRelayConstants.devicePubkeyPrefix.count))
        guard let raw = decodeBase64URL(payload), raw.count == 32 else {
            return false
        }
        return raw.contains(where: { $0 != 0 })
    }

    /// Derives the 16-byte BLE GATT Wake Service UUID matching Android `PeerSyncService.java`:
    /// `SHA256("rokid.wifi.wake.v1" || UTF8(chrpk1_token))[0..<16]`.
    public static func deriveBLEWakeServiceUUIDBytes(devicePubkeyToken: String) throws -> Data {
        let trimmed = devicePubkeyToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidDevicePubkeyToken(trimmed) else {
            throw RokidRelayError.invalidArgument("Invalid Chronos device pubkey token (expected chrpk1_<43-char-base64url>)")
        }
        var hasher = SHA256()
        hasher.update(data: Data(RokidRelayConstants.bleWakeDomainPrefix.utf8))
        hasher.update(data: Data(trimmed.utf8))
        return Data(hasher.finalize().prefix(16))
    }

    /// Derives the pinned-TLS Wi-Fi Bearer authorization header matching Android `LocalRelay.java`:
    /// `"Bearer " + base64url(HMAC-SHA256(key: UTF8(chrpk1_token), msg: "rokid.relay.wifi.v1:" + lower(tlsPin)))`.
    public static func deriveWiFiBearerAuthorization(
        devicePubkeyToken: String,
        tlsPinSha256Hex: String
    ) throws -> String {
        let trimmedKey = devicePubkeyToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let pin = tlsPinSha256Hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard isValidDevicePubkeyToken(trimmedKey) else {
            throw RokidRelayError.invalidArgument("Invalid Chronos device pubkey token")
        }
        guard pin.count == 64, pin.allSatisfy({ $0.isHexDigit }) else {
            throw RokidRelayError.invalidArgument("Invalid 64-hex TLS certificate SHA-256 fingerprint")
        }
        let mac = HMAC<SHA256>.authenticationCode(
            for: Data((RokidRelayConstants.wifiBearerDomainPrefix + pin).utf8),
            using: SymmetricKey(data: Data(trimmedKey.utf8))
        )
        return "Bearer " + base64URLNoPad(Data(mac))
    }

    /// Enforces RFC1918 / RFC3927 local-only IPv4 endpoints (`10/8`, `172.16/12`, `192.168/16`, `169.254/16`)
    /// so paired glasses-to-iPhone sync physically cannot egress to public internet addresses.
    public static func isRFC1918OrLinkLocalIPv4(_ rawHost: String) -> Bool {
        let parts = rawHost.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var octets: [UInt8] = []
        octets.reserveCapacity(4)
        for part in parts {
            guard !part.isEmpty, part.count == 1 || part.first != "0", let v = UInt8(part) else {
                return false
            }
            octets.append(v)
        }
        return octets[0] == 10
            || (octets[0] == 172 && (16...31).contains(octets[1]))
            || (octets[0] == 192 && octets[1] == 168)
            || (octets[0] == 169 && octets[1] == 254)
    }

    public static func generateRandomHex(byteCount: Int = 32) -> String {
        let key = SymmetricKey(size: .init(bitCount: byteCount * 8))
        return key.withUnsafeBytes { Data($0).map { String(format: "%02x", $0) }.joined() }
    }
}
