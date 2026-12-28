// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
// Copyright (c) 2026 AtomGradient. All rights reserved.

import ChronosLearnKit
import Foundation
import RokidRelayCore
import XCTest

final class RokidRelayCoreTests: XCTestCase {
    func testDevicePubkeyBLEWakeUUIDAndLocalNetworkGuards() throws {
        let fm = FileManager.default
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("rokid_relay_test_crypto_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let pub1 = try RelayReceiverEngine.devicePublicKey(keystoreDirURL: tmp)
        let pub2 = try RelayReceiverEngine.devicePublicKey(keystoreDirURL: tmp)
        XCTAssertEqual(pub1, pub2, "devicePublicKey must be idempotent per keystore")
        XCTAssertTrue(RokidRelayCrypto.isValidDevicePubkeyToken(pub1))

        // Invalid token edge cases: empty, wrong prefix, wrong length, all-zero X25519 key, invalid base64url
        XCTAssertFalse(RokidRelayCrypto.isValidDevicePubkeyToken(""))
        XCTAssertFalse(RokidRelayCrypto.isValidDevicePubkeyToken("chrpk1_short"))
        XCTAssertFalse(RokidRelayCrypto.isValidDevicePubkeyToken("chrpk2_" + String(repeating: "B", count: 43)))
        XCTAssertFalse(RokidRelayCrypto.isValidDevicePubkeyToken("chrpk1_" + String(repeating: "A", count: 43)))
        XCTAssertFalse(RokidRelayCrypto.isValidDevicePubkeyToken("chrpk1_" + String(repeating: "*", count: 43)))

        let uuidBytes = try RokidRelayCrypto.deriveBLEWakeServiceUUIDBytes(devicePubkeyToken: pub1)
        XCTAssertEqual(uuidBytes.count, 16)
        XCTAssertThrowsError(try RokidRelayCrypto.deriveBLEWakeServiceUUIDBytes(devicePubkeyToken: "invalid"))

        // Deterministic cross-platform (Android Java <-> iOS Swift) test vector
        let fixedToken = "chrpk1_BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"
        let fixedPin = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        let bearerLower = try RokidRelayCrypto.deriveWiFiBearerAuthorization(
            devicePubkeyToken: fixedToken,
            tlsPinSha256Hex: fixedPin
        )
        let bearerUpper = try RokidRelayCrypto.deriveWiFiBearerAuthorization(
            devicePubkeyToken: fixedToken,
            tlsPinSha256Hex: fixedPin.uppercased()
        )
        XCTAssertEqual(bearerLower, bearerUpper, "TLS pin hex case normalization must produce identical Bearer HMAC")
        XCTAssertTrue(bearerLower.hasPrefix("Bearer "))
        XCTAssertThrowsError(
            try RokidRelayCrypto.deriveWiFiBearerAuthorization(devicePubkeyToken: fixedToken, tlsPinSha256Hex: "abcd")
        )
        XCTAssertThrowsError(
            try RokidRelayCrypto.deriveWiFiBearerAuthorization(
                devicePubkeyToken: fixedToken,
                tlsPinSha256Hex: String(repeating: "z", count: 64)
            )
        )

        // Strict RFC1918 / link-local IPv4 enforcement
        XCTAssertTrue(RokidRelayCrypto.isRFC1918OrLinkLocalIPv4(["172", "20", "10", "2"].joined(separator: ".")))
        XCTAssertTrue(RokidRelayCrypto.isRFC1918OrLinkLocalIPv4(["192", "168", "31", "45"].joined(separator: ".")))
        XCTAssertTrue(RokidRelayCrypto.isRFC1918OrLinkLocalIPv4(["10", "0", "0", "8"].joined(separator: ".")))
        XCTAssertTrue(RokidRelayCrypto.isRFC1918OrLinkLocalIPv4(["169", "254", "12", "3"].joined(separator: ".")))
        XCTAssertFalse(RokidRelayCrypto.isRFC1918OrLinkLocalIPv4(""))
        XCTAssertFalse(RokidRelayCrypto.isRFC1918OrLinkLocalIPv4("8.8.8.8"))
        XCTAssertFalse(RokidRelayCrypto.isRFC1918OrLinkLocalIPv4("127.0.0.1"))
        XCTAssertFalse(RokidRelayCrypto.isRFC1918OrLinkLocalIPv4("172.32.0.1"))
        XCTAssertFalse(RokidRelayCrypto.isRFC1918OrLinkLocalIPv4(["192", "168", "01", "2"].joined(separator: ".")))
    }

    func testPortableBundleExportZeroPlaintextImportAndTamperFailClosed() throws {
        let fm = FileManager.default
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("rokid_relay_test_bundle_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let iphoneKS = tmp.appendingPathComponent("iphone_ks", isDirectory: true)
        let wrongKS = tmp.appendingPathComponent("wrong_ks", isDirectory: true)
        let glassesDir = tmp.appendingPathComponent("glasses_hc", isDirectory: true)
        let iphoneState = tmp.appendingPathComponent("iphone_hc", isDirectory: true)
        let wrongState = tmp.appendingPathComponent("wrong_hc", isDirectory: true)
        let bundleURL = tmp.appendingPathComponent("relay/rokid_gen1.v9b")

        let iphonePubkey = try RelayReceiverEngine.devicePublicKey(keystoreDirURL: iphoneKS)
        _ = try RelayReceiverEngine.devicePublicKey(keystoreDirURL: wrongKS)

        let exportRec = try GlassesSpatialSimulator.captureAndExportPortableBundle(
            glassesStateDir: glassesDir,
            bundleOutURL: bundleURL,
            recipientDevicePubkey: iphonePubkey
        )
        XCTAssertEqual(exportRec.generationId, 1)
        XCTAssertEqual(exportRec.untrustedOverwriteLeaks, 0)
        XCTAssertGreaterThan(exportRec.bundleBytes, 512)

        // 1. Non-recipient device must fail closed with -403
        do {
            let wrongReceiver = try RelayReceiverEngine(
                stateDirURL: wrongState,
                keystoreDirURL: wrongKS
            )
            defer { wrongReceiver.close() }
            XCTAssertThrowsError(try wrongReceiver.importPortableBundle(from: bundleURL, eagerRehydrateIfModelLoaded: false)) { err in
                XCTAssertEqual((err as NSError).code, -403)
            }
        }

        // 2. Corrupted bundle payload must fail closed
        let tamperedURL = tmp.appendingPathComponent("relay/tampered.v9b")
        var rawBytes = try Data(contentsOf: bundleURL)
        let mid = rawBytes.count / 2
        rawBytes[mid] ^= 0x5A
        try rawBytes.write(to: tamperedURL)
        do {
            let tamperReceiver = try RelayReceiverEngine(
                stateDirURL: tmp.appendingPathComponent("tamper_hc", isDirectory: true),
                keystoreDirURL: iphoneKS
            )
            defer { tamperReceiver.close() }
            XCTAssertThrowsError(try tamperReceiver.importPortableBundle(from: tamperedURL, eagerRehydrateIfModelLoaded: false))
        }

        // 3. Legitimate paired receiver imports & introspects spatial memories across reopen without loading LLM
        do {
            let receiver = try RelayReceiverEngine(
                stateDirURL: iphoneState,
                keystoreDirURL: iphoneKS
            )
            defer { receiver.close() }
            let imported = try receiver.importPortableBundle(from: bundleURL, eagerRehydrateIfModelLoaded: false)
            XCTAssertEqual(imported.generationId, 1)
            XCTAssertEqual(imported.hotSha256, exportRec.hotSha256)
            XCTAssertEqual(imported.coldSha256, exportRec.coldSha256)

            // Empty question must fail closed before touching any model
            XCTAssertThrowsError(try receiver.ask("   "))

            let json = try receiver.introspectJSON(limit: 16, offset: 0)
            XCTAssertTrue(json.contains("Key-A7"), "Decrypted receiver state must contain Key-A7 observation")
            XCTAssertTrue(json.contains("8842"), "Decrypted receiver state must contain badge #8842 observation")
            XCTAssertTrue(json.contains("305"), "Decrypted receiver state must contain relocated Room 305 observation")
        }

        // 4. Reopen persisted receiver state in a fresh engine instance
        do {
            let reopened = try RelayReceiverEngine(
                stateDirURL: iphoneState,
                keystoreDirURL: iphoneKS
            )
            defer { reopened.close() }
            XCTAssertEqual(reopened.currentGeneration, 1)
            XCTAssertEqual(reopened.currentDigests.hotSha256, exportRec.hotSha256)
        }
    }

    func testMultiGenerationAdvancementAndStaleRollbackRejection() throws {
        let fm = FileManager.default
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("rokid_relay_test_multigen_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let iphoneKS = tmp.appendingPathComponent("iphone_ks", isDirectory: true)
        let glassesDir = tmp.appendingPathComponent("glasses_hc", isDirectory: true)
        let iphoneState = tmp.appendingPathComponent("iphone_hc", isDirectory: true)
        let gen1Bundle = tmp.appendingPathComponent("gen1.v9b")
        let gen2Bundle = tmp.appendingPathComponent("gen2.v9b")

        try fm.createDirectory(at: glassesDir, withIntermediateDirectories: true)
        let iphonePub = try RelayReceiverEngine.devicePublicKey(keystoreDirURL: iphoneKS)
        let glassesKey = RokidRelayCrypto.generateRandomHex(byteCount: 32)

        do {
            let glasses = try ChronosLearnSession(ownerKey: glassesKey, tier: .max, stateDir: glassesDir.path)
            defer { glasses.close() }
            try glasses.configureColdPaging(enabled: true, maxLruPages: 16, resetCounters: true)
            _ = try glasses.ingestExperienceV2(
                ExperienceV2(
                    source: "camera:rokid",
                    sourceKind: .passiveObserve,
                    observedAtUtc: "2026-12-17T10:00:00Z",
                    topic: "视野实体:desk",
                    text: "Desk A: Sunglasses ×1",
                    observationKind: .stateHead,
                    spatialScope: .localFov,
                    spatialLocus: "scene:desk_a",
                    modality: "vision"
                )
            )
            _ = try glasses.saveGeneration(stateDir: glassesDir.path, generationId: 1)
            try glasses.exportBundle(stateDir: glassesDir.path, to: gen1Bundle.path, recipientDevicePubkey: iphonePub)

            _ = try glasses.ingestExperienceV2(
                ExperienceV2(
                    source: "camera:rokid",
                    sourceKind: .passiveObserve,
                    observedAtUtc: "2026-12-17T10:05:00Z",
                    topic: "视野实体:shelf",
                    text: "Bookshelf B: Titanium thermos ×1",
                    observationKind: .stateHead,
                    spatialScope: .localFov,
                    spatialLocus: "scene:bookshelf_b",
                    modality: "vision"
                )
            )
            _ = try glasses.saveGeneration(stateDir: glassesDir.path, generationId: 2)
            try glasses.exportBundle(stateDir: glassesDir.path, to: gen2Bundle.path, recipientDevicePubkey: iphonePub)
        }

        let receiver = try RelayReceiverEngine(stateDirURL: iphoneState, keystoreDirURL: iphoneKS)
        defer { receiver.close() }

        // Sequential Gen #1 -> Gen #2 advancement while preserving receiver sidecar files
        let sidecarURL = iphoneState.appendingPathComponent("last-answer.json")
        try Data(#"{"cached":true}"#.utf8).write(to: sidecarURL)

        let r1 = try receiver.importPortableBundle(from: gen1Bundle, eagerRehydrateIfModelLoaded: false)
        XCTAssertEqual(r1.generationId, 1)
        XCTAssertTrue((try receiver.introspectJSON()).contains("Sunglasses"))

        let r2 = try receiver.importPortableBundle(from: gen2Bundle, eagerRehydrateIfModelLoaded: false)
        XCTAssertEqual(r2.generationId, 2)
        XCTAssertTrue((try receiver.introspectJSON()).contains("Titanium thermos"))
        XCTAssertTrue(fm.fileExists(atPath: sidecarURL.path), "App sidecar last-answer.json must survive bundle installs")
        XCTAssertFalse(fm.fileExists(atPath: iphoneState.appendingPathComponent(".relay-use-alternate").path))
        XCTAssertFalse(fm.fileExists(atPath: iphoneState.appendingPathComponent(".relay-alternate").path))

        // Idempotent re-import of the same Gen #2 bundle must succeed cleanly without side effects
        let r2Again = try receiver.importPortableBundle(from: gen2Bundle, eagerRehydrateIfModelLoaded: false)
        XCTAssertEqual(r2Again.generationId, 2)
        XCTAssertEqual(r2Again.hotSha256, r2.hotSha256)

        // Attempting to roll back to stale Gen #1 after Gen #2 must fail closed (-409)
        // AND leave live on-disk Gen #2 state 100% intact (no .relay-alternate split-brain or data loss).
        XCTAssertThrowsError(try receiver.importPortableBundle(from: gen1Bundle, eagerRehydrateIfModelLoaded: false)) { err in
            XCTAssertEqual(err as? RokidRelayError, .cryptoFailure(code: -409, message: "Rejected stale portable bundle generation 1 < 2"))
        }
        XCTAssertEqual(receiver.currentGeneration, 2)
        XCTAssertTrue(
            (try receiver.introspectJSON()).contains("Titanium thermos"),
            "Rejected stale Gen #1 import must not clobber active Gen #2 memory"
        )
        XCTAssertFalse(fm.fileExists(atPath: iphoneState.appendingPathComponent(".relay-use-alternate").path))
        XCTAssertFalse(fm.fileExists(atPath: iphoneState.appendingPathComponent(".relay-alternate").path))

        // Reopen in a brand-new RelayReceiverEngine instance and confirm Gen #2 is still active on disk
        let reopened = try RelayReceiverEngine(stateDirURL: iphoneState, keystoreDirURL: iphoneKS)
        defer { reopened.close() }
        XCTAssertEqual(reopened.currentGeneration, 2)
        XCTAssertEqual(reopened.currentDigests.hotSha256, r2.hotSha256)
        XCTAssertTrue((try reopened.introspectJSON()).contains("Titanium thermos"))
    }

    func testKeystoreEnvBindingAndLegacyUnindexedStateQuarantine() throws {
        let fm = FileManager.default
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("rokid_relay_test_unindexed_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer {
            if let entries = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) {
                for entry in entries where entry.lastPathComponent.contains(".legacy_unindexed_bak_") {
                    try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: entry.path)
                    if let sub = try? fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil) {
                        for f in sub {
                            try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o644))], ofItemAtPath: f.path)
                        }
                    }
                }
            }
            try? fm.removeItem(at: tmp)
        }

        let legacyState = tmp.appendingPathComponent("Rokid-legacy", isDirectory: true)
        let iphoneKS = tmp.appendingPathComponent("ChronosKeystore", isDirectory: true)
        try fm.createDirectory(at: legacyState, withIntermediateDirectories: true)

        // Simulate a pre-vault.json raw state directory created with a device-specific key not in iphoneKS
        do {
            let oldKey = RokidRelayCrypto.generateRandomHex(byteCount: 32)
            let rawSess = try ChronosLearnSession(ownerKey: oldKey, tier: .max, stateDir: legacyState.path)
            defer { rawSess.close() }
            _ = try rawSess.saveGeneration(stateDir: legacyState.path, generationId: 7)
        }
        XCTAssertFalse(fm.fileExists(atPath: legacyState.appendingPathComponent("vault.json").path))
        XCTAssertTrue(fm.fileExists(atPath: legacyState.appendingPathComponent("generation_manifest.json").path))

        // Opening RelayReceiverEngine with iphoneKS must quarantine the legacy unindexed state to .legacy_unindexed_bak,
        // bind CHRONOS_KEYSTORE_DIR to iphoneKS, and allow a fresh X25519 Portable Bundle import to succeed cleanly.
        let receiver = try RelayReceiverEngine(stateDirURL: legacyState, keystoreDirURL: iphoneKS)
        defer { receiver.close() }
        XCTAssertEqual(receiver.currentGeneration, 0)
        let envVal = ProcessInfo.processInfo.environment["CHRONOS_KEYSTORE_DIR"]
        XCTAssertEqual(envVal, iphoneKS.path)
        let backups = (try fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil))
            .filter { $0.lastPathComponent.hasPrefix("Rokid-legacy.legacy_unindexed_bak_") }
        XCTAssertEqual(backups.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: backups[0].appendingPathComponent("generation_manifest.json").path))

        let iphonePub = try receiver.devicePublicKey()
        let glassesDir = tmp.appendingPathComponent("glasses_hc", isDirectory: true)
        let bundleURL = tmp.appendingPathComponent("fresh.v9b")
        let exported = try GlassesSpatialSimulator.captureAndExportPortableBundle(
            glassesStateDir: glassesDir,
            bundleOutURL: bundleURL,
            recipientDevicePubkey: iphonePub
        )
        let imported = try receiver.importPortableBundle(from: bundleURL, eagerRehydrateIfModelLoaded: false)
        XCTAssertEqual(imported.generationId, exported.generationId)
    }

    func testBLEL2CAPHotspotFreeBeaconAndFrameCodec() throws {
        // 1. Hotspot-free pure-BLE 10-byte beacon (wifiHost == nil -> 0.0.0.0 on wire)
        let pureBle = RokidBLEEndpointBeacon(l2capPSM: 0x0085, generationId: 7, wifiHost: nil)
        let encPure = pureBle.encode10Bytes()
        XCTAssertEqual(encPure.count, 10)
        XCTAssertEqual(RokidBLEEndpointBeacon.decode(encPure), pureBle)

        // 2. Dual-path BLE L2CAP + LAN Wi-Fi 10-byte beacon
        let lanHost = ["172", "20", "10", "2"].joined(separator: ".")
        let dual = RokidBLEEndpointBeacon(l2capPSM: 0x0092, generationId: 12, wifiHost: lanHost)
        XCTAssertEqual(RokidBLEEndpointBeacon.decode(dual.encode10Bytes()), dual)

        // 3. Legacy 4-byte Wi-Fi-only beacon compatibility & malformed rejection
        XCTAssertEqual(
            RokidBLEEndpointBeacon.decode(Data([172, 20, 10, 2])),
            RokidBLEEndpointBeacon(l2capPSM: 0, generationId: 0, wifiHost: lanHost)
        )
        XCTAssertNil(RokidBLEEndpointBeacon.decode(Data([8, 8, 8, 8])))
        XCTAssertNil(RokidBLEEndpointBeacon.decode(Data(repeating: 0, count: 10)))

        // 4. BLE L2CAP 40-byte request & 48-byte response header validation
        let fixedToken = "chrpk1_BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"
        let req = try RokidBLEL2CAPWire.buildSyncRequestFrame(devicePubkeyToken: fixedToken, knownGeneration: 3)
        XCTAssertEqual(req.count, 40)
        XCTAssertEqual(String(decoding: req.prefix(4), as: UTF8.self), "RKL2")
        XCTAssertEqual(req[11], 3)

        var hdr = Data(repeating: 0, count: 48)
        hdr.replaceSubrange(0..<4, with: Data("RKB2".utf8))
        hdr[4] = RokidBLEL2CAPStatus.bundleFollows.rawValue
        hdr[11] = 4 // generationId = 4
        hdr[14] = 0x01; hdr[15] = 0x00 // bundleLength = 256
        let sha = Data(repeating: 0xAB, count: 32)
        hdr.replaceSubrange(16..<48, with: sha)
        let parsed = try RokidBLEL2CAPWire.parseResponseHeader(hdr)
        XCTAssertEqual(parsed.status, .bundleFollows)
        XCTAssertEqual(parsed.generationId, 4)
        XCTAssertEqual(parsed.bundleLength, 256)
        XCTAssertEqual(parsed.bundleSha256, sha)
    }
}
