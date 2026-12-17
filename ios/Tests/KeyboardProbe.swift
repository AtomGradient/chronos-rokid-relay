// SPDX-License-Identifier: Apache-2.0
// Copyright (c) 2026 AtomGradient. All rights reserved.

#if os(iOS)
import SwiftUI
import UIKit

/// Device-only UI regression helper for verifying native keyboard focus and toolbar dismissal.
struct KeyboardProbe: ViewModifier {
    let focus: () -> Void
    let dismiss: () -> Void
    @State private var began = false
    @State private var shown = false
    @State private var method = ""
    private var output: URL {
        PeerIdentityStore.documentsDir.appendingPathComponent("keyboard-regression.json")
    }

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private var contents: [UIView] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows.filter(\.isKeyWindow) }.flatMap(descendants)
    }

    private var editorOwnsFocus: Bool {
        contents.contains { ($0 is UITextView || $0 is UITextField) && $0.isFirstResponder }
    }

    private func record(_ stage: String) {
        let report: [String: Any] = [
            "stage": stage,
            "keyboard_did_show": shown,
            "keyboard_did_hide": stage == "completed",
            "editor_is_first_responder": editorOwnsFocus,
            "dismissal_action": method,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: .sortedKeys) {
            try? data.write(to: output, options: .atomic)
        }
    }

    private func activateDone() {
        method = "production_done_handler"
        dismiss()
    }

    func body(content: Content) -> some View {
        content.onAppear {
            guard !began else { return }
            began = true
            record("mounted")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { focus() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
            guard !shown, editorOwnsFocus else { return }
            shown = true
            record("shown")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { activateDone() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            guard shown, !method.isEmpty else { return }
            DispatchQueue.main.async { record("completed") }
        }
    }
}
#endif
