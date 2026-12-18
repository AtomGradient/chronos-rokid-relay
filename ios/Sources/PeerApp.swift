// SPDX-License-Identifier: Apache-2.0
// Copyright (c) 2026 AtomGradient. All rights reserved.

#if os(iOS)
#if canImport(RokidRelayCore)
import RokidRelayCore
#endif
import Foundation
import SwiftUI
import UIKit

@MainActor
final class PeerModel: ObservableObject {
    static let shared = PeerModel()

    private var accessory: AccessoryWake?
    private var transfer: Task<Void, Error>?
    private var wakeTask: Task<Void, Never>?
    private var pendingHost: String?

    @Published var status = "准备连接眼镜"
    @Published var generation: Int32 = 0
    @Published var question = "钥匙和工牌最后出现在哪里？"
    @Published var answer: RokidSpatialAnswer?
    @Published var asking = false
    @Published var scope: RokidViewScope = .free
    @Published var windowStart = Date().addingTimeInterval(-3600)
    @Published var windowEnd = Date()
    @Published var issue: String?
    @Published var updated: Date?
    @Published var answerGeneration: Int32 = 0
    @Published var devicePubkeyToken: String = ""

    private let office = OfficeMemory()
    private var transport: PeerTransport?
    private var config: PeerConfig?
    private var pin = ""
    private var localStorePrepared = false
    private var metrics: [String: Any] = ["chronos_kit_version": "0.6.17"]
    private let receiptURL = PeerIdentityStore.documentsDir.appendingPathComponent("peer-metrics.json")
    private var savedAnswerURL: URL?

    init() {
        if let data = try? Data(contentsOf: receiptURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            metrics = obj
        }
    }

    private func record(_ change: [String: Any]) {
        metrics.merge(change) { _, new in new }
        if let bytes = try? JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys]) {
            try? bytes.write(
                to: receiptURL,
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
        }
    }

    func ensureIdentityProvisioned() {
        if devicePubkeyToken.isEmpty,
           let token = try? PeerIdentityStore.ensureDevicePublicKey() {
            devicePubkeyToken = token
        }
    }

    func startAccessory() {
        ensureIdentityProvisioned()
        guard accessory == nil,
              FileManager.default.fileExists(
                  atPath: PeerIdentityStore.documentsDir.appendingPathComponent("rokid-peer.json").path
              ),
              let raw = try? String(contentsOf: PeerIdentityStore.publicKeyFileURL, encoding: .utf8) else {
            return
        }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard RokidRelayCrypto.isValidDevicePubkeyToken(token) else { return }
        accessory = try? AccessoryWake(
            devicePubkeyToken: token,
            hint: { [weak self] in self?.receiveHint($0) },
            status: { [weak self] value in self?.record(["accessory_state": value]) }
        )
    }

    private func receiveHint(_ host: String) {
        pendingHost = host
        guard wakeTask == nil else { return }
        var execution = UIBackgroundTaskIdentifier.invalid
        execution = UIApplication.shared.beginBackgroundTask(withName: "同步眼镜记忆") { [weak self] in
            self?.wakeTask?.cancel()
            if execution != .invalid {
                UIApplication.shared.endBackgroundTask(execution)
                execution = .invalid
            }
        }
        wakeTask = Task {
            defer {
                self.wakeTask = nil
                if execution != .invalid {
                    UIApplication.shared.endBackgroundTask(execution)
                    execution = .invalid
                }
            }
            while let address = self.pendingHost, !Task.isCancelled {
                self.pendingHost = nil
                for attempt in 0..<3 {
                    do {
                        try Task.checkCancellation()
                        try await self.synchronize(host: address, trigger: "accessory")
                        self.record(["accessory_checked_generation": self.generation])
                        break
                    } catch {
                        if Task.isCancelled { return }
                        if attempt < 2 {
                            try? await Task.sleep(nanoseconds: 1_000_000_000)
                        } else {
                            self.record(["accessory_sync_error": error.localizedDescription])
                        }
                    }
                }
            }
        }
    }

    private func prepare() async throws {
        if devicePubkeyToken.isEmpty {
            devicePubkeyToken = try PeerIdentityStore.ensureDevicePublicKey()
        }
        if config == nil {
            let path = PeerIdentityStore.documentsDir.appendingPathComponent("rokid-peer.json")
            guard FileManager.default.fileExists(atPath: path.path) else {
                let incoming = PeerIdentityStore.documentsDir.appendingPathComponent("incoming-portable.v9b")
                let query = PeerIdentityStore.documentsDir.appendingPathComponent("peer-query.json")
                if !localStorePrepared && (
                    FileManager.default.fileExists(atPath: incoming.path) ||
                    FileManager.default.fileExists(atPath: query.path)
                ) {
                    let prior = try await office.prepare(pin: "usb-local")
                    generation = prior?.generation ?? 0
                    pin = "usb-local"
                    localStorePrepared = true
                    savedAnswerURL = PeerIdentityStore.appSupportDir
                        .appendingPathComponent("Rokid-usb-local", isDirectory: true)
                        .appendingPathComponent("last-answer.json")
                    record(["restored_on_launch_generation": generation, "chronos_kit_version": "0.6.17"])
                } else if !localStorePrepared {
                    status = "等待眼镜配对"
                }
                return
            }
            let c = try JSONDecoder().decode(PeerConfig.self, from: Data(contentsOf: path))
            let t = try PeerTransport(
                c,
                devicePubkeyToken: devicePubkeyToken,
                host: UserDefaults.standard.string(forKey: "peer.host." + c.tlsPin)
            )
            let prior = try await office.prepare(pin: c.tlsPin)
            generation = prior?.generation ?? 0
            localStorePrepared = true
            record(["restored_on_launch_generation": generation, "chronos_kit_version": "0.6.17"])

            config = c
            transport = t
            pin = c.tlsPin

            let saved = PeerIdentityStore.appSupportDir
                .appendingPathComponent("Rokid-" + pin, isDirectory: true)
                .appendingPathComponent("last-answer.json")
            savedAnswerURL = saved
            if let data = try? Data(contentsOf: saved),
               let priorAns = try? JSONDecoder().decode(SavedAnswer.self, from: data) {
                answer = priorAns.answer
                answerGeneration = priorAns.generation
                question = priorAns.question
                if let previousScope = RokidViewScope(rawValue: priorAns.scope) {
                    scope = previousScope
                }
                if let start = priorAns.windowStart, let end = priorAns.windowEnd {
                    windowStart = start
                    windowEnd = end
                }
            }
        }
        startAccessory()
    }

    private func synchronize(host: String?, trigger: String) async throws {
        if let operation = transfer {
            do {
                try await operation.value
                if host == nil || transport?.base.host == host { return }
            } catch {
                if host == nil { throw error }
            }
            return try await synchronize(host: host, trigger: trigger)
        }
        let operation = Task {
            defer { self.transfer = nil }
            try await self.prepare()
            guard let c = self.config, let existing = self.transport else { return }
            let candidate: PeerTransport
            if let host, existing.base.host != host {
                candidate = try PeerTransport(c, devicePubkeyToken: self.devicePubkeyToken, host: host)
            } else {
                candidate = existing
            }
            try await self.sync(using: candidate, trigger: trigger)
            if let host {
                self.transport = candidate
                UserDefaults.standard.set(host, forKey: "peer.host." + c.tlsPin)
            }
        }
        transfer = operation
        try await operation.value
    }

    private func processStagedFilesIfPresent() async {
        let fm = FileManager.default
        let incomingURL = PeerIdentityStore.documentsDir.appendingPathComponent("incoming-portable.v9b")
        if fm.fileExists(atPath: incomingURL.path) {
            let start = Date()
            do {
                let bundleData = try Data(contentsOf: incomingURL)
                try? fm.removeItem(at: incomingURL)
                let loaded = try await office.installPortableBundle(bundleData, expectedGeneration: nil)
                generation = loaded.generation
                updated = Date()
                status = "已导入 X25519 Portable Bundle"
                issue = nil
                record([
                    "chronos_kit_version": "0.6.17",
                    "generation": loaded.generation,
                    "transport": "usb_x25519_portable_bundle",
                    "transfer_trigger": "staged_file",
                    "bundle_bytes": bundleData.count,
                    "hot_state_hash": loaded.hotHash,
                    "cold_state_hash": loaded.coldHash,
                    "transfer_and_install_seconds": Date().timeIntervalSince(start),
                    "completed_utc": ISO8601DateFormatter().string(from: Date()),
                    "last_sync_error": "",
                ])
            } catch {
                try? fm.removeItem(at: incomingURL)
                issue = error.localizedDescription
                record(["staged_import_error": error.localizedDescription])
            }
        }

        let queryURL = PeerIdentityStore.documentsDir.appendingPathComponent("peer-query.json")
        if fm.fileExists(atPath: queryURL.path) {
            let answerOutURL = PeerIdentityStore.documentsDir.appendingPathComponent("peer-answer.json")
            do {
                let rawData = try Data(contentsOf: queryURL)
                try? fm.removeItem(at: queryURL)
                let qReq = try JSONDecoder().decode(StagedPeerQuery.self, from: rawData)
                if let scRaw = qReq.scope, let parsedScope = RokidViewScope(rawValue: scRaw) {
                    scope = parsedScope
                }
                let iso = ISO8601DateFormatter()
                if let sStr = qReq.window_start_utc, let sDate = iso.date(from: sStr) {
                    windowStart = sDate
                }
                if let eStr = qReq.window_end_utc, let eDate = iso.date(from: eStr) {
                    windowEnd = eDate
                }
                question = qReq.question
                await ask(qReq.question)
                let outReceipt = StagedPeerAnswerReceipt(
                    version: "0.6.17",
                    request_id: qReq.request_id,
                    generation: answerGeneration > 0 ? answerGeneration : generation,
                    question: qReq.question,
                    scope: scope.rawValue,
                    device_pubkey_token: devicePubkeyToken,
                    answer: answer,
                    error: issue,
                    completed_utc: iso.string(from: Date())
                )
                let encoded = try JSONEncoder().encode(outReceipt)
                try encoded.write(
                    to: answerOutURL,
                    options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
                )
                try? await Task.sleep(nanoseconds: 750_000_000)
                Self.captureLiveWindowScreenshot()
            } catch {
                try? fm.removeItem(at: queryURL)
                record(["staged_query_error": error.localizedDescription])
            }
        }
    }

    private static func captureLiveWindowScreenshot() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first else {
            return
        }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = window.screen.scale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds, format: format)
        let image = renderer.image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        if let png = image.pngData() {
            let outURL = PeerIdentityStore.documentsDir.appendingPathComponent("live-screen-snapshot.png")
            try? png.write(to: outURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    func run() async {
        while !Task.isCancelled {
            do {
                try await prepare()
            } catch {
                issue = error.localizedDescription
                record(["prepare_error": error.localizedDescription])
            }
            await processStagedFilesIfPresent()
            do {
                try await synchronize(host: nil, trigger: "foreground")
            } catch {
                if Task.isCancelled { return }
                if generation > 0 {
                    status = "本机记忆已就绪（无线待机）"
                } else {
                    status = "无线连接待恢复"
                    issue = error.localizedDescription
                }
                record(["last_sync_error": error.localizedDescription, "generation": generation])
            }
            do {
                try await Task.sleep(nanoseconds: 3_000_000_000)
            } catch {
                return
            }
        }
    }

    private func sync(using t: PeerTransport, trigger: String) async throws {
        let remote = try await t.fetchStatus()
        guard remote.generation_id > 0, remote.bundle_bytes > 0 else {
            status = "已连接眼镜（暂无新观测）"
            issue = nil
            return
        }
        let expected = LoadedGeneration(
            generation: remote.generation_id,
            hotHash: remote.hot_sha256,
            coldHash: remote.cold_sha256
        )
        if await office.loaded != expected {
            let start = Date()
            guard generation <= remote.generation_id else {
                throw PeerFailure.message("眼镜返回了更早的学习状态")
            }
            let bundleData = try await t.downloadPortableBundle(
                expectedBytes: remote.bundle_bytes,
                expectedSha256: remote.bundle_sha256
            )
            let loaded = try await office.installPortableBundle(
                bundleData,
                expectedGeneration: remote.generation_id
            )
            generation = loaded.generation
            updated = Date()
            record([
                "generation": generation,
                "transport": "wifi_https_pinned_portable_bundle",
                "peer": t.base.host ?? "",
                "transfer_trigger": trigger,
                "background_at_commit": UIApplication.shared.applicationState == .background,
                "bundle_bytes": bundleData.count,
                "hot_state_hash": loaded.hotHash,
                "cold_state_hash": loaded.coldHash,
                "transfer_and_install_seconds": Date().timeIntervalSince(start),
                "completed_utc": ISO8601DateFormatter().string(from: Date()),
                "last_sync_error": "",
            ])
        }
        generation = max(generation, remote.generation_id)
        status = "已通过 Wi-Fi 同步 Portable Bundle"
        issue = nil
    }

    func ask(_ raw: String) async {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !asking, generation > 0 else { return }
        asking = true
        issue = nil
        let gen = generation
        let selected = scope
        guard selected != .interval || windowStart < windowEnd else {
            issue = "结束时间须晚于开始时间"
            asking = false
            return
        }
        let interval = (selected == .interval) ? DateInterval(start: windowStart, end: windowEnd) : nil
        defer { asking = false }
        do {
            let result = try await office.ask(q, scope: selected, interval: interval)
            answer = result
            answerGeneration = gen
            if let url = savedAnswerURL {
                let data = try JSONEncoder().encode(
                    SavedAnswer(
                        question: q,
                        scope: selected.rawValue,
                        generation: gen,
                        windowStart: interval?.start,
                        windowEnd: interval?.end,
                        answer: result
                    )
                )
                try data.write(
                    to: url,
                    options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
                )
            }
            record([
                "answer_generation": gen,
                "generated_tokens": result.generated_tokens,
                "finish_reason": result.finish_reason,
                "routed_slots": result.routed_slot_count,
                "matched_count": result.matched_count ?? result.routed_slot_count,
                "operator": result.tool_name,
                "answer_time_zone": result.timeZoneIdentifier ?? "",
                "zero_gate_active": result.zero_gate_active,
            ])
        } catch {
            issue = error.localizedDescription
            record(["ask_error": error.localizedDescription])
        }
    }
}

private struct SavedAnswer: Codable {
    let question: String
    let scope: String
    let generation: Int32
    let windowStart: Date?
    let windowEnd: Date?
    let answer: RokidSpatialAnswer
}

private struct StagedPeerQuery: Codable {
    let request_id: String?
    let question: String
    let scope: String?
    let window_start_utc: String?
    let window_end_utc: String?
}

private struct StagedPeerAnswerReceipt: Codable {
    let version: String
    let request_id: String?
    let generation: Int32
    let question: String
    let scope: String
    let device_pubkey_token: String
    let answer: RokidSpatialAnswer?
    let error: String?
    let completed_utc: String
}

@main
struct RokidPeerApp: App {
    @UIApplicationDelegateAdaptor(RokidAppDelegate.self) private var delegate
    @StateObject private var vm = PeerModel.shared

    var body: some Scene {
        WindowGroup {
            PeerScreen(vm: vm)
        }
    }
}

private struct PeerScreen: View {
    @ObservedObject var vm: PeerModel
    @FocusState private var editingQuestion: Bool
    @State private var showCapsule = true
    @Environment(\.scenePhase) private var phase

    private func dismissQuestionKeyboard() {
        editingQuestion = false
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("眼镜记忆接力 (ChronosKit v0.6.17)") {
                    LabeledContent("无线连接", value: vm.status)
                    if vm.generation > 0 {
                        LabeledContent("已接力记忆代际", value: "第 \(vm.generation) 代")
                    }
                    if let d = vm.updated {
                        LabeledContent("同步时刻") { Text(d, style: .time) }
                    }
                    if !vm.devicePubkeyToken.isEmpty {
                        LabeledContent("本机 X25519 公钥", value: "已就绪 (256-bit X25519)")
                    }
                }
                Section("询问眼镜第一视角看到的环境") {
                    Picker("记忆范围", selection: $vm.scope) {
                        ForEach(RokidViewScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if vm.scope == .interval {
                        DatePicker("开始", selection: $vm.windowStart)
                        DatePicker("结束", selection: $vm.windowEnd)
                    }
                    TextField("输入问题（如：钥匙或工牌最后出现在哪？）", text: $vm.question, axis: .vertical)
                        .focused($editingQuestion)
                        .submitLabel(.done)
                        .onSubmit(dismissQuestionKeyboard)
                        .accessibilityIdentifier("vision.question")
                    Button(vm.asking ? "iPhone 本地引擎正在推理…" : "在 iPhone 上零重学提问") {
                        dismissQuestionKeyboard()
                        Task { await vm.ask(vm.question) }
                    }
                    .disabled(vm.asking || vm.generation == 0 || vm.question.isEmpty)
                }
                if let result = vm.answer {
                    Section("回答 · 第 \(vm.answerGeneration) 代") {
                        if let zone = result.timeZoneIdentifier {
                            LabeledContent("回答时区", value: zone)
                        }
                        Text(result.answer).textSelection(.enabled)
                        if !result.display_capsule.isEmpty {
                            DisclosureGroup("查看本次路由引用的空间观测", isExpanded: $showCapsule) {
                                Text(result.display_capsule).font(.footnote)
                            }
                        }
                    }
                }
                if let error = vm.issue {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("视野记忆")
            .toolbar {
                if editingQuestion {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成", action: dismissQuestionKeyboard)
                            .accessibilityLabel("收起键盘")
                            .accessibilityIdentifier("vision.dismissKeyboard")
                    }
                }
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .task(id: phase == .active) {
            if phase == .active {
                await vm.run()
            }
        }
    }
}
#else
import Foundation

@main
struct RokidPeerHostNotice {
    static func main() {
        print("RokidPeer is an iOS 18.0+ application target. Build the arm64 iOS bundle via ./ios/build_ios.sh")
    }
}
#endif

