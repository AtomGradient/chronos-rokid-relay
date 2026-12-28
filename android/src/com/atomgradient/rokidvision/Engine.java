// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
// Copyright (c) 2026 AtomGradient. All rights reserved.

package com.atomgradient.rokidvision;

import android.content.Context;
import android.content.res.AssetManager;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import java.util.Arrays;
import javax.crypto.KeyGenerator;
import javax.crypto.Mac;
import javax.crypto.SecretKey;

final class Engine {
    static {
        System.loadLibrary("chronos_learn");
        System.loadLibrary("rokid_vision");
    }

    static long openStore(Context context, File dir) throws Exception {
        if (!dir.isDirectory() && !dir.mkdirs()) {
            throw new IllegalStateException("无法创建记忆目录");
        }
        SecretKey key = masterKey();
        return open(context.getAssets(), dir.getAbsolutePath(), derive(key, "owner"));
    }

    static synchronized SecretKey masterKey() throws Exception {
        String alias = "com.atomgradient.chronos.v9.owner_master_key";
        KeyStore store = KeyStore.getInstance("AndroidKeyStore");
        store.load(null);
        SecretKey key = (SecretKey) store.getKey(alias, null);
        if (key == null) {
            KeyGenerator gen = KeyGenerator.getInstance("HmacSHA256", "AndroidKeyStore");
            gen.init(new KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN).build());
            key = gen.generateKey();
        }
        return key;
    }

    static String derive(SecretKey key, String domain) throws Exception {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(key);
        byte[] value = mac.doFinal(("CHRONOS_V9_STRONGBOX:rokid.vision." + domain).getBytes(StandardCharsets.UTF_8));
        char[] hex = new char[2 * value.length];
        final String digits = "0123456789abcdef";
        for (int i = 0; i < value.length; i++) {
            hex[2 * i] = digits.charAt((value[i] & 255) >>> 4);
            hex[2 * i + 1] = digits.charAt(value[i] & 15);
        }
        Arrays.fill(value, (byte) 0);
        String result = new String(hex);
        Arrays.fill(hex, '\0');
        return result;
    }

    static JSONArray extractMemoryItems(String introspectJson) throws Exception {
        JSONObject root = new JSONObject(introspectJson);
        if (root.has("memories_page")) {
            return root.getJSONObject("memories_page").getJSONArray("items");
        }
        return root.getJSONArray("items");
    }

    static native long open(AssetManager assets, String directory, String owner);
    static native int wearState();
    static native String observe(long handle, byte[] nv21, int width, int height, String observedAt);
    static native String memories(long handle, int limit);
    static native int flush(long handle);
    static native void close(long handle);
}
