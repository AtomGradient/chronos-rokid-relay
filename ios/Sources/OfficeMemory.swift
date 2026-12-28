// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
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

/// Pure `ChronosKit v0.8.0` iPhone companion memory actor.
///
/// Wraps `RelayReceiverEngine` (`ChronosBrain` + `ChronosLearnSession` + `ChronosInferSession`)
/// with zero private C/C++ headers, storing On-Device Encrypted Memory generations under iOS `ApplicationSupport`
/// (`FileProtectionType.completeUntilFirstUserAuthentication`, excluded from iCloud backups).
actor OfficeMemory {
    private var engine: RelayReceiverEngine?
    private(set) var loaded: LoadedGeneration?

    deinit {
        engine?.close()
    }

    /// Executes heavy C++ `ChronosBrain` / `libchronos_infer` / `libchronos_learn` work on a dedicated
    /// 8 MiB stack thread rather than Swift Concurrency's 512 KiB cooperative thread stack.
    private static func runOn8MBStack<T: Sendable>(
        _ work: @Sendable @escaping () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let thread = Thread {
                let result = Result { try work() }
                continuation.resume(with: result)
            }
            thread.name = "com.atomgradient.rokidpeer.engine-8mb"
            thread.stackSize = 8 * 1024 * 1024
            thread.qualityOfService = .userInitiated
            thread.start()
        }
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

    func prepare(pin: String) async throws -> LoadedGeneration? {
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

        let stateDir = dir
        let ksDir = PeerIdentityStore.keystoreDir
        let modelSpec = Self.resolveOnDeviceModelSpec()
        let docsPath = PeerIdentityStore.documentsDir.path

        let receiver = try await Self.runOn8MBStack {
            try RelayReceiverEngine(
                stateDirURL: stateDir,
                keystoreDirURL: ksDir,
                modelIdOrPath: modelSpec,
                cacheDir: docsPath,
                preferMetal: false,
                maxSeqTokens: 1536
            )
        }
        self.engine = receiver
        let gen = receiver.currentGeneration
        if gen > 0 {
            let d = receiver.currentDigests
            self.loaded = LoadedGeneration(generation: gen, hotHash: d.hotSha256, coldHash: d.coldSha256)
        }
        return self.loaded
    }

    func installPortableBundle(_ bundleBytes: Data, expectedGeneration: Int32? = nil) async throws -> LoadedGeneration {
        guard let receiver = engine else {
            throw PeerFailure.message("还没准备好，请稍后再试")
        }
        if let expectedGeneration {
            guard expectedGeneration >= (loaded?.generation ?? 0) else {
                throw PeerFailure.message("收到的记录比手机上的更旧，已忽略")
            }
        }

        let stagingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rokid_incoming_\(UUID().uuidString).v9b")
        try bundleBytes.write(
            to: stagingURL,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
        defer { try? FileManager.default.removeItem(at: stagingURL) }

        let report = try await Self.runOn8MBStack {
            try receiver.importPortableBundle(
                from: stagingURL,
                eagerRehydrateIfModelLoaded: true
            )
        }
        let state = LoadedGeneration(
            generation: report.generationId,
            hotHash: report.hotSha256,
            coldHash: report.coldSha256
        )
        self.loaded = state
        return state
    }

    func ask(_ question: String, scope: RokidViewScope, interval: DateInterval?) async throws -> RokidSpatialAnswer {
        guard let receiver = engine else {
            throw PeerFailure.message("等待眼镜配对")
        }
        let now = Date()
        let tz = TimeZone.current
        let effectiveQuestion: String
        if scope == .free {
            effectiveQuestion = question
        } else {
            effectiveQuestion = "你是配对的 Rokid 眼镜视野记忆助手。请严格依据提供的眼镜画面记录用简明中文直接回答（说明观测时间、检测到的具体物品与数量；若记录中没有用户问到的物品，或均为本帧未检出实体，请直接如实说明眼镜画面记录中暂未拍到该物品，严禁编造任何影视小说剧情或猜测）：\(question)"
        }
        let ans = try await Self.runOn8MBStack {
            try receiver.ask(
                effectiveQuestion,
                scope: scope,
                interval: interval,
                now: now,
                timeZone: tz,
                maxNewTokens: 384
            )
        }
        guard ans.generated_tokens > 0, !ans.finish_reason.isEmpty else {
            throw PeerFailure.message("这次没有得到回答，请再问一次")
        }
        return ans
    }
}
#endif
