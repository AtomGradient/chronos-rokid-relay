// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
// Copyright (c) 2026 AtomGradient. All rights reserved.

#if os(iOS)
import Darwin
#if canImport(RokidRelayCore)
import RokidRelayCore
#endif
import Foundation

enum PeerFailure: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let s) = self { return s }
        return nil
    }
}

enum PeerIdentityStore {
    static var documentsDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var appSupportDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    static var keystoreDir: URL {
        appSupportDir.appendingPathComponent("ChronosKeystore", isDirectory: true)
    }

    static var publicKeyFileURL: URL {
        documentsDir.appendingPathComponent("receiver.chrpk")
    }

    /// Provisions or loads the iPhone's sovereign `chrpk1_<43-char-base64url>` X25519 identity
    /// under `ApplicationSupport/ChronosKeystore` (protected until first unlock & excluded from cloud backups)
    /// and publishes only the public token to `Documents/receiver.chrpk` for USB pairing with Rokid Glass3.
    static func ensureDevicePublicKey() throws -> String {
        let fm = FileManager.default
        var ksDir = keystoreDir
        try fm.createDirectory(
            at: ksDir,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try ksDir.setResourceValues(values)
        setenv("CHRONOS_KEYSTORE_DIR", ksDir.path, 1)

        let token = try RelayReceiverEngine.devicePublicKey(keystoreDirURL: ksDir)
        guard RokidRelayCrypto.isValidDevicePubkeyToken(token) else {
            throw PeerFailure.message("加密配对信息生成失败，请重新打开应用")
        }
        try Data((token + "\n").utf8).write(
            to: publicKeyFileURL,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
        return token
    }
}
#endif
