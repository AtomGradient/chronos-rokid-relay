// SPDX-License-Identifier: Apache-2.0
// Copyright (c) 2026 AtomGradient. All rights reserved.

package com.atomgradient.rokidvision;

import android.app.Activity;
import android.app.Instrumentation;
import android.content.Context;
import android.os.Bundle;
import android.os.Process;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.DataInputStream;
import java.io.File;
import java.io.RandomAccessFile;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.time.Instant;
import java.util.Arrays;
import java.util.UUID;

/** Public fixtures only. Verifies two-process H/C persistence + X25519 Portable Bundle roundtrip on Glass3. */
public final class VisionSmoke extends Instrumentation {
    private Bundle args;

    @Override
    public void onCreate(Bundle args) {
        super.onCreate(args);
        this.args = args;
        start();
    }

    private byte[] fixture(String name, int w, int h) throws Exception {
        byte[] src = new byte[w * h * 3 / 2];
        try (DataInputStream in = new DataInputStream(getContext().getAssets().open(name))) {
            in.readFully(src);
            require(in.read() == -1, "fixture length");
        }
        return src;
    }

    private static void require(boolean ok, String msg) {
        if (!ok) throw new AssertionError(msg);
    }

    private static boolean contains(JSONArray items, String label) throws Exception {
        for (int i = 0; i < items.length(); i++) {
            if (items.getJSONObject(i).getString("text").contains(label)) return true;
        }
        return false;
    }

    @Override
    public void onStart() {
        Bundle result = new Bundle();
        long handle = 0;
        try {
            Context target = getTargetContext();
            if ("field-probe".equals(args.getString("phase"))) {
                FieldProbe.run(this, result);
                result.putString("result", "pass");
                finish(Activity.RESULT_OK, result);
                return;
            }
            if ("field-read".equals(args.getString("phase"))) {
                File live = new File(target.getNoBackupFilesDir(), "vision-hc");
                require(new File(live, "generation_manifest.json").isFile(), "no committed field state");
                handle = Engine.openStore(target, live);
                JSONArray rows = Engine.extractMemoryItems(Engine.memories(handle, 8));
                require(rows.length() > 0, "empty field memory");
                require("vision".equals(rows.getJSONObject(0).getString("modality")), "field modality");
                result.putString("field_observation_restored", "true");
                result.putString("field_generation", Integer.toString(Engine.flush(handle)));
                result.putString("sampled_records", Integer.toString(rows.length()));
                result.putString("pid", String.valueOf(Process.myPid()));
                Engine.close(handle);
                handle = 0;
                result.putString("result", "pass");
                finish(Activity.RESULT_OK, result);
                return;
            }

            File dir = new File(target.getCacheDir(), "vision-check-" + UUID.fromString(args.getString("run")));
            boolean write = "write".equals(args.getString("phase"));
            if (write) require(!dir.exists(), "test namespace already exists");
            else require(dir.isDirectory(), "test namespace missing");

            handle = Engine.openStore(target, dir);
            result.putString("pid", String.valueOf(Process.myPid()));
            int wearState = Engine.wearState();
            require(wearState == 0 || wearState == 1, "Rokid wear snapshot unavailable to app UID");
            result.putString("wear_snapshot_readable", "true");

            if (write) {
                byte[] coffee = fixture("coffee.nv21", 640, 480);
                String stamp = Instant.now().toString();
                for (int[] bad : new int[][]{{641, 480}, {640, -480}, {64, 48}}) {
                    boolean rejected = false;
                    try {
                        Engine.observe(handle, coffee, bad[0], bad[1], stamp);
                    } catch (IllegalStateException expected) {
                        rejected = true;
                    }
                    require(rejected, "malformed NV21 accepted");
                }
                require(Engine.extractMemoryItems(Engine.memories(handle, 8)).length() == 0, "rejected input mutated memory");
                long now = System.currentTimeMillis();
                String cup = Engine.observe(handle, coffee, 640, 480, Instant.ofEpochMilli(now).toString());
                require(cup.contains("杯子 ×1"), "cup detector: " + cup);
                String bus = Engine.observe(handle, fixture("bus.nv21", 480, 640), 480, 640,
                    Instant.ofEpochMilli(now + 1000).toString());
                require(bus.contains("公交车 ×1") && bus.contains("人 ×"), "bus detector: " + bus);
                byte[] empty = new byte[640 * 480 * 3 / 2];
                Arrays.fill(empty, 0, 640 * 480, (byte) 16);
                Arrays.fill(empty, 640 * 480, empty.length, (byte) 128);
                String blank = Engine.observe(handle, empty, 640, 480, Instant.ofEpochMilli(now + 2000).toString());
                require(blank.equals("本帧未检出实体"), "empty detector: " + blank);
                result.putString("public_cup", cup);
                result.putString("public_bus", bus);
                result.putString("blank", blank);
                result.putString("generation", Integer.toString(Engine.flush(handle)));
                result.putString("invalid_shapes_rejected", "3");
            } else {
                JSONArray items = Engine.extractMemoryItems(Engine.memories(handle, 16));
                require(contains(items, "杯子 ×1") && contains(items, "公交车 ×1") && contains(items, "本帧未检出实体"),
                    "restored H/C is missing an observed scene: " + items);
                for (int i = 0; i < items.length(); i++) {
                    JSONObject row = items.getJSONObject(i);
                    require(row.getString("source").equals("camera:rokid") && row.getString("modality").equals("vision"),
                        "restored source/modality mismatch");
                }
                result.putString("restored_items", Integer.toString(items.length()));

                // Wrong owner key rejection
                boolean refused = false;
                try {
                    long other = Engine.open(target.getAssets(), dir.getAbsolutePath(),
                        "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef");
                    Engine.close(other);
                } catch (IllegalStateException expected) {
                    refused = true;
                }
                require(refused, "other owner opened H/C");

                // Portable Bundle export + import + wrong-recipient negative gate
                File ksReceiver = new File(dir, "ks-receiver");
                File ksAttacker = new File(dir, "ks-attacker");
                require(ksReceiver.mkdirs() && ksAttacker.mkdirs(), "create test keystores");
                String receiverPubkey = LocalRelay.devicePublicKey(ksReceiver.getAbsolutePath());
                require(LocalRelay.isValidDevicePubkeyToken(receiverPubkey), "chrpk1 token");
                LocalRelay.devicePublicKey(ksAttacker.getAbsolutePath());

                File bundleOut = new File(dir, "portable.v9b");
                String ownerKey = Engine.derive(Engine.masterKey(), "owner");
                LocalRelay.exportPortableBundle(dir.getAbsolutePath(), ownerKey, bundleOut.getAbsolutePath(), receiverPubkey);
                require(bundleOut.isFile() && bundleOut.length() > 256, "portable bundle written");

                boolean attackerRejected = false;
                try {
                    LocalRelay.importPortableBundle(
                        bundleOut.getAbsolutePath(),
                        new File(dir, "imported-attacker").getAbsolutePath(),
                        ksAttacker.getAbsolutePath()
                    );
                } catch (IllegalStateException expected) {
                    attackerRejected = true;
                }
                require(attackerRejected, "attacker unwrapped portable bundle");

                int importedGen = LocalRelay.importPortableBundle(
                    bundleOut.getAbsolutePath(),
                    new File(dir, "imported-receiver").getAbsolutePath(),
                    ksReceiver.getAbsolutePath()
                );
                require(importedGen >= 1, "portable bundle import generation");

                // Tampered cold bundle rejection
                JSONObject manifest = new JSONObject(new String(
                    Files.readAllBytes(new File(dir, "generation_manifest.json").toPath()), StandardCharsets.UTF_8));
                File damaged = new File(dir, "damaged-copy");
                require(damaged.mkdir(), "isolated tamper fixture");
                String coldName = manifest.optString("cold_file", "");
                if (!coldName.isEmpty()) {
                    for (String filename : new String[]{"generation_manifest.json", manifest.getString("hot_file"), coldName}) {
                        Files.copy(new File(dir, filename).toPath(), new File(damaged, filename).toPath());
                    }
                    try (RandomAccessFile bytes = new RandomAccessFile(new File(damaged, coldName), "rw")) {
                        long offset = bytes.length() - 1;
                        bytes.seek(offset);
                        int original = bytes.readUnsignedByte();
                        bytes.seek(offset);
                        bytes.writeByte(original ^ 1);
                    }
                    boolean tamperRefused = false;
                    try {
                        long other = Engine.openStore(target, damaged);
                        Engine.close(other);
                    } catch (IllegalStateException expected) {
                        tamperRefused = true;
                    }
                    require(tamperRefused, "damaged H/C admitted");
                }

                result.putString("portable_bundle_roundtrip", "pass");
                result.putString("wrong_owner_rejected", "true");
            }
            Engine.close(handle);
            handle = 0;
            result.putString("result", "pass");
            finish(Activity.RESULT_OK, result);
        } catch (Throwable error) {
            if (handle != 0) Engine.close(handle);
            result.putString("failure", error.toString());
            finish(Activity.RESULT_CANCELED, result);
        }
    }
}
