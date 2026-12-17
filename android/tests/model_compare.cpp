// SPDX-License-Identifier: Apache-2.0
// Copyright (c) 2026 AtomGradient. All rights reserved.

#include "detector.h"
#include <android/asset_manager_jni.h>
#include <jni.h>
#include <stdexcept>
#include <vector>

namespace {
void fail(JNIEnv* env, const char* message) {
    if (!env->ExceptionCheck()) {
        env->ThrowNew(env->FindClass("java/lang/IllegalStateException"), message);
    }
}
}  // namespace

#define JNI_COMPARE(name) Java_com_atomgradient_rokidvision_ModelComparison_##name

extern "C" JNIEXPORT jlong JNICALL JNI_COMPARE(openDetector)(
    JNIEnv* env, jclass, jobject assets, jboolean medium) {
    try {
        auto* manager = AAssetManager_fromJava(env, assets);
        return reinterpret_cast<jlong>(new Detector(manager, medium ? "yolo11m" : "yolo11n"));
    } catch (const std::exception& error) {
        fail(env, error.what());
        return 0;
    }
}

extern "C" JNIEXPORT jintArray JNICALL JNI_COMPARE(detect)(
    JNIEnv* env, jclass, jlong handle, jbyteArray frame, jint w, jint h) {
    try {
        if (!handle || !frame || w < 2 || h < 2 || (w & 1) || (h & 1) || w > 4096 || h > 4096 ||
            env->GetArrayLength(frame) != int64_t(w) * h * 3 / 2) {
            throw std::runtime_error("invalid detector input");
        }
        std::vector<uint8_t> nv21(size_t(w) * h * 3 / 2);
        env->GetByteArrayRegion(frame, 0, nv21.size(), reinterpret_cast<jbyte*>(nv21.data()));
        if (env->ExceptionCheck()) return nullptr;
        const auto result = reinterpret_cast<const Detector*>(handle)->run(nv21.data(), w, h);
        jintArray counts = env->NewIntArray(result.counts.size());
        if (counts) env->SetIntArrayRegion(counts, 0, result.counts.size(), result.counts.data());
        return counts;
    } catch (const std::exception& error) {
        fail(env, error.what());
        return nullptr;
    }
}

extern "C" JNIEXPORT void JNICALL JNI_COMPARE(closeDetector)(JNIEnv*, jclass, jlong handle) {
    delete reinterpret_cast<Detector*>(handle);
}
