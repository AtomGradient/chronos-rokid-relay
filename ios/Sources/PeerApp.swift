// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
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
    private var pendingBeacon: RokidBLEEndpointBeacon?

    @Published var status = "正在通过蓝牙自动寻找眼镜…"
    @Published var generation: Int32 = 0
    @Published var question = "眼镜最近在视野里看到了哪些物品？"
    @Published var answer: RokidSpatialAnswer?
    @Published var asking = false
    @Published var scope: RokidViewScope = .recent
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
    private var metrics: [String: Any] = ["chronos_kit_version": "0.8.0"]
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
        guard accessory == nil else { return }
        let token: String
        if !devicePubkeyToken.isEmpty {
            token = devicePubkeyToken
        } else if let raw = try? String(contentsOf: PeerIdentityStore.publicKeyFileURL, encoding: .utf8) {
            token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            return
        }
        guard RokidRelayCrypto.isValidDevicePubkeyToken(token) else { return }
        accessory = try? AccessoryWake(
            devicePubkeyToken: token,
            onBeacon: { [weak self] beacon in self?.receiveBeacon(beacon) },
            status: { [weak self] value in
                guard let self else { return }
                self.record(["accessory_state": value])
                if value == "connected" || value == "subscribed" {
                    if self.generation == 0 && self.status.contains("寻找") {
                        self.status = "蓝牙已连接眼镜，正在同步…"
                    }
                } else if value == "off" {
                    self.issue = "请开启 iPhone 蓝牙以自动连接眼镜"
                } else if value == "permission" {
                    self.issue = "请在系统设置中允许「视野记忆」使用蓝牙"
                }
            }
        )
    }

    private func receiveBeacon(_ beacon: RokidBLEEndpointBeacon) {
        pendingBeacon = beacon
        guard wakeTask == nil else { return }
        var execution = UIBackgroundTaskIdentifier.invalid
        execution = UIApplication.shared.beginBackgroundTask(withName: "蓝牙同步眼镜记忆") { [weak self] in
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
            while let nextBeacon = self.pendingBeacon, !Task.isCancelled {
                self.pendingBeacon = nil
                for attempt in 0..<3 {
                    do {
                        try Task.checkCancellation()
                        try await self.synchronize(beacon: nextBeacon, trigger: "ble_accessory")
                        self.record(["accessory_checked_generation": self.generation])
                        break
                    } catch {
                        if Task.isCancelled { return }
                        if attempt < 2 {
                            try? await Task.sleep(nanoseconds: 900_000_000)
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
        if !localStorePrepared {
            let path = PeerIdentityStore.documentsDir.appendingPathComponent("rokid-peer.json")
            if FileManager.default.fileExists(atPath: path.path),
               let c = try? JSONDecoder().decode(PeerConfig.self, from: Data(contentsOf: path)),
               let t = try? PeerTransport(
                   c,
                   devicePubkeyToken: devicePubkeyToken,
                   host: UserDefaults.standard.string(forKey: "peer.host." + c.tlsPin)
               ) {
                config = c
                transport = t
                pin = c.tlsPin
            } else {
                pin = "ble-" + String(devicePubkeyToken.suffix(12))
            }

            let prior = try await office.prepare(pin: pin)
            generation = prior?.generation ?? 0
            localStorePrepared = true
            record(["restored_on_launch_generation": generation, "chronos_kit_version": "0.8.0"])

            let saved = PeerIdentityStore.appSupportDir
                .appendingPathComponent("Rokid-" + pin, isDirectory: true)
                .appendingPathComponent("last-answer.json")
            savedAnswerURL = saved
            if let data = try? Data(contentsOf: saved),
               let priorAns = try? JSONDecoder().decode(SavedAnswer.self, from: data),
               !(priorAns.answer.zero_gate_active && priorAns.question == "钥匙和工牌最后出现在哪里？") {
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

    private func synchronize(beacon: RokidBLEEndpointBeacon?, trigger: String) async throws {
        if let operation = transfer {
            try? await operation.value
            if beacon == nil { return }
        }
        let operation = Task {
            defer { self.transfer = nil }
            try await self.prepare()
            let effBeacon = beacon ?? self.accessory?.latestBeacon

            // 1. Primary Hotspot-Free Path: BLE L2CAP Connection-Oriented Channel
            if let acc = self.accessory, acc.isBLEConnected, let psm = effBeacon?.l2capPSM, psm > 0 {
                if let bGen = effBeacon?.generationId, bGen > 0, bGen <= self.generation {
                    self.status = "蓝牙已连接 · 已同步眼镜最新画面记录"
                    self.issue = nil
                    return
                }
                let start = Date()
                let outcome = try await acc.fetchBundleOverL2CAP(psm: psm, knownGeneration: self.generation)
                switch outcome {
                case .noObservations:
                    self.status = "蓝牙已连接眼镜（戴上眼镜拍到物品后自动同步）"
                    self.issue = nil
                case .upToDate(let g):
                    self.generation = max(self.generation, g)
                    self.status = g > 0 ? "蓝牙已连接 · 已同步眼镜最新画面记录" : "蓝牙已连接眼镜（暂无新画面）"
                    self.issue = nil
                case .bundle(let g, let bundleData):
                    let loaded = try await self.office.installPortableBundle(bundleData, expectedGeneration: g)
                    self.generation = loaded.generation
                    self.updated = Date()
                    self.status = "蓝牙已同步眼镜最新画面记录"
                    self.issue = nil
                    self.record([
                        "generation": self.generation,
                        "transport": "ble_l2cap_x25519_portable_bundle",
                        "ble_l2cap_psm": Int(psm),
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
                return
            }

            // 2. Optional Wi-Fi / LAN Acceleration Path (only attempted if glasses advertised an active Wi-Fi IPv4)
            let wifiHost = effBeacon?.wifiHost
            if let c = self.config, let existing = self.transport,
               (wifiHost != nil || self.accessory?.isBLEConnected != true) {
                // Skip dead Wi-Fi probe when BLE is scanning and no Wi-Fi hint was announced unless user explicitly configured LAN
                if let host = wifiHost {
                    let candidate = (existing.base.host == host)
                        ? existing
                        : try PeerTransport(c, devicePubkeyToken: self.devicePubkeyToken, host: host)
                    try await self.sync(using: candidate, trigger: trigger)
                    self.transport = candidate
                    UserDefaults.standard.set(host, forKey: "peer.host." + c.tlsPin)
                    return
                }
            }

            self.accessory?.refreshEndpointBeacon()
            if self.generation > 0 {
                self.status = "画面记录已就绪（蓝牙靠近眼镜自动同步）"
            } else {
                self.status = "正在通过蓝牙自动寻找眼镜…"
            }
            self.issue = nil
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
                status = "已同步眼镜最新画面记录"
                issue = nil
                record([
                    "chronos_kit_version": "0.8.0",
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
                    version: "0.8.0",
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
                try await synchronize(beacon: nil, trigger: "foreground")
            } catch {
                if Task.isCancelled { return }
                if generation > 0 {
                    status = "画面记录已就绪（蓝牙靠近眼镜自动同步）"
                } else {
                    status = "正在通过蓝牙自动连接眼镜…"
                    issue = error.localizedDescription
                }
                record(["last_sync_error": error.localizedDescription, "generation": generation])
            }
            do {
                try await Task.sleep(nanoseconds: 4_000_000_000)
            } catch {
                return
            }
        }
    }

    private func sync(using t: PeerTransport, trigger: String) async throws {
        let remote = try await t.fetchStatus()
        guard remote.generation_id > 0, remote.bundle_bytes > 0 else {
            status = "已连接眼镜（暂无新画面）"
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
                throw PeerFailure.message("眼镜发来的记录比手机上的更旧，已忽略")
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
        status = "已同步眼镜最新画面记录"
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

private extension RokidViewScope {
    /// Everyday wording shown on screen; `rawValue` stays the stable protocol value.
    var displayName: String {
        switch self {
        case .recent: return "最近拍到的"
        case .history: return "最近一小时"
        case .current: return "刚刚看到的"
        case .interval: return "自选时段"
        case .free: return "通用自由问答"
        }
    }
}

/// Turns the glasses' structured observation lines into plain, readable rows for the screen.
private enum ObservationDisplay {
    static let emptyFrameText = "本帧未检出实体"

    static func friendlyEntity(_ text: String) -> String {
        text == emptyFrameText ? "眼前暂无可识别的物品" : text
    }

    /// Returns (rows with recognized items, number of frames without recognizable items).
    static func rows(from capsule: String) -> (items: [String], emptyFrames: Int) {
        var items: [String] = []
        var empty = 0
        for rawLine in capsule.split(separator: "\n") {
            let line = String(rawLine)
            guard line.hasPrefix("[RECORD"), let close = line.firstIndex(of: "]") else { continue }
            let header = line[line.startIndex..<close]
            let body = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
            var clock = ""
            if let r = header.range(of: "local_time=") {
                let rest = header[r.upperBound...]
                let value = rest.split(separator: "|").first.map(String.init) ?? String(rest)
                let parts = value.trimmingCharacters(in: .whitespaces).split(separator: " ")
                if parts.count >= 2 { clock = String(parts[1]) }
            }
            if body == emptyFrameText {
                empty += 1
            } else if !body.isEmpty {
                items.append(clock.isEmpty ? body : "\(clock)  \(body)")
            }
        }
        return (items, empty)
    }

    static func answerText(_ raw: String) -> AttributedString {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: raw, options: opts)) ?? AttributedString(raw)
    }

    static func zoneName(_ identifier: String) -> String {
        TimeZone(identifier: identifier)?
            .localizedName(for: .generic, locale: Locale(identifier: "zh_CN")) ?? identifier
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
                Section("眼镜连接与画面同步") {
                    LabeledContent("连接状态", value: vm.status)
                    if vm.generation > 0 {
                        LabeledContent("同步进度", value: "已同步至眼镜第 \(vm.generation) 次保存")
                    }
                    if let d = vm.updated {
                        LabeledContent("上次同步") { Text(d, style: .time) }
                    }
                    if !vm.devicePubkeyToken.isEmpty {
                        LabeledContent("加密配对状态", value: "安全配对已就绪")
                    }
                }
                Section("问问眼镜看到了什么") {
                    Picker("查找范围", selection: $vm.scope) {
                        ForEach(RokidViewScope.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    if vm.scope == .interval {
                        DatePicker("开始", selection: $vm.windowStart)
                        DatePicker("结束", selection: $vm.windowEnd)
                    }
                    TextField("想问什么？例如：最近拍到了哪些物品？手机或杯子在画面里吗？", text: $vm.question, axis: .vertical)
                        .focused($editingQuestion)
                        .submitLabel(.done)
                        .onSubmit(dismissQuestionKeyboard)
                        .accessibilityIdentifier("vision.question")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach([
                                "眼镜最近在视野里看到了哪些物品？",
                                "画面里有电脑、手机或显示器吗？",
                                "最近有没有看到人或杯子？"
                            ], id: \.self) { preset in
                                Button(preset) {
                                    vm.question = preset
                                }
                                .font(.caption)
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                    Button(vm.asking ? "正在查找并思考…" : "开始提问") {
                        dismissQuestionKeyboard()
                        Task { await vm.ask(vm.question) }
                    }
                    .disabled(vm.asking || vm.generation == 0 || vm.question.isEmpty)
                }
                if let result = vm.answer {
                    Section("回答") {
                        if result.zero_gate_active {
                            Text("眼镜记录中未匹配到该物品（以下为未调用个人记忆的通用回答；如需查看眼镜实拍列表请切换至「最近拍到的」）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text(ObservationDisplay.answerText(result.answer)).textSelection(.enabled)
                        if result.zero_gate_active {
                            LabeledContent("隐私状态", value: "未调用个人记忆（隐私保护）")
                        }
                        if let zone = result.timeZoneIdentifier {
                            LabeledContent("时间显示", value: ObservationDisplay.zoneName(zone))
                        }
                        let rows = ObservationDisplay.rows(from: result.display_capsule)
                        if !rows.items.isEmpty || rows.emptyFrames > 0 {
                            DisclosureGroup("查看刚才拍到的相关画面记录", isExpanded: $showCapsule) {
                                ForEach(Array(rows.items.enumerated()), id: \.offset) { _, row in
                                    Text(row).font(.footnote)
                                }
                                if rows.emptyFrames > 0 {
                                    Text("另有 \(rows.emptyFrames) 次画面中暂无可识别的物品")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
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

