// SPDX-License-Identifier: Apache-2.0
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
    public static let wifiBearerDomainPrefix = "rokid.relay.wifi.v1:"
    public static let devicePubkeyPrefix = "chrpk1_"
    public static let devicePubkeyTokenLength = 50
    public static let glassesCameraSource = "camera:rokid"
}

public enum RokidViewScope: String, CaseIterable, Codable, Sendable {
    case free = "自由提问"
    case current = "当前视野"
    case history = "最近一小时"
    case interval = "指定时段"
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
