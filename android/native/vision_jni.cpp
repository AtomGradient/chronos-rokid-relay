// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
// Copyright (c) 2026 AtomGradient. All rights reserved.
//
// 100% bound to the public `chronos_learn.h` C ABI (`chronos-sdk-v0.8.0-android-arm64-v8a.tar.gz`).
// Zero internal Chronos headers, zero inference dependency on wearable hardware (Lightweight Wearable Capture).

#include "detector.h"
#include "state_io_lock.h"
#include "chronos_learn.h"

#include <android/asset_manager_jni.h>
#include <jni.h>
#include <sys/stat.h>
#include <sys/system_properties.h>
#include <algorithm>
#include <chrono>
#include <climits>
#include <cstdlib>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
void check(int32_t rc, const char* operation) {
    if (rc < 0) {
        const char* detail = chronos_learn_last_error();
        std::string msg = std::string(operation) + " (rc=" + std::to_string(rc) + ")";
        if (detail && detail[0] != '\0') {
            msg += ": ";
            msg += detail;
        }
        throw std::runtime_error(msg);
    }
}

bool is_regular_file(const std::string& path) {
    struct stat st{};
    return ::lstat(path.c_str(), &st) == 0 && S_ISREG(st.st_mode);
}

void wipe_secret(std::string& s) {
    volatile char* p = s.empty() ? nullptr : &s[0];
    for (size_t i = 0; i < s.size(); ++i) {
        p[i] = 0;
    }
}

class Utf {
public:
    Utf(JNIEnv* e, jstring s) : env(e), value(s), ptr(s ? e->GetStringUTFChars(s, nullptr) : nullptr) {
        if (!ptr) throw std::runtime_error("缺少本机参数");
    }
    ~Utf() {
        if (ptr) env->ReleaseStringUTFChars(value, ptr);
    }
    JNIEnv* env;
    jstring value;
    const char* ptr;
};

// Owned exclusively by the process-wide serial worker in VisionActivity.
struct Session {
    Detector detector;
    std::string directory;
    std::string owner;
    std::unique_ptr<ChronosLearnSession, decltype(&chronos_learn_session_destroy)> core;
    int32_t generation = 0;
    bool dirty = false;
    bool fenced = false;
    std::chrono::steady_clock::time_point last_save{};

    Session(AAssetManager* assets, const char* path, const char* owner_key)
        : detector(assets),
          directory(path),
          owner(owner_key),
          core(nullptr, chronos_learn_session_destroy) {
        if (chronos_learn_abi_version() < CHRONOS_LEARN_ABI_VERSION) {
            throw std::runtime_error("libchronos_learn ABI 版本不兼容");
        }
        ::setenv("TMPDIR", path, 1);
        ChronosLearnConfig cfg{};
        check(chronos_learn_config_init_default(&cfg), "初始化学习配置");
        cfg.tier_kind = CHRONOS_LEARN_TIER_MAX;
        cfg.d_raw = 1024;
        cfg.d_model = 256;
        cfg.max_hot_slots = 128;
        cfg.max_cold_records = 8192;
        cfg.max_cold_bytes = 32ULL * 1024ULL * 1024ULL;
        // Enable cold paging before loading an existing generation so encrypted memory mounts directly via pread
        // without unpaged pre-loading or /tmp spill on Android app UIDs.
        cfg.state_dir_optional_utf8 = nullptr;
        cfg.owner_key_utf8 = owner_key;
        // Leave projection_key_utf8 and sketch_key_utf8 NULL so libchronos_learn derives them
        // deterministically via HKDF-SHA256 from owner_key (matching chronos_learn_import_portable_bundle).
        cfg.projection_key_utf8 = nullptr;
        cfg.sketch_key_utf8 = nullptr;

        ChronosLearnSession* raw = nullptr;
        check(chronos_learn_session_create(&cfg, &raw), "打开 Chronos 学习核");
        if (!raw) throw std::runtime_error("无法创建 ChronosLearnSession");
        core.reset(raw);

        check(chronos_learn_configure_cold_paging_v2(core.get(), 1, 32, 0), "启用分页记忆存储");
        check(chronos_learn_set_capsule_format_v2(core.get(), CHRONOS_LEARN_CAPSULE_STRUCTURED_ANTI_BLEED),
              "配置相关记忆摘要格式");

        {
            std::lock_guard<std::mutex> io_lk(rokid_vision_internal::state_io_mutex());
            if (is_regular_file(directory + "/generation_manifest.json")) {
                ChronosLearnPersistenceReceipt rec{};
                rec.struct_size = sizeof(rec);
                rec.contract_version = CHRONOS_LEARN_ABI_VERSION;
                check(chronos_learn_load_generation(core.get(), directory.c_str(), /*allow_rollback=*/1, &rec),
                      "恢复本地记忆");
                generation = rec.generation_id;
            }
        }
    }

    void save() {
        if (!dirty) return;
        if (generation == INT_MAX) throw std::runtime_error("本地记忆版本已满");
        ChronosLearnPersistenceReceipt rec{};
        rec.struct_size = sizeof(rec);
        rec.contract_version = CHRONOS_LEARN_ABI_VERSION;
        int32_t rc = 0;
        {
            std::lock_guard<std::mutex> io_lk(rokid_vision_internal::state_io_mutex());
            rc = chronos_learn_save_generation(core.get(), directory.c_str(), generation + 1, &rec);
        }
        if (rc < 0) fenced = true;
        check(rc, "保存本地记忆");
        generation = rec.generation_id;
        dirty = false;
        fenced = false;
        last_save = std::chrono::steady_clock::now();
    }

    void learn(const Detection& detection, const char* observed_at) {
        if (fenced) throw std::runtime_error("请重新打开应用以恢复记忆");
        ChronosLearnExperienceV2 exp{};
        exp.struct_size = sizeof(exp);
        exp.contract_version = CHRONOS_LEARN_ABI_V2_VERSION;
        exp.source_kind = CHRONOS_LEARN_SOURCE_PASSIVE_OBSERVE;
        exp.observation_kind = CHRONOS_LEARN_OBSERVATION_STATE_HEAD;
        exp.spatial_scope = CHRONOS_LEARN_SPATIAL_LOCAL_FOV;
        exp.sensitivity = 1;  // SENSITIVE (owner-private spatial FOV)
        exp.valid_ttl_sec = 5;
        exp.epistemic_precision = detection.precision;
        exp.source_utf8 = "camera:rokid";
        exp.observed_at_utc_utf8 = observed_at;
        exp.spatial_locus_optional_utf8 = "scene:rokid_fov";
        exp.modality_optional_utf8 = "vision";
        exp.topic_utf8 = "视野实体";
        exp.text_utf8 = detection.text.c_str();

        ChronosLearnIngestReceipt ing{};
        ing.struct_size = sizeof(ing);
        ing.contract_version = CHRONOS_LEARN_ABI_VERSION;
        check(chronos_learn_ingest_experience_v2(core.get(), &exp, &ing), "学习观测");
        dirty = true;
        if (generation == 0 || std::chrono::steady_clock::now() - last_save >= std::chrono::seconds(10)) {
            save();
        }
    }

    ~Session() {
        wipe_secret(owner);
    }
};

Session& get(jlong handle) {
    if (!handle) throw std::runtime_error("学习核未打开");
    return *reinterpret_cast<Session*>(handle);
}

void fail(JNIEnv* env, const std::exception& error) {
    if (!env->ExceptionCheck()) {
        env->ThrowNew(env->FindClass("java/lang/IllegalStateException"), error.what());
    }
}
}  // namespace

#define JNI_FN(name) Java_com_atomgradient_rokidvision_Engine_##name

extern "C" JNIEXPORT jint JNICALL JNI_FN(wearState)(JNIEnv*, jclass) {
    char value[PROP_VALUE_MAX]{};
    if (__system_property_get("vendor.rkd.glasses.is_take_on", value) != 1) return -1;
    if (value[0] == '1') return 1;
    return value[0] == '0' ? 0 : -1;
}

extern "C" JNIEXPORT jlong JNICALL JNI_FN(open)(JNIEnv* env, jclass, jobject assets, jstring path, jstring key) {
    try {
        Utf directory(env, path), owner(env, key);
        return reinterpret_cast<jlong>(new Session(AAssetManager_fromJava(env, assets), directory.ptr, owner.ptr));
    } catch (const std::exception& e) {
        fail(env, e);
        return 0;
    }
}

extern "C" JNIEXPORT jstring JNICALL JNI_FN(observe)(JNIEnv* env, jclass, jlong handle, jbyteArray frame,
                                                     jint width, jint height, jstring observed_at) {
    try {
        if (!frame || width < 2 || height < 2 || (width % 2) || (height % 2) ||
            width > 4096 || height > 4096 || env->GetArrayLength(frame) != int64_t(width) * height * 3 / 2) {
            throw std::invalid_argument("无效的 NV21 帧");
        }
        auto& s = get(handle);
        Utf stamp(env, observed_at);
        std::vector<uint8_t> bytes(env->GetArrayLength(frame));
        env->GetByteArrayRegion(frame, 0, bytes.size(), reinterpret_cast<jbyte*>(bytes.data()));
        if (env->ExceptionCheck()) return nullptr;
        Detection result = s.detector.run(bytes.data(), width, height);
        s.learn(result, stamp.ptr);
        return env->NewStringUTF(result.text.c_str());
    } catch (const std::exception& e) {
        fail(env, e);
        return nullptr;
    }
}

extern "C" JNIEXPORT jstring JNICALL JNI_FN(memories)(JNIEnv* env, jclass, jlong handle, jint limit) {
    try {
        const int32_t eff_limit = std::max<int32_t>(1, std::min<int32_t>(limit, 64));
        std::vector<char> page(256 * 1024, '\0');
        check(chronos_learn_introspect(get(handle).core.get(), nullptr, /*include_cold=*/1,
                                       eff_limit, /*offset=*/0, page.data(), page.size()),
              "读回本地观测");
        return env->NewStringUTF(page.data());
    } catch (const std::exception& e) {
        fail(env, e);
        return nullptr;
    }
}

extern "C" JNIEXPORT jint JNICALL JNI_FN(flush)(JNIEnv* env, jclass, jlong handle) {
    try {
        auto& s = get(handle);
        s.save();
        return s.generation;
    } catch (const std::exception& e) {
        fail(env, e);
        return -1;
    }
}

extern "C" JNIEXPORT void JNICALL JNI_FN(close)(JNIEnv*, jclass, jlong handle) {
    delete reinterpret_cast<Session*>(handle);
}
