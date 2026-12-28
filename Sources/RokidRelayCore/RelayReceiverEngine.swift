// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
// Copyright (c) 2026 AtomGradient. All rights reserved.

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import ChronosInferKit
import ChronosKit
import ChronosLearnKit
import Foundation

public struct RelayImportReport: Sendable, Equatable {
    public let generationId: Int32
    public let hotBytes: UInt64
    public let coldBytes: UInt64
    public let hotSha256: String
    public let coldSha256: String
    public let upgradedPlaneA2Count: Int32
    public let remainingPlaneA1Count: Int32
}

/// Cross-platform (`iOS 18+` & `macOS 14+`) Sovereign Portable Bundle Receiver & Spatial Q&A Engine.
///
/// Powered 100% by public `ChronosKit v0.8.0` (`ChronosBrain` + `ChronosLearnSession` + `ChronosInferSession`):
/// - Provisions a zero-raw-key `chrpk1_<43-char-base64url>` X25519 device identity;
/// - Imports X25519+AEAD Portable Bundles exported by Rokid Glasses (`chronos_learn_export_portable_bundle`);
/// - Performs lazy Lightweight Wearable Capture -> Semantic Memory Indexing (`replayReembed` via `.v9rk` + `captureDualHidden`)
///   so zero-LLM wearable observations integrate directly with the local LLM's semantic memory;
/// - Serializes all Apple Metal GPU operations under a single-flight `computeLock`.
public final class RelayReceiverEngine: @unchecked Sendable {
    public let stateDirURL: URL
    public let keystoreDirURL: URL?
    public let modelIdOrPath: String
    public let cacheDir: String?
    public let stagingDir: String?
    public let preferMetal: Bool
    public let maxSeqTokens: Int32

    private struct WireRelayReceipt: Codable {
        let wire_generation_id: Int32
        let wire_hot_sha256: String
        let wire_cold_sha256: String
        var rehydrated: Bool
    }

    private static let wireReceiptFilename = "relay-wire-receipt.json"

    private let computeLock = NSRecursiveLock()
    private var brain: ChronosBrain?
    private var wireGeneration: Int32 = 0
    private var wireHotSha256: String = ""
    private var wireColdSha256: String = ""
    private var lastReembeddedTotal: Int = 0
    private var needsSemanticIndexing: Bool = false
    private var isClosed: Bool = false

    public init(
        stateDirURL: URL,
        keystoreDirURL: URL? = nil,
        modelIdOrPath: String = ChronosModelLoader.defaultLLMModelId,
        cacheDir: String? = nil,
        stagingDir: String? = nil,
        preferMetal: Bool = true,
        maxSeqTokens: Int32 = 2048
    ) throws {
        self.stateDirURL = stateDirURL
        self.keystoreDirURL = keystoreDirURL
        self.modelIdOrPath = modelIdOrPath
        self.cacheDir = cacheDir
        self.stagingDir = stagingDir
        self.preferMetal = preferMetal
        self.maxSeqTokens = maxSeqTokens

        let fm = FileManager.default
        setenv("TMPDIR", fm.temporaryDirectory.path, 1)
        try fm.createDirectory(at: stateDirURL, withIntermediateDirectories: true)
        if let ks = keystoreDirURL {
            try fm.createDirectory(at: ks, withIntermediateDirectories: true)
            setenv("CHRONOS_KEYSTORE_DIR", ks.path, 1)
        }
        if ChronosMemory.hasPersistedGeneration(in: stateDirURL.path) {
            let hasVaultIndex = fm.fileExists(atPath: stateDirURL.appendingPathComponent("vault.json").path)
            do {
                try restoreMetadataWithoutLoadingLLM()
            } catch let err where !hasVaultIndex && (
                (err as NSError).code == -403 ||
                err.localizedDescription.contains("rc=-403") ||
                String(describing: err).contains("403")
            ) {
                // Pre-Portable-Bundle unindexed raw state copy (no vault.json): move intact to a unique
                // timestamped read-only backup directory (zero deletion) so 100% of historical state is
                // preserved while the receiver engine initializes cleanly for X25519 Portable Bundle imports.
                let stamp = Int(Date().timeIntervalSince1970)
                var backupURL = stateDirURL.deletingLastPathComponent().appendingPathComponent(
                    "\(stateDirURL.lastPathComponent).legacy_unindexed_bak_\(stamp)",
                    isDirectory: true
                )
                if fm.fileExists(atPath: backupURL.path) {
                    backupURL = stateDirURL.deletingLastPathComponent().appendingPathComponent(
                        "\(stateDirURL.lastPathComponent).legacy_unindexed_bak_\(stamp)_\(UUID().uuidString.prefix(8))",
                        isDirectory: true
                    )
                }
                try fm.moveItem(at: stateDirURL, to: backupURL)
                if let items = try? fm.contentsOfDirectory(at: backupURL, includingPropertiesForKeys: [.isRegularFileKey]) {
                    for item in items {
                        try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o444))], ofItemAtPath: item.path)
                    }
                }
                try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o555))], ofItemAtPath: backupURL.path)
                try fm.createDirectory(at: stateDirURL, withIntermediateDirectories: true)
                wireGeneration = 0
                wireHotSha256 = ""
                wireColdSha256 = ""
                needsSemanticIndexing = false
            }
        }
    }

    deinit {
        close()
    }

    public func close() {
        computeLock.lock()
        defer { computeLock.unlock() }
        if isClosed { return }
        isClosed = true
        brain?.close()
        brain = nil
    }

    public var currentGeneration: Int32 {
        computeLock.lock()
        defer { computeLock.unlock() }
        return wireGeneration
    }

    public var currentDigests: (hotSha256: String, coldSha256: String) {
        computeLock.lock()
        defer { computeLock.unlock() }
        return (wireHotSha256, wireColdSha256)
    }

    /// Gets or creates this receiver's sovereign `chrpk1_<43-char-base64url>` X25519 public key token.
    public func devicePublicKey() throws -> String {
        if let ks = keystoreDirURL {
            try FileManager.default.createDirectory(at: ks, withIntermediateDirectories: true)
            setenv("CHRONOS_KEYSTORE_DIR", ks.path, 1)
        }
        return try ChronosBrain.devicePublicKey(keystoreDir: keystoreDirURL)
    }

    public static func devicePublicKey(keystoreDirURL: URL? = nil) throws -> String {
        if let ks = keystoreDirURL {
            try FileManager.default.createDirectory(at: ks, withIntermediateDirectories: true)
            setenv("CHRONOS_KEYSTORE_DIR", ks.path, 1)
        }
        return try ChronosBrain.devicePublicKey(keystoreDir: keystoreDirURL)
    }

    /// Imports an X25519-wrapped Portable Bundle from Rokid Glasses into `stateDirURL`.
    /// Unwraps and validates in an isolated staging directory first so unauthorized (`-403`),
    /// corrupted, or stale (`-409`) bundles fail closed with zero mutation to live `stateDirURL`
    /// or `keystoreDirURL`, and without triggering `.relay-alternate` split-brain directories.
    @discardableResult
    public func importPortableBundle(
        from bundleURL: URL,
        eagerRehydrateIfModelLoaded: Bool = true
    ) throws -> RelayImportReport {
        computeLock.lock()
        defer { computeLock.unlock() }

        guard !isClosed else {
            throw RokidRelayError.invalidArgument("RelayReceiverEngine is closed")
        }

        let fm = FileManager.default
        let stageRoot = fm.temporaryDirectory
            .appendingPathComponent("chronos_relay_import_\(UUID().uuidString)", isDirectory: true)
        let stageStateURL = stageRoot.appendingPathComponent("state", isDirectory: true)
        try fm.createDirectory(at: stageStateURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stageRoot) }

        var stageKeystoreURL: URL? = nil
        if let realKS = keystoreDirURL {
            let ksStage = stageRoot.appendingPathComponent("keystore", isDirectory: true)
            try fm.createDirectory(at: ksStage, withIntermediateDirectories: true)
            if let entries = try? fm.contentsOfDirectory(at: realKS, includingPropertiesForKeys: [.isRegularFileKey]) {
                for entry in entries {
                    let isReg = (try? entry.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                    if isReg {
                        try fm.copyItem(at: entry, to: ksStage.appendingPathComponent(entry.lastPathComponent))
                    }
                }
            }
            stageKeystoreURL = ksStage
        }

        let receipt = try ChronosBrain.importBundle(
            from: bundleURL,
            stateDir: stageStateURL,
            keystoreDir: stageKeystoreURL
        )
        guard receipt.generationId >= wireGeneration else {
            throw RokidRelayError.cryptoFailure(
                code: -409,
                message: "Rejected stale portable bundle generation \(receipt.generationId) < \(wireGeneration)"
            )
        }

        // Idempotent re-import of the exact same wire generation & digests: preserve any existing
        // Semantic Memory Indexing vectors on disk instead of reverting to raw wearable capture state.
        if wireGeneration > 0,
           receipt.generationId == wireGeneration,
           receipt.hotSha256 == wireHotSha256,
           receipt.coldSha256 == wireColdSha256,
           ChronosMemory.hasPersistedGeneration(in: stateDirURL.path) {
            var upgraded: Int32 = 0
            var remaining: Int32 = needsSemanticIndexing ? -1 : 0
            if brain != nil && eagerRehydrateIfModelLoaded && needsSemanticIndexing {
                let activeBrain = try ensureBrainLoadedLocked()
                let reembed = try indexWearableCapturesLocked(activeBrain)
                upgraded = reembed.upgraded
                remaining = reembed.remaining
            }
            return RelayImportReport(
                generationId: wireGeneration,
                hotBytes: receipt.hotBytes,
                coldBytes: receipt.coldBytes,
                hotSha256: wireHotSha256,
                coldSha256: wireColdSha256,
                upgradedPlaneA2Count: upgraded,
                remainingPlaneA1Count: remaining
            )
        }

        // Release any open brain handle on stateDir before atomically installing the new generation.
        let hadOpenBrain = (brain != nil)
        if let existing = brain {
            existing.close()
            brain = nil
        }

        if let ksStage = stageKeystoreURL, let realKS = keystoreDirURL {
            try fm.createDirectory(at: realKS, withIntermediateDirectories: true)
            let stagedKeys = try fm.contentsOfDirectory(at: ksStage, includingPropertiesForKeys: [.isRegularFileKey])
            for item in stagedKeys {
                let isReg = (try? item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                guard isReg else { continue }
                let dst = realKS.appendingPathComponent(item.lastPathComponent)
                if !fm.fileExists(atPath: dst.path) || item.pathExtension == "key" {
                    let tmpDst = realKS.appendingPathComponent(".\(item.lastPathComponent).tmp.\(UUID().uuidString)")
                    try fm.copyItem(at: item, to: tmpDst)
                    _ = try fm.replaceItemAt(dst, withItemAt: tmpDst)
                }
            }
        }

        let wireMeta = WireRelayReceipt(
            wire_generation_id: receipt.generationId,
            wire_hot_sha256: receipt.hotSha256,
            wire_cold_sha256: receipt.coldSha256,
            rehydrated: false
        )
        try writeWireReceipt(wireMeta, in: stageStateURL)
        try installStagedStateDirectoryLocked(from: stageStateURL, generationId: receipt.generationId)

        wireGeneration = receipt.generationId
        wireHotSha256 = receipt.hotSha256
        wireColdSha256 = receipt.coldSha256
        needsSemanticIndexing = true

        var upgraded: Int32 = 0
        var remaining: Int32 = -1
        if hadOpenBrain && eagerRehydrateIfModelLoaded {
            let activeBrain = try ensureBrainLoadedLocked()
            let reembed = try indexWearableCapturesLocked(activeBrain)
            upgraded = reembed.upgraded
            remaining = reembed.remaining
        }

        return RelayImportReport(
            generationId: receipt.generationId,
            hotBytes: receipt.hotBytes,
            coldBytes: receipt.coldBytes,
            hotSha256: receipt.hotSha256,
            coldSha256: receipt.coldSha256,
            upgradedPlaneA2Count: upgraded,
            remainingPlaneA1Count: remaining
        )
    }

    /// Explicitly loads the local LLM + `.v9rk` semantic bridge and upgrades Lightweight Wearable Capture records to Semantic Memory Indexing.
    @discardableResult
    public func prepareModelAndRehydrate() throws -> (upgraded: Int32, remaining: Int32) {
        computeLock.lock()
        defer { computeLock.unlock() }
        let activeBrain = try ensureBrainLoadedLocked()
        return try indexWearableCapturesLocked(activeBrain)
    }

    /// Answers a spatial memory query across all 4 `RokidViewScope` modes with timezone-aware timestamps.
    public func ask(
        _ rawQuestion: String,
        scope: RokidViewScope = .free,
        interval: DateInterval? = nil,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        maxNewTokens: Int32 = 192
    ) throws -> RokidSpatialAnswer {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else {
            throw RokidRelayError.invalidArgument("Question must not be empty")
        }

        computeLock.lock()
        defer { computeLock.unlock() }

        let activeBrain = try ensureBrainLoadedLocked()
        if needsSemanticIndexing {
            _ = try indexWearableCapturesLocked(activeBrain)
        }

        #if os(iOS)
        let allowDiskLcpMemo = false
        #else
        let allowDiskLcpMemo = true
        #endif

        switch scope {
        case .free:
            let ans = try activeBrain.ask(
                question,
                maxNewTokens: maxNewTokens,
                routeMode: .auto,
                maxSlots: 4,
                allowMemoReuse: allowDiskLcpMemo
            )
            let localizedCapsule = Self.localizeUTCTimestamps(in: ans.capsule, timeZone: timeZone)
            return RokidSpatialAnswer(
                answer: ans.text.trimmingCharacters(in: .whitespacesAndNewlines),
                display_capsule: localizedCapsule,
                routed_slot_count: Int(ans.routedSlotCount),
                generated_tokens: Int(ans.inferOutput.generatedTokens),
                finish_reason: ans.inferOutput.finishReason,
                tool_name: ans.zeroGateActive ? "split_prefill_zero_gate" : "chronos_manifold_route_v2",
                matched_count: Int(ans.routedSlotCount),
                timeZoneIdentifier: timeZone.identifier,
                zero_gate_active: ans.zeroGateActive,
                reembedded_count: lastReembeddedTotal
            )

        case .recent, .current, .history, .interval:
            let window: DateInterval
            switch scope {
            case .recent:
                window = DateInterval(start: Date(timeIntervalSince1970: 0), end: now.addingTimeInterval(300.0))
            case .current:
                window = DateInterval(start: now.addingTimeInterval(-5.0), end: now)
            case .history:
                window = DateInterval(start: now.addingTimeInterval(-3600.0), end: now)
            case .interval:
                guard let interval, interval.duration > 0, interval.start <= now else {
                    throw RokidRelayError.invalidArgument("请选择有效的回看时段")
                }
                window = interval
            case .free:
                fatalError("unreachable")
            }

            let matching = try collectWindowObservationsLocked(
                activeBrain,
                source: RokidRelayConstants.glassesCameraSource,
                window: window,
                timeZone: timeZone
            )
            guard !matching.isEmpty else {
                throw RokidRelayError.emptyTimeWindow("所选时间内眼镜没有相关画面记录")
            }

            let limitCount = (scope == .current) ? min(2, matching.count) : min(12, matching.count)
            // Prioritize frames with recognized objects over empty frames so sparse detections are never crowded out.
            let nonEmpty = matching.filter { $0.text != "本帧未检出实体" }
            let emptyOnly = matching.filter { $0.text == "本帧未检出实体" }
            let selected = Array((nonEmpty + emptyOnly).prefix(limitCount))
                .sorted { $0.observedDate > $1.observedDate }
            let capsuleLines = selected.enumerated().map { idx, item in
                "[RECORD #\(idx + 1) | local_time=\(item.localTimeText) | locus=\(item.locus)] \(item.text)"
            }
            let capsule = capsuleLines.joined(separator: "\n")
            let inferOut = try activeBrain.infer.answer(
                question: question,
                routedCapsule: capsule,
                maxNewTokens: max(256, maxNewTokens),
                allowMemoReuse: allowDiskLcpMemo
            )
            return RokidSpatialAnswer(
                answer: inferOut.text.trimmingCharacters(in: .whitespacesAndNewlines),
                display_capsule: capsule,
                routed_slot_count: selected.count,
                generated_tokens: Int(inferOut.generatedTokens),
                finish_reason: inferOut.finishReason,
                tool_name: "chronos_bitemporal_window_v2",
                matched_count: matching.count,
                timeZoneIdentifier: timeZone.identifier,
                zero_gate_active: false,
                reembedded_count: lastReembeddedTotal
            )
        }
    }

    public func introspectJSON(limit: Int32 = 32, offset: Int32 = 0) throws -> String {
        computeLock.lock()
        defer { computeLock.unlock() }
        if let activeBrain = brain {
            return try activeBrain.introspect(includeCold: true, limit: limit, offset: offset)
        }
        let explicitKey = try resolveOwnerKeyFromCustomKeystoreIfPresent()
        let session = try ChronosLearnSession(
            ownerKey: explicitKey,
            tier: .max,
            stateDir: stateDirURL.path
        )
        defer { session.close() }
        try session.configureColdPaging(enabled: true, maxLruPages: 32, resetCounters: false)
        if ChronosMemory.hasPersistedGeneration(in: stateDirURL.path) {
            _ = try session.loadGeneration(stateDir: stateDirURL.path, allowRollback: true)
        }
        return try session.introspect(includeCold: true, limit: limit, offset: offset)
    }

    // MARK: - Internal Helpers

    private func writeWireReceipt(_ receipt: WireRelayReceipt, in dir: URL) throws {
        let data = try JSONEncoder().encode(receipt)
        try data.write(to: dir.appendingPathComponent(Self.wireReceiptFilename), options: .atomic)
    }

    private func readWireReceipt(in dir: URL) -> WireRelayReceipt? {
        let url = dir.appendingPathComponent(Self.wireReceiptFilename)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WireRelayReceipt.self, from: data)
    }

    private func installStagedStateDirectoryLocked(from stageDir: URL, generationId: Int32) throws {
        let fm = FileManager.default
        setenv("TMPDIR", fm.temporaryDirectory.path, 1)
        try fm.createDirectory(at: stateDirURL, withIntermediateDirectories: true)

        // Remove any legacy client relay selector/alternate subdirs so ChronosLearnSession always reads root.
        for relayArtifact in [".relay-use-alternate", ".relay-alternate", ".relay-incoming"] {
            let url = stateDirURL.appendingPathComponent(relayArtifact)
            if fm.fileExists(atPath: url.path) {
                try? fm.removeItem(at: url)
            }
        }

        let stagedItems = try fm.contentsOfDirectory(at: stageDir, includingPropertiesForKeys: [.isRegularFileKey])
        var manifestStageItem: URL? = nil
        for item in stagedItems {
            let name = item.lastPathComponent
            if name.hasPrefix(".relay-") {
                continue
            }
            if name == "generation_manifest.json" {
                manifestStageItem = item
                continue
            }
            let dst = stateDirURL.appendingPathComponent(name)
            let tmpDst = stateDirURL.appendingPathComponent(".\(name).tmp.\(UUID().uuidString)")
            try fm.copyItem(at: item, to: tmpDst)
            _ = try fm.replaceItemAt(dst, withItemAt: tmpDst)
        }

        if let mf = manifestStageItem {
            let dst = stateDirURL.appendingPathComponent("generation_manifest.json")
            let tmpDst = stateDirURL.appendingPathComponent(".generation_manifest.json.tmp.\(UUID().uuidString)")
            try fm.copyItem(at: mf, to: tmpDst)
            _ = try fm.replaceItemAt(dst, withItemAt: tmpDst)
        }

        // Clean up superseded generation shard files while preserving app sidecars (e.g. last-answer.json).
        let activeHotPrefix = "hot_state.gen_\(generationId)."
        let activeColdPrefix = "cold_replay.gen_\(generationId)."
        if let existing = try? fm.contentsOfDirectory(at: stateDirURL, includingPropertiesForKeys: nil) {
            for item in existing {
                let name = item.lastPathComponent
                if name == "generation_manifest.prev.json" {
                    try? fm.removeItem(at: item)
                } else if name.hasPrefix("hot_state.gen_") && !name.hasPrefix(activeHotPrefix) {
                    try? fm.removeItem(at: item)
                } else if name.hasPrefix("cold_replay.gen_") && !name.hasPrefix(activeColdPrefix) {
                    try? fm.removeItem(at: item)
                }
            }
        }
    }

    private func restoreMetadataWithoutLoadingLLM() throws {
        let explicitKey = try resolveOwnerKeyFromCustomKeystoreIfPresent()
        let session = try ChronosLearnSession(
            ownerKey: explicitKey,
            tier: .max,
            stateDir: stateDirURL.path
        )
        defer { session.close() }
        try session.configureColdPaging(enabled: true, maxLruPages: 16, resetCounters: false)
        let loaded = try session.loadGeneration(stateDir: stateDirURL.path, allowRollback: true)
        if let receipt = readWireReceipt(in: stateDirURL),
           receipt.wire_generation_id == loaded.generationId {
            wireGeneration = receipt.wire_generation_id
            wireHotSha256 = receipt.wire_hot_sha256
            wireColdSha256 = receipt.wire_cold_sha256
            needsSemanticIndexing = !receipt.rehydrated
        } else {
            wireGeneration = loaded.generationId
            wireHotSha256 = loaded.hotSha256
            wireColdSha256 = loaded.coldSha256
            needsSemanticIndexing = true
        }
    }

    private func resolveOwnerKeyFromCustomKeystoreIfPresent() throws -> String? {
        guard let ksDir = keystoreDirURL else {
            return nil
        }
        let vaultURL = stateDirURL.appendingPathComponent("vault.json")
        guard FileManager.default.fileExists(atPath: vaultURL.path) else {
            return nil
        }
        let data = try Data(contentsOf: vaultURL)
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let vaultId = obj["vault_id"] as? String,
              !vaultId.isEmpty else {
            throw RokidRelayError.cryptoFailure(code: -403, message: "Malformed vault.json in receiver stateDir")
        }
        let keyFile = ksDir.appendingPathComponent("\(vaultId).key")
        guard FileManager.default.fileExists(atPath: keyFile.path) else {
            throw RokidRelayError.cryptoFailure(
                code: -403,
                message: "Vault key \(vaultId) not found in receiver keystore"
            )
        }
        let secret = try String(contentsOf: keyFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty else {
            throw RokidRelayError.cryptoFailure(code: -403, message: "Empty vault key in receiver keystore")
        }
        return secret
    }

    private struct ResolvedModelPaths {
        let modelDir: String
        let v9rkPath: String?
        let v9ekPath: String?
        let v9ppPath: String?
    }

    private func resolveLocalOrPretrainedModel() throws -> ResolvedModelPaths {
        let fm = FileManager.default
        let slug = modelIdOrPath.split(separator: "/").last.map(String.init) ?? modelIdOrPath

        var roots: [URL] = []
        for explicit in [stagingDir, cacheDir] {
            if let s = explicit?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                roots.append(URL(fileURLWithPath: (s as NSString).expandingTildeInPath, isDirectory: true))
            }
        }
        let cwd = fm.currentDirectoryPath
        if !cwd.isEmpty && cwd != "/" {
            roots.append(URL(fileURLWithPath: cwd, isDirectory: true).appendingPathComponent(".models", isDirectory: true))
        }
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            roots.append(docs)
            roots.append(docs.appendingPathComponent("models", isDirectory: true))
        }
        let home = NSHomeDirectory()
        roots.append(URL(fileURLWithPath: "\(home)/.cache/chronos/models", isDirectory: true))

        let directURL = URL(fileURLWithPath: (modelIdOrPath as NSString).expandingTildeInPath)
        var candidates: [URL] = [directURL]
        for root in roots {
            candidates.append(root.appendingPathComponent(slug, isDirectory: true))
            let altSlug = slug.replacingOccurrences(of: "-Chronos-", with: "-")
            if altSlug != slug {
                candidates.append(root.appendingPathComponent(altSlug, isDirectory: true))
            }
        }

        for dir in candidates {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue,
                  fm.fileExists(atPath: dir.appendingPathComponent("config.json").path) else {
                continue
            }
            let realDir = dir.resolvingSymlinksInPath()
            let v9rkURL = dir.appendingPathComponent(ChronosModelLoader.defaultV9rkFilename)
            let v9rk = fm.fileExists(atPath: v9rkURL.path) ? v9rkURL.resolvingSymlinksInPath().path : nil
            let v9ppURL = dir.appendingPathComponent(ChronosModelLoader.defaultV9ppFilename)
            let v9pp = fm.fileExists(atPath: v9ppURL.path) ? v9ppURL.resolvingSymlinksInPath().path : nil

            var v9ek: String? = nil
            for ekCand in [
                dir.appendingPathComponent(ChronosModelLoader.defaultV9ekFilename),
                dir.deletingLastPathComponent().appendingPathComponent(ChronosModelLoader.defaultV9ekFilename),
            ] where fm.fileExists(atPath: ekCand.path) {
                v9ek = ekCand.resolvingSymlinksInPath().path
                break
            }
            return ResolvedModelPaths(modelDir: realDir.path, v9rkPath: v9rk, v9ekPath: v9ek, v9ppPath: v9pp)
        }

        let resolved = try ChronosModelLoader.resolvePretrained(
            modelId: modelIdOrPath,
            stagingDir: stagingDir,
            cacheDir: cacheDir
        )
        return ResolvedModelPaths(
            modelDir: resolved.weightsPath,
            v9rkPath: resolved.v9rkPath,
            v9ekPath: resolved.v9ekPath,
            v9ppPath: resolved.v9ppPath
        )
    }

    private func ensureBrainLoadedLocked() throws -> ChronosBrain {
        if let existing = brain {
            return existing
        }
        let paths = try resolveLocalOrPretrainedModel()
        let explicitKey = try resolveOwnerKeyFromCustomKeystoreIfPresent()
        #if os(iOS)
        let enableSplit = false
        #else
        let enableSplit = true
        #endif
        let opened = try ChronosBrain(
            modelPath: paths.modelDir,
            v9rkPath: paths.v9rkPath,
            v9ekPath: paths.v9ekPath,
            stateDir: stateDirURL.path,
            ownerKey: explicitKey,
            tier: .max,
            capsuleFormat: .structuredAntiBleed,
            maxSeqTokens: maxSeqTokens,
            preferMetal: preferMetal,
            autoSave: false,
            enableSplitPrefill: enableSplit
        )
        // Configure explicit deterministic greedy decoding for factual spatial recall.
        try? opened.infer.configureSampling(
            temperature: 0.0,
            topP: 1.0,
            topK: 1,
            repeatPenalty: 1.05,
            disableThinking: true
        )
        brain = opened
        return opened
    }

    private func indexWearableCapturesLocked(_ activeBrain: ChronosBrain) throws -> (upgraded: Int32, remaining: Int32) {
        let learnInfo = try activeBrain.learn.info()
        let inferInfo = try activeBrain.infer.info()
        guard learnInfo.hasV9rkBridge, inferInfo.hiddenSize > 0, learnInfo.v9rkDem == inferInfo.hiddenSize else {
            needsSemanticIndexing = false
            return (0, 0)
        }

        var totalUpgraded: Int32 = 0
        var lastRemaining: Int32 = 0
        for _ in 0..<8 {
            let out = try activeBrain.learn.replayReembed(
                maxReembedRecords: 32,
                callbackDVec: inferInfo.hiddenSize,
                idlePhaseLevel: 1
            ) { items, dVec in
                let dim = Int(dVec)
                var e0Batch = [Float](repeating: 0.0, count: items.count * dim)
                var hmBatch = [Float](repeating: 0.0, count: items.count * dim)
                for (idx, item) in items.enumerated() {
                    let tap = try activeBrain.infer.captureDualHidden(text: item.text)
                    e0Batch.replaceSubrange((idx * dim)..<((idx + 1) * dim), with: tap.e0.prefix(dim))
                    hmBatch.replaceSubrange((idx * dim)..<((idx + 1) * dim), with: tap.hm.prefix(dim))
                }
                return (e0: e0Batch, hm: hmBatch)
            }
            let stepUpgraded = out.upgradedHotCount + out.upgradedColdCount
            totalUpgraded += stepUpgraded
            lastRemaining = out.remainingPlaneA1Count
            if out.remainingPlaneA1Count == 0 || stepUpgraded == 0 {
                break
            }
        }

        if totalUpgraded > 0 {
            let targetGen = max(1, wireGeneration)
            let saved = try activeBrain.save(stateDir: stateDirURL.path, generationId: targetGen)
            if wireGeneration == 0 {
                wireGeneration = saved.generationId
                wireHotSha256 = saved.hotSha256
                wireColdSha256 = saved.coldSha256
            }
            lastReembeddedTotal += Int(totalUpgraded)
        }
        needsSemanticIndexing = (lastRemaining > 0)
        if wireGeneration > 0 {
            try? writeWireReceipt(
                WireRelayReceipt(
                    wire_generation_id: wireGeneration,
                    wire_hot_sha256: wireHotSha256,
                    wire_cold_sha256: wireColdSha256,
                    rehydrated: !needsSemanticIndexing
                ),
                in: stateDirURL
            )
        }
        return (totalUpgraded, lastRemaining)
    }

    private struct WindowObservation {
        let observedDate: Date
        let localTimeText: String
        let locus: String
        let text: String
    }

    private func collectWindowObservationsLocked(
        _ activeBrain: ChronosBrain,
        source: String,
        window: DateInterval,
        timeZone: TimeZone
    ) throws -> [WindowObservation] {
        var collected: [WindowObservation] = []
        var seenOids = Set<String>()
        var offset: Int32 = 0
        let pageSize: Int32 = 64

        let localFmt = DateFormatter()
        localFmt.locale = Locale(identifier: "en_US_POSIX")
        localFmt.timeZone = timeZone
        localFmt.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"

        while true {
            let json = try activeBrain.introspect(sourceFilter: source, includeCold: true, limit: pageSize, offset: offset)
            guard let root = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
                  let page = root["memories_page"] as? [String: Any],
                  let items = page["items"] as? [[String: Any]],
                  !items.isEmpty else {
                break
            }

            for row in items {
                let rowSource = (row["source"] as? String) ?? ""
                if !source.isEmpty && rowSource != source {
                    continue
                }
                let oid = (row["origin_event_id"] as? String) ?? UUID().uuidString
                if !seenOids.insert(oid).inserted {
                    continue
                }
                let text = ((row["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty {
                    continue
                }
                let rawTs = (row["observed_at_utc"] as? String)
                    ?? (row["timestamp_utc"] as? String)
                    ?? (row["valid_start"] as? String)
                    ?? ""
                guard let obsDate = Self.parseISO8601Date(rawTs) else {
                    continue
                }
                let rawEnd = (row["valid_end"] as? String) ?? ""
                let endDate = Self.parseISO8601Date(rawEnd) ?? obsDate
                let effectiveEnd = max(obsDate, endDate)
                let overlaps = (obsDate <= window.end) && (effectiveEnd >= window.start)
                if overlaps {
                    let locus = (row["spatial_locus"] as? String) ?? "scene:rokid_fov"
                    collected.append(
                        WindowObservation(
                            observedDate: obsDate,
                            localTimeText: localFmt.string(from: obsDate),
                            locus: locus,
                            text: text
                        )
                    )
                }
            }

            if items.count < Int(pageSize) {
                break
            }
            offset += Int32(items.count)
        }

        collected.sort { $0.observedDate > $1.observedDate }
        return collected
    }

    private static func parseISO8601Date(_ raw: String) -> Date? {
        if raw.isEmpty || raw == "INF" || raw == "+INF" {
            return nil
        }
        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f1.date(from: raw) {
            return d
        }
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        return f2.date(from: raw)
    }

    private static func localizeUTCTimestamps(in text: String, timeZone: TimeZone) -> String {
        guard !text.isEmpty else { return text }
        let pattern = #"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return text
        }
        let localFmt = DateFormatter()
        localFmt.locale = Locale(identifier: "en_US_POSIX")
        localFmt.timeZone = timeZone
        localFmt.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"

        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        if matches.isEmpty { return text }

        var output = text
        for match in matches.reversed() {
            let token = ns.substring(with: match.range)
            if let date = parseISO8601Date(token),
               let swiftRange = Range(match.range, in: output) {
                output.replaceSubrange(swiftRange, with: "\(localFmt.string(from: date)) (\(token))")
            }
        }
        return output
    }
}
