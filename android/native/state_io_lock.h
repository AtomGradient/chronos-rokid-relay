// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
// Copyright (c) 2026 AtomGradient. All rights reserved.

#pragma once

#include <mutex>

namespace rokid_vision_internal {
// Serializes on-disk generational On-Device Encrypted Memory load, commit+prune, and Portable Bundle export
// between VisionActivity's capture worker and LocalRelay's Wi-Fi HTTPS threads
// without blocking ~50 ms YOLO11 detector inference.
inline std::mutex& state_io_mutex() {
    static std::mutex mtx;
    return mtx;
}
}  // namespace rokid_vision_internal
