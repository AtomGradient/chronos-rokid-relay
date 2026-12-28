// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
// Copyright (c) 2026 AtomGradient. All rights reserved.
//
// Zero-raw-key device-to-device Portable Bundle relay JNI bridge.
// 100% bound to the public `chronos_learn.h` C ABI (`chronos-sdk-v0.8.0-android-arm64-v8a.tar.gz`):
//   - `chronos_learn_device_get_or_create_pubkey` (`chrpk1_<43-char-base64url>`)
//   - `chronos_learn_export_portable_bundle` (`device_x25519_v1`)
//   - `chronos_learn_import_portable_bundle`

#include "chronos_learn.h"
#include "state_io_lock.h"

#include <jni.h>
#include <cstdlib>
#include <memory>
#include <stdexcept>
#include <string>

namespace {
class Text {
public:
    Text(JNIEnv* env, jstring value)
        : env_(env),
          value_(value),
          ptr(value ? env->GetStringUTFChars(value, nullptr) : nullptr) {
        if (!ptr) throw std::invalid_argument("missing relay parameter");
    }
    ~Text() {
        if (ptr) env_->ReleaseStringUTFChars(value_, ptr);
    }
    const char* ptr;
private:
    JNIEnv* env_;
    jstring value_;
};

void throw_illegal_state(JNIEnv* env, const std::string& msg) {
    if (!env->ExceptionCheck()) {
        env->ThrowNew(env->FindClass("java/lang/IllegalStateException"), msg.c_str());
    }
}

void check_rc(int32_t rc, const char* op) {
    if (rc < 0) {
        const char* detail = chronos_learn_last_error();
        std::string msg = std::string(op) + " (rc=" + std::to_string(rc) + ")";
        if (detail && detail[0] != '\0') {
            msg += ": ";
            msg += detail;
        }
        throw std::runtime_error(msg);
    }
}
}  // namespace

#define RELAY_JNI(name) Java_com_atomgradient_rokidvision_LocalRelay_##name

extern "C" JNIEXPORT jstring JNICALL RELAY_JNI(devicePublicKey)(JNIEnv* env, jclass, jstring keystore_dir) {
    try {
        Text ks(env, keystore_dir);
        char token[128]{};
        check_rc(chronos_learn_device_get_or_create_pubkey(ks.ptr, token, sizeof(token)),
                 "chronos_learn_device_get_or_create_pubkey");
        return env->NewStringUTF(token);
    } catch (const std::exception& e) {
        throw_illegal_state(env, e.what());
        return nullptr;
    }
}

extern "C" JNIEXPORT jstring JNICALL RELAY_JNI(exportPortableBundle)(
    JNIEnv* env,
    jclass,
    jstring state_dir,
    jstring owner_key,
    jstring bundle_out_path,
    jstring recipient_pubkey
) {
    try {
        Text dir(env, state_dir), key(env, owner_key), out(env, bundle_out_path), peer(env, recipient_pubkey);

        ::setenv("TMPDIR", dir.ptr, 1);
        ChronosLearnConfig cfg{};
        check_rc(chronos_learn_config_init_default(&cfg), "chronos_learn_config_init_default");
        cfg.tier_kind = CHRONOS_LEARN_TIER_MAX;
        cfg.d_raw = 1024;
        cfg.d_model = 256;
        cfg.max_hot_slots = 128;
        cfg.max_cold_records = 8192;
        cfg.max_cold_bytes = 32ULL * 1024ULL * 1024ULL;
        cfg.state_dir_optional_utf8 = nullptr;
        cfg.owner_key_utf8 = key.ptr;
        cfg.projection_key_utf8 = nullptr;
        cfg.sketch_key_utf8 = nullptr;

        ChronosLearnSession* raw_sess = nullptr;
        check_rc(chronos_learn_session_create(&cfg, &raw_sess), "chronos_learn_session_create");
        std::unique_ptr<ChronosLearnSession, decltype(&chronos_learn_session_destroy)> sess(
            raw_sess, chronos_learn_session_destroy);

        check_rc(chronos_learn_configure_cold_paging_v2(sess.get(), 1, 16, 0),
                 "chronos_learn_configure_cold_paging_v2");

        ChronosLearnPersistenceReceipt rec{};
        rec.struct_size = sizeof(rec);
        rec.contract_version = CHRONOS_LEARN_ABI_VERSION;
        {
            std::lock_guard<std::mutex> io_lk(rokid_vision_internal::state_io_mutex());
            check_rc(chronos_learn_load_generation(sess.get(), dir.ptr, /*allow_rollback=*/1, &rec),
                     "chronos_learn_load_generation");

            check_rc(chronos_learn_export_portable_bundle(sess.get(), dir.ptr, out.ptr,
                                                          /*passphrase_optional_utf8=*/nullptr, peer.ptr),
                     "chronos_learn_export_portable_bundle");
        }

        std::string json = std::string("{\"generation_id\":") + std::to_string(rec.generation_id) +
                           ",\"hot_sha256\":\"" + rec.hot_sha256 +
                           "\",\"cold_sha256\":\"" + rec.cold_sha256 + "\"}";
        return env->NewStringUTF(json.c_str());
    } catch (const std::exception& e) {
        throw_illegal_state(env, e.what());
        return nullptr;
    }
}

extern "C" JNIEXPORT jint JNICALL RELAY_JNI(importPortableBundle)(
    JNIEnv* env,
    jclass,
    jstring bundle_path,
    jstring target_state_dir,
    jstring keystore_dir
) {
    try {
        Text bpath(env, bundle_path), dst(env, target_state_dir), ks(env, keystore_dir);
        ChronosLearnPersistenceReceipt rec{};
        rec.struct_size = sizeof(rec);
        rec.contract_version = CHRONOS_LEARN_ABI_VERSION;
        {
            std::lock_guard<std::mutex> io_lk(rokid_vision_internal::state_io_mutex());
            check_rc(chronos_learn_import_portable_bundle(bpath.ptr, dst.ptr,
                                                          /*passphrase_optional_utf8=*/nullptr, ks.ptr, &rec),
                     "chronos_learn_import_portable_bundle");
        }
        return rec.generation_id;
    } catch (const std::exception& e) {
        throw_illegal_state(env, e.what());
        return -1;
    }
}
