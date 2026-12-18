// SPDX-License-Identifier: Apache-2.0
// Copyright (c) 2026 AtomGradient. All rights reserved.

#if os(iOS)
#if canImport(RokidRelayCore)
import RokidRelayCore
#endif
import Foundation

struct LoadedGeneration: Equatable {
    let generation: Int32
    let hotHash: String
    let coldHash: String
}

/// Pure `ChronosKit v0.6.17` iPhone companion memory actor.
///
/// Wraps `RelayReceiverEngine` (`ChronosBrain` + `ChronosLearnSession` + `ChronosInferSession`)
/// with zero private C/C++ headers, storing encrypted `H/C` generations under iOS `ApplicationSupport`
/// (`FileProtectionType.completeUntilFirstUserAuthentication`, excluded from iCloud backups).
actor OfficeMemory {
    private var engine: RelayReceiverEngine?
    private(set) var loaded: LoadedGeneration?

    deinit {
        engine?.close()
    }

    private static func resolveOnDeviceModelSpec() -> String {
        let docs = PeerIdentityStore.documentsDir
        let fm = FileManager.default
        let candidates = [
            "Qwen3.5-Chronos-2B-4bit",
            "Qwen3.5-2B-4bit",
            "Qwen3.5-Chronos-0.8B-4bit",
            "Gemma-4-Chronos-E2B-4bit",
        ]
        for slug in candidates {
            let dir = docs.appendingPathComponent(slug, isDirectory: true)
            if fm.fileExists(atPath: dir.appendingPathComponent("config.json").path) {
                return dir.path
            }
        }
        return docs.appendingPathComponent("Qwen3.5-Chronos-2B-4bit", isDirectory: true).path
    }

    func prepare(pin: String) throws -> LoadedGeneration? {
        if let existing = engine {
            let gen = existing.currentGeneration
            if gen > 0 {
                let d = existing.currentDigests
                loaded = LoadedGeneration(generation: gen, hotHash: d.hotSha256, coldHash: d.coldSha256)
            }
            return loaded
        }

        var dir = PeerIdentityStore.appSupportDir.appendingPathComponent("Rokid-" + pin, isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try dir.setResourceValues(values)

        let receiver = try RelayReceiverEngine(
            stateDirURL: dir,
            keystoreDirURL: PeerIdentityStore.keystoreDir,
            modelIdOrPath: Self.resolveOnDeviceModelSpec(),
            cacheDir: PeerIdentityStore.documentsDir.path,
            preferMetal: true
        )
        self.engine = receiver
        let gen = receiver.currentGeneration
        if gen > 0 {
            let d = receiver.currentDigests
            self.loaded = LoadedGeneration(generation: gen, hotHash: d.hotSha256, coldHash: d.coldSha256)
        }
        return self.loaded
    }

    func installPortableBundle(_ bundleBytes: Data, expectedGeneration: Int32? = nil) throws -> LoadedGeneration {
        guard let receiver = engine else {
            throw PeerFailure.message("学习核尚未初始化")
        }
        if let expectedGeneration {
            guard expectedGeneration >= (loaded?.generation ?? 0) else {
                throw PeerFailure.message("拒绝旧一代学习状态")
            }
        }

        let stagingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rokid_incoming_\(UUID().uuidString).v9b")
        try bundleBytes.write(
            to: stagingURL,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
        defer { try? FileManager.default.removeItem(at: stagingURL) }

        let report = try receiver.importPortableBundle(
            from: stagingURL,
            eagerRehydrateIfModelLoaded: true
        )
        let state = LoadedGeneration(
            generation: report.generationId,
            hotHash: report.hotSha256,
            coldHash: report.coldSha256
        )
        self.loaded = state
        return state
    }

    func ask(_ question: String, scope: RokidViewScope, interval: DateInterval?) throws -> RokidSpatialAnswer {
        guard let receiver = engine else {
            throw PeerFailure.message("等待眼镜配对")
        }
        let ans = try receiver.ask(
            question,
            scope: scope,
            interval: interval,
            now: Date(),
            timeZone: .current,
            maxNewTokens: 192
        )
        guard ans.generated_tokens > 0, !ans.finish_reason.isEmpty else {
            throw PeerFailure.message("生成回执缺失")
        }
        return ans
    }
}
#endif
