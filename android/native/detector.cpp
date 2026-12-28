// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
// Copyright (c) 2026 AtomGradient. All rights reserved.

#include "detector.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <stdexcept>
#include <vector>

namespace {
constexpr int side = 640;
constexpr int bins = 16;

constexpr std::array<const char*, 80> labels = {
    "人","自行车","汽车","摩托车","飞机","公交车","火车","卡车","船","红绿灯",
    "消防栓","停车标志","停车计时器","长椅","鸟","猫","狗","马","羊","牛",
    "大象","熊","斑马","长颈鹿","背包","雨伞","手提包","领带","行李箱","飞盘",
    "滑雪板","单板滑雪板","球","风筝","棒球棒","棒球手套","滑板","冲浪板","网球拍","瓶子",
    "酒杯","杯子","叉子","刀","勺子","碗","香蕉","苹果","三明治","橙子",
    "西兰花","胡萝卜","热狗","披萨","甜甜圈","蛋糕","椅子","沙发","盆栽","床",
    "餐桌","马桶","电视","笔记本电脑","鼠标","遥控器","键盘","手机","微波炉","烤箱",
    "烤面包机","水槽","冰箱","书","时钟","花瓶","剪刀","泰迪熊","吹风机","牙刷"
};

struct Box {
    int label;
    float confidence, left, top, right, bottom;
    float area() const { return (right - left) * (bottom - top); }
};

float distance(const float* logits) {
    const float largest = *std::max_element(logits, logits + bins);
    float sum = 0, weighted = 0;
    for (int i = 0; i < bins; ++i) {
        float p = std::exp(logits[i] - largest);
        sum += p;
        weighted += i * p;
    }
    return weighted / sum;
}

bool overlaps(const Box& a, const Box& b) {
    if (a.label != b.label) return false;
    float w = std::max(0.f, std::min(a.right, b.right) - std::max(a.left, b.left));
    float h = std::max(0.f, std::min(a.bottom, b.bottom) - std::max(a.top, b.top));
    float intersection = w * h;
    return intersection > 0.45f * (a.area() + b.area() - intersection);
}

Detection decode(const ncnn::Mat& output) {
    if (output.dims != 2 || output.w != 4 * bins + int(labels.size()) ||
        output.h != 8400 || output.elempack != 1 || output.elemsize != sizeof(float)) {
        throw std::runtime_error("检测模型输出形状有误");
    }
    std::vector<Box> candidates;
    int row = 0;
    for (int stride : {8, 16, 32}) {
        const int cells = side / stride;
        for (int idx = 0; idx < cells * cells; ++idx, ++row) {
            const float* values = output.row(row);
            const float* scores = values + 4 * bins;
            const int label = int(std::max_element(scores, scores + labels.size()) - scores);
            const float confidence = 1.f / (1.f + std::exp(-scores[label]));
            if (!(confidence >= 0.25f)) continue;
            const float x = (idx % cells + 0.5f) * stride;
            const float y = (idx / cells + 0.5f) * stride;
            candidates.push_back({label, confidence,
                x - stride * distance(values), y - stride * distance(values + bins),
                x + stride * distance(values + 2 * bins), y + stride * distance(values + 3 * bins)});
        }
    }
    std::stable_sort(candidates.begin(), candidates.end(),
        [](const Box& a, const Box& b) { return a.confidence > b.confidence; });
    std::vector<Box> kept;
    std::array<int, labels.size()> counts{};
    float confidence_sum = 0;
    for (const auto& box : candidates) {
        if (std::any_of(kept.begin(), kept.end(), [&](const Box& b) { return overlaps(box, b); })) continue;
        kept.push_back(box);
        ++counts[box.label];
        confidence_sum += box.confidence;
    }
    std::string summary;
    for (size_t i = 0; i < counts.size(); ++i) {
        if (counts[i] == 0) continue;
        if (!summary.empty()) summary += "  ·  ";
        summary += std::string(labels[i]) + " ×" + std::to_string(counts[i]);
    }
    if (kept.empty()) return {"本帧未检出实体", 0.05f, counts};
    return {summary, confidence_sum / kept.size(), counts};
}
}  // namespace

#ifndef ROKID_YOLO_MODEL
#define ROKID_YOLO_MODEL "yolo11n"
#endif

Detector::Detector(AAssetManager* assets) : Detector(assets, ROKID_YOLO_MODEL) {}

Detector::Detector(AAssetManager* assets, const char* model_stem) {
    net_.opt.num_threads = 4;
    net_.opt.use_vulkan_compute = false;
    const std::string base = std::string(model_stem) + ".ncnn.";
    if (!assets || net_.load_param(assets, (base + "param").c_str()) != 0 ||
        net_.load_model(assets, (base + "bin").c_str()) != 0) {
        throw std::runtime_error(std::string("无法载入模型 ") + model_stem);
    }
}

Detection Detector::run(const uint8_t* nv21, int width, int height) const {
    std::vector<uint8_t> rgb(size_t(width) * height * 3);
    ncnn::yuv420sp2rgb(nv21, width, height, rgb.data());
    const double scale = double(side) / std::max(width, height);
    const int w = std::max(1, int(std::round(width * scale)));
    const int h = std::max(1, int(std::round(height * scale)));
    ncnn::Mat resized = ncnn::Mat::from_pixels_resize(rgb.data(), ncnn::Mat::PIXEL_RGB,
                                                       width, height, w, h);
    ncnn::Mat square;
    ncnn::copy_make_border(resized, square, (side - h) / 2, (side - h + 1) / 2,
                           (side - w) / 2, (side - w + 1) / 2, ncnn::BORDER_CONSTANT, 114.f, net_.opt);
    if (square.empty()) throw std::runtime_error("无法分配图像缓冲区");
    constexpr float norm[] = {1.f / 255.f, 1.f / 255.f, 1.f / 255.f};
    square.substract_mean_normalize(nullptr, norm);
    auto extractor = net_.create_extractor();
    ncnn::Mat output;
    if (extractor.input("in0", square) != 0 || extractor.extract("out0", output) != 0) {
        throw std::runtime_error("YOLO11 推理失败");
    }
    return decode(output);
}
