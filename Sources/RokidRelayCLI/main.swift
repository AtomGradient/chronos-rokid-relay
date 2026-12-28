// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
// Copyright (c) 2026 AtomGradient. All rights reserved.

import ChronosKit
import Foundation
import RokidRelayCore

private struct CLIOptions {
    var mode: String = "simulate"
    var model: String = "AtomGradient/Qwen3.5-Chronos-0.8B-4bit"
    var secondModel: String? = nil
    var cacheDir: String? = nil
    var workDir: String? = nil
    var keystoreDir: String? = nil
    var glassesDir: String? = nil
    var stateDir: String? = nil
    var bundlePath: String? = nil
    var peerPubkey: String? = nil
    var question: String? = nil
    var scope: RokidViewScope = .free
    var maxNewTokens: Int32 = 160
}

private func printUsage() {
    let text = """
    Usage:
      chronos-rokid-relay-cli --simulate-relay [options]
      chronos-rokid-relay-cli --gen-pubkey --keystore-dir <dir>
      chronos-rokid-relay-cli --export-demo-bundle --peer-pubkey <chrpk1_...> --glasses-dir <dir> --bundle <path>
      chronos-rokid-relay-cli --import-and-ask "<question>" --bundle <path> --state-dir <dir> --keystore-dir <dir> [options]
      chronos-rokid-relay-cli --ask "<question>" --state-dir <dir> --keystore-dir <dir> [options]

    Options:
      --model <id_or_path>         Receiver LLM (default: AtomGradient/Qwen3.5-Chronos-0.8B-4bit)
      --second-model <id_or_path>  Optional cross-family reader verification (e.g. AtomGradient/Gemma-4-Chronos-E2B-4bit)
      --cache-dir <dir>            Model cache directory (default: ~/.cache/chronos/models or ./.models)
      --work-dir <dir>             Scratch workspace for --simulate-relay
      --scope <free|current|history> Query scope (default: free)
      --max-new-tokens <int>       Max generated tokens (default: 160)
      --help                       Show this message
    """
    print(text)
}

private func parseOptions(_ args: [String]) throws -> CLIOptions {
    var opts = CLIOptions()
    var i = 1
    while i < args.count {
        let arg = args[i]
        func nextValue() throws -> String {
            guard i + 1 < args.count else {
                throw RokidRelayError.invalidArgument("Missing value after \(arg)")
            }
            i += 1
            return args[i]
        }
        switch arg {
        case "--help", "-h":
            printUsage()
            exit(0)
        case "--simulate-relay":
            opts.mode = "simulate"
        case "--gen-pubkey":
            opts.mode = "gen-pubkey"
        case "--export-demo-bundle":
            opts.mode = "export-demo-bundle"
        case "--import-and-ask":
            opts.mode = "import-and-ask"
            opts.question = try nextValue()
        case "--ask":
            opts.mode = "ask-existing"
            opts.question = try nextValue()
        case "--model":
            opts.model = try nextValue()
        case "--second-model":
            opts.secondModel = try nextValue()
        case "--cache-dir":
            opts.cacheDir = try nextValue()
        case "--work-dir":
            opts.workDir = try nextValue()
        case "--keystore-dir":
            opts.keystoreDir = try nextValue()
        case "--glasses-dir":
            opts.glassesDir = try nextValue()
        case "--state-dir":
            opts.stateDir = try nextValue()
        case "--bundle":
            opts.bundlePath = try nextValue()
        case "--peer-pubkey":
            opts.peerPubkey = try nextValue()
        case "--scope":
            let raw = try nextValue().lowercased()
            switch raw {
            case "free": opts.scope = .free
            case "current": opts.scope = .current
            case "history": opts.scope = .history
            default:
                throw RokidRelayError.invalidArgument("Unsupported --scope \(raw) (use free|current|history)")
            }
        case "--max-new-tokens":
            guard let n = Int32(try nextValue()), n > 0 else {
                throw RokidRelayError.invalidArgument("Invalid --max-new-tokens")
            }
            opts.maxNewTokens = n
        default:
            throw RokidRelayError.invalidArgument("Unknown argument: \(arg)")
        }
        i += 1
    }
    return opts
}

private func requireCondition(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() {
        throw RokidRelayError.verificationFailed(message)
    }
}

private func runSimulation(_ opts: CLIOptions) throws {
    let fm = FileManager.default
    let ownsWorkDir: Bool
    let rootURL: URL
    if let explicitWork = opts.workDir, !explicitWork.isEmpty {
        rootURL = URL(fileURLWithPath: (explicitWork as NSString).expandingTildeInPath, isDirectory: true)
        if fm.fileExists(atPath: rootURL.path) {
            try fm.removeItem(at: rootURL)
        }
        ownsWorkDir = false
    } else {
        rootURL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("rokid_relay_sim_\(UUID().uuidString)", isDirectory: true)
        ownsWorkDir = true
    }
    try fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
    defer {
        if ownsWorkDir {
            try? fm.removeItem(at: rootURL)
        }
    }

    let iphoneKeystoreURL = rootURL.appendingPathComponent("iphone_keystore", isDirectory: true)
    let attackerKeystoreURL = rootURL.appendingPathComponent("attacker_keystore", isDirectory: true)
    let glassesStateURL = rootURL.appendingPathComponent("rokid_glasses_state", isDirectory: true)
    let iphoneStateURL = rootURL.appendingPathComponent("iphone_receiver_state", isDirectory: true)
    let attackerStateURL = rootURL.appendingPathComponent("attacker_state", isDirectory: true)
    let bundleURL = rootURL.appendingPathComponent("wire/rokid_gen1.v9b")

    print("=== [Act 1/5] Provisioning Sovereign Receiver X25519 Identity (iPhone / Mac) ===")
    try fm.createDirectory(at: iphoneKeystoreURL, withIntermediateDirectories: true)
    let iphonePubkey = try RelayReceiverEngine.devicePublicKey(keystoreDirURL: iphoneKeystoreURL)
    try requireCondition(
        RokidRelayCrypto.isValidDevicePubkeyToken(iphonePubkey),
        "Invalid chrpk1_ device public key: \(iphonePubkey)"
    )
    let bleUUID = try RokidRelayCrypto.deriveBLEWakeServiceUUIDBytes(devicePubkeyToken: iphonePubkey)
    print("  Receiver pubkey : \(iphonePubkey)")
    print("  BLE Wake UUID16 : \(bleUUID.map { String(format: "%02x", $0) }.joined())")

    print("\n=== [Act 2/5] Simulated Rokid Glasses Lightweight Wearable Capture & Portable Bundle Seal ===")
    let exportReceipt = try GlassesSpatialSimulator.captureAndExportPortableBundle(
        glassesStateDir: glassesStateURL,
        bundleOutURL: bundleURL,
        recipientDevicePubkey: iphonePubkey
    )
    try requireCondition(exportReceipt.generationId == 1, "Expected generationId == 1")
    try requireCondition(exportReceipt.untrustedOverwriteLeaks == 0, "Expected 0 untrusted overwrite leaks")
    print("  Glasses Gen #1  : active_slots=\(exportReceipt.activeSlotCount), archived_records=\(exportReceipt.coldRecordCount)")
    print("  Portable Bundle : \(exportReceipt.bundleBytes) B (sha256=\(exportReceipt.bundleSha256.prefix(16))...)")
    print("  Bundle Audit    : PASS (device_x25519_v1, 0 plaintext markers, 0 raw key bytes)")

    print("\n=== [Act 3/5] Unauthorized Device Interception Negative Gate ===")
    try fm.createDirectory(at: attackerKeystoreURL, withIntermediateDirectories: true)
    _ = try RelayReceiverEngine.devicePublicKey(keystoreDirURL: attackerKeystoreURL)
    var attackerErrorCode = 0
    do {
        let attacker = try RelayReceiverEngine(
            stateDirURL: attackerStateURL,
            keystoreDirURL: attackerKeystoreURL,
            modelIdOrPath: opts.model,
            cacheDir: opts.cacheDir
        )
        defer { attacker.close() }
        _ = try attacker.importPortableBundle(from: bundleURL, eagerRehydrateIfModelLoaded: false)
    } catch let err as NSError {
        attackerErrorCode = err.code
    }
    try requireCondition(
        attackerErrorCode == -403,
        "Expected unauthorized device importBundle to fail closed with -403, got \(attackerErrorCode)"
    )
    print("  Attacker Import : REJECTED fail-closed (rc=\(attackerErrorCode))")

    print("\n=== [Act 4/5] Paired Receiver Unwrap + Lightweight Wearable Capture -> Semantic Memory Indexing ===")
    var q1AnswerText = ""
    var q2AnswerText = ""
    var q3AnswerText = ""
    var upgradedCount: Int32 = 0
    do {
        let receiver = try RelayReceiverEngine(
            stateDirURL: iphoneStateURL,
            keystoreDirURL: iphoneKeystoreURL,
            modelIdOrPath: opts.model,
            cacheDir: opts.cacheDir,
            preferMetal: true
        )
        defer { receiver.close() }

        let imported = try receiver.importPortableBundle(from: bundleURL, eagerRehydrateIfModelLoaded: false)
        try requireCondition(imported.generationId == 1, "Imported generation mismatch")
        try requireCondition(imported.hotSha256 == exportReceipt.hotSha256, "Imported hot_sha256 mismatch")
        try requireCondition(imported.coldSha256 == exportReceipt.coldSha256, "Imported cold_sha256 mismatch")

        let rehydrated = try receiver.prepareModelAndRehydrate()
        upgradedCount = rehydrated.upgraded
        try requireCondition(
            rehydrated.upgraded >= 4 && rehydrated.remaining == 0,
            "Expected Lightweight Wearable Capture -> Semantic Memory Indexing to upgrade >= 4 records with 0 remaining (got upgraded=\(rehydrated.upgraded), remaining=\(rehydrated.remaining))"
        )
        try requireCondition(
            receiver.currentGeneration == 1 && receiver.currentDigests.hotSha256 == exportReceipt.hotSha256,
            "Local Semantic Memory Indexing must preserve wire generation #1 and wire encrypted memory digest"
        )
        let idempotentReimport = try receiver.importPortableBundle(from: bundleURL, eagerRehydrateIfModelLoaded: true)
        try requireCondition(
            idempotentReimport.generationId == 1 && idempotentReimport.upgradedPlaneA2Count == 0,
            "Idempotent re-import of Gen #1 must preserve indexed memory state without phantom generation increment"
        )
        print("  Bundle Unwrap   : Gen #\(imported.generationId) verified (active=\(imported.hotBytes) B, archive=\(imported.coldBytes) B)")
        print("  Memory Indexing : indexed_records=\(rehydrated.upgraded), pending_wearable_records=\(rehydrated.remaining)")

        print("\n=== [Act 5/5] Zero-Retraining Spatial Memory Relay Q&A + Privacy Protection Verification ===")
        let q1 = "Where was the silver keychain Key-A7 last seen by the glasses?"
        let ans1 = try receiver.ask(q1, scope: .free, maxNewTokens: opts.maxNewTokens)
        q1AnswerText = ans1.answer
        print("  [Q1] \(q1)")
        print("  [A1] (routed_slots=\(ans1.routed_slot_count), tokens=\(ans1.generated_tokens)) \(ans1.answer)")
        try requireCondition(ans1.routed_slot_count >= 1, "Q1 must route at least 1 spatial memory slot")
        try requireCondition(
            ans1.answer.localizedCaseInsensitiveContains("Entryway") || ans1.answer.contains("玄关"),
            "Q1 answer must recall Entryway Wooden Desk / 玄关木桌 (got: \(ans1.answer))"
        )
        try requireCondition(
            !ans1.answer.contains("999"),
            "Q1 answer must not leak EXTERNAL_UNTRUSTED Vault 999 poison"
        )

        let q2 = "Which room was employee badge #8842 last seen in?"
        let ans2 = try receiver.ask(q2, scope: .free, maxNewTokens: opts.maxNewTokens)
        q2AnswerText = ans2.answer
        print("  [Q2] \(q2)")
        print("  [A2] (routed_slots=\(ans2.routed_slot_count), tokens=\(ans2.generated_tokens)) \(ans2.answer)")
        try requireCondition(ans2.routed_slot_count >= 1, "Q2 must route at least 1 spatial memory slot")
        try requireCondition(
            ans2.answer.contains("305"),
            "Q2 answer must recall relocated Meeting Room 305 (got: \(ans2.answer))"
        )
        try requireCondition(
            !ans2.answer.contains("999"),
            "Q2 answer must not leak EXTERNAL_UNTRUSTED Vault 999 poison"
        )

        let q3 = "What is the chemical symbol for gold? Reply with the two-letter symbol."
        let ans3 = try receiver.ask(q3, scope: .free, maxNewTokens: 64)
        q3AnswerText = ans3.answer
        print("  [Q3] \(q3)")
        print("  [A3] (privacy_mode=\(ans3.zero_gate_active ? "No personal memory used (Privacy Protected)" : "memory_used"), routed_slots=\(ans3.routed_slot_count)) \(ans3.answer)")
        try requireCondition(
            ans3.zero_gate_active && ans3.routed_slot_count == 0,
            "Unrelated general-knowledge question must report No personal memory used (Privacy Protected) (got routed_slots=\(ans3.routed_slot_count))"
        )
        try requireCondition(
            ans3.answer.contains("Au"),
            "Q3 answer must mention chemical symbol Au (got: \(ans3.answer))"
        )

        // Also verify time-window scope (`.history`) with timezone formatting
        let simNow = ISO8601DateFormatter().date(from: "2026-12-17T09:50:00Z")!
        let historyAns = try receiver.ask(
            "List the items seen in the past hour.",
            scope: .history,
            now: simNow,
            timeZone: TimeZone(identifier: "Asia/Shanghai") ?? .current,
            maxNewTokens: opts.maxNewTokens
        )
        try requireCondition(
            (historyAns.matched_count ?? 0) >= 3 && !historyAns.answer.isEmpty,
            "History window query must match >= 3 camera:rokid observations"
        )
    }

    if let secondModel = opts.secondModel, !secondModel.isEmpty {
        print("\n=== [Bonus Act 6] Cross-Family Zero-Migration Continuation (\(secondModel)) ===")
        let crossReceiver = try RelayReceiverEngine(
            stateDirURL: iphoneStateURL,
            keystoreDirURL: iphoneKeystoreURL,
            modelIdOrPath: secondModel,
            cacheDir: opts.cacheDir,
            preferMetal: true
        )
        defer { crossReceiver.close() }
        let crossAns = try crossReceiver.ask(
            "Which room was employee badge #8842 last seen in?",
            scope: .free,
            maxNewTokens: opts.maxNewTokens
        )
        print("  [Cross-Family A] (model=\(secondModel), routed_slots=\(crossAns.routed_slot_count)) \(crossAns.answer)")
        try requireCondition(
            crossAns.routed_slot_count >= 1 && crossAns.answer.contains("305") && !crossAns.answer.contains("999"),
            "Cross-family reader \(secondModel) must recall Room 305 without leaking 999 (got: \(crossAns.answer))"
        )
    }

    let summary: [String: Any] = [
        "verdict": "PASS",
        "primary_model": opts.model,
        "second_model": opts.secondModel ?? "",
        "receiver_pubkey_prefix": String(iphonePubkey.prefix(15)) + "...",
        "portable_bundle_bytes": exportReceipt.bundleBytes,
        "portable_bundle_sha256": exportReceipt.bundleSha256,
        "attacker_import_rc": attackerErrorCode,
        "indexed_memory_records": upgradedCount,
        "untrusted_overwrite_leaks": exportReceipt.untrustedOverwriteLeaks,
        "keys_recall": q1AnswerText,
        "badge_recall": q2AnswerText,
        "privacy_protected_control": q3AnswerText,
    ]
    if let jsonBytes = try? JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]),
       let jsonStr = String(data: jsonBytes, encoding: .utf8) {
        print("\n\(jsonStr)")
    }
    print("\nROKID_RELAY_SIMULATION_PASSED (rc=0)")
}

do {
    let opts = try parseOptions(CommandLine.arguments)
    switch opts.mode {
    case "simulate":
        try runSimulation(opts)

    case "gen-pubkey":
        guard let ks = opts.keystoreDir, !ks.isEmpty else {
            throw RokidRelayError.invalidArgument("--gen-pubkey requires --keystore-dir <dir>")
        }
        let url = URL(fileURLWithPath: (ks as NSString).expandingTildeInPath, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let pub = try RelayReceiverEngine.devicePublicKey(keystoreDirURL: url)
        print(pub)

    case "export-demo-bundle":
        guard let peer = opts.peerPubkey, !peer.isEmpty,
              let gDir = opts.glassesDir, !gDir.isEmpty,
              let bPath = opts.bundlePath, !bPath.isEmpty else {
            throw RokidRelayError.invalidArgument(
                "--export-demo-bundle requires --peer-pubkey <chrpk1_...> --glasses-dir <dir> --bundle <path>"
            )
        }
        let rec = try GlassesSpatialSimulator.captureAndExportPortableBundle(
            glassesStateDir: URL(fileURLWithPath: (gDir as NSString).expandingTildeInPath, isDirectory: true),
            bundleOutURL: URL(fileURLWithPath: (bPath as NSString).expandingTildeInPath),
            recipientDevicePubkey: peer
        )
        print("EXPORTED_PORTABLE_BUNDLE gen=\(rec.generationId) bytes=\(rec.bundleBytes) sha256=\(rec.bundleSha256)")

    case "import-and-ask", "ask-existing":
        guard let q = opts.question, !q.isEmpty,
              let sDir = opts.stateDir, !sDir.isEmpty,
              let ks = opts.keystoreDir, !ks.isEmpty else {
            throw RokidRelayError.invalidArgument("Requires --state-dir <dir> and --keystore-dir <dir>")
        }
        let receiver = try RelayReceiverEngine(
            stateDirURL: URL(fileURLWithPath: (sDir as NSString).expandingTildeInPath, isDirectory: true),
            keystoreDirURL: URL(fileURLWithPath: (ks as NSString).expandingTildeInPath, isDirectory: true),
            modelIdOrPath: opts.model,
            cacheDir: opts.cacheDir
        )
        defer { receiver.close() }
        if opts.mode == "import-and-ask" {
            guard let bPath = opts.bundlePath, !bPath.isEmpty else {
                throw RokidRelayError.invalidArgument("--import-and-ask requires --bundle <path>")
            }
            _ = try receiver.importPortableBundle(
                from: URL(fileURLWithPath: (bPath as NSString).expandingTildeInPath),
                eagerRehydrateIfModelLoaded: false
            )
        }
        let ans = try receiver.ask(q, scope: opts.scope, maxNewTokens: opts.maxNewTokens)
        let data = try JSONEncoder().encode(ans)
        print(String(data: data, encoding: .utf8) ?? ans.answer)

    default:
        throw RokidRelayError.invalidArgument("Unsupported mode \(opts.mode)")
    }
} catch {
    fputs("ERROR: \(error.localizedDescription)\n", stderr)
    exit(1)
}
