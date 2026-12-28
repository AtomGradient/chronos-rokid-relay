// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
// Copyright (c) 2026 AtomGradient. All rights reserved.

#pragma once

#include <android/asset_manager.h>
#include <array>
#include <cstdint>
#include <string>
#include <net.h>

struct Detection {
    std::string text;
    float precision;
    std::array<int, 80> counts;
};

class Detector {
public:
    explicit Detector(AAssetManager* assets);
    Detector(AAssetManager* assets, const char* model_stem);
    Detection run(const uint8_t* nv21, int width, int height) const;
private:
    ncnn::Net net_;
};
