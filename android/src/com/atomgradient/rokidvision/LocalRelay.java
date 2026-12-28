// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
// Copyright (c) 2026 AtomGradient. All rights reserved.

package com.atomgradient.rokidvision;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.Base64;
import android.util.Log;

import org.json.JSONObject;

import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.ByteArrayOutputStream;
import java.io.EOFException;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.math.BigInteger;
import java.net.InetSocketAddress;
import java.net.NetworkInterface;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.KeyPairGenerator;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.security.Principal;
import java.security.PrivateKey;
import java.security.cert.X509Certificate;
import java.security.spec.ECGenParameterSpec;
import java.util.Calendar;
import java.util.Date;
import java.util.Locale;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import javax.crypto.Mac;
import javax.crypto.SecretKey;
import javax.crypto.spec.SecretKeySpec;
import javax.net.ssl.KeyManager;
import javax.net.ssl.SSLContext;
import javax.net.ssl.SSLServerSocket;
import javax.net.ssl.SSLSocket;
import javax.net.ssl.X509ExtendedKeyManager;
import javax.security.auth.x500.X500Principal;

/**
 * Local Wi-Fi pinned-TLS HTTPS relay serving zero-raw-key `ChronosLearn` Portable Bundles
 * (`chronos_learn_export_portable_bundle`, mode `device_x25519_v1`) sealed exclusively to the
 * paired iPhone's `chrpk1_<43-char-base64url>` X25519 public key.
 */
final class LocalRelay {
    private static final String TAG = "FieldVisionPeer";
    private static final String TLS_ALIAS = "com.atomgradient.rokidvision.tls.ecdsa.v1";
    private static final int PORT = 47833;
    private static final int MAX_BUNDLE_BYTES = 64 * 1024 * 1024;
    private static final Handler main = new Handler(Looper.getMainLooper());
    private static LocalRelay current;
    private static int users;
    private static int lifecycle;

    private final File state;
    private final File stagingDir;
    private final String receiverPubkey;
    private final String owner;
    private final byte[] token;
    private final SSLServerSocket listener;
    private final ThreadPoolExecutor pool = new ThreadPoolExecutor(
        2, 2, 0, TimeUnit.SECONDS, new ArrayBlockingQueue<>(4)
    );
    private CachedBundle cached;

    static boolean isValidDevicePubkeyToken(String token) {
        if (token == null || token.length() != 50 || !token.startsWith("chrpk1_")) {
            return false;
        }
        try {
            byte[] raw = Base64.decode(token.substring(7), Base64.URL_SAFE | Base64.NO_WRAP | Base64.NO_PADDING);
            if (raw.length != 32) return false;
            for (byte b : raw) {
                if (b != 0) return true;
            }
            return false;
        } catch (IllegalArgumentException bad) {
            return false;
        }
    }

    static String readPairedReceiverPubkey(Context ctx) {
        try (InputStream in = ctx.getAssets().open("rokid-iphone.chrpk")) {
            ByteArrayOutputStream buf = new ByteArrayOutputStream(64);
            byte[] chunk = new byte[64];
            int n;
            while ((n = in.read(chunk)) > 0) {
                if (buf.size() + n > 256) return null;
                buf.write(chunk, 0, n);
            }
            String token = buf.toString("UTF-8").trim();
            if (isValidDevicePubkeyToken(token)) return token;
        } catch (FileNotFoundException ignored) {
        } catch (IOException ignored) {
        }

        File localFile = new File(ctx.getNoBackupFilesDir(), "rokid-iphone.chrpk");
        if (localFile.isFile() && localFile.length() <= 256) {
            try {
                String token = new String(Files.readAllBytes(localFile.toPath()), StandardCharsets.UTF_8).trim();
                if (isValidDevicePubkeyToken(token)) return token;
            } catch (IOException ignored) {
            }
        }
        return null;
    }

    static int peekHeadGeneration(Context ctx) {
        try {
            File manifestPath = new File(new File(ctx.getNoBackupFilesDir(), "vision-hc"), "generation_manifest.json");
            if (!manifestPath.isFile()) return 0;
            JSONObject head = new JSONObject(new String(Files.readAllBytes(manifestPath.toPath()), StandardCharsets.UTF_8));
            return Math.max(0, head.optInt("generation_id", 0));
        } catch (Exception ignored) {
            return 0;
        }
    }

    static CachedBundle exportOrGetCachedBundle(Context ctx) throws Exception {
        LocalRelay inst;
        synchronized (LocalRelay.class) {
            inst = current;
        }
        if (inst != null) {
            return inst.refreshIfNeeded();
        }
        String pubkey = readPairedReceiverPubkey(ctx);
        if (pubkey == null) return null;
        Engine.wearState();
        File stateDir = new File(ctx.getNoBackupFilesDir(), "vision-hc");
        File manifestPath = new File(stateDir, "generation_manifest.json");
        if (!manifestPath.isFile()) return null;
        File stageDir = new File(ctx.getCacheDir(), "relay-bundles");
        if (!stageDir.isDirectory() && !stageDir.mkdirs()) return null;
        String ownerKey = Engine.derive(Engine.masterKey(), "owner");
        JSONObject head = new JSONObject(new String(Files.readAllBytes(manifestPath.toPath()), StandardCharsets.UTF_8));
        int headGen = head.getInt("generation_id");
        File outBundle = File.createTempFile("rokid_ble_gen_" + headGen + "_", ".v9b", stageDir);
        byte[] bytes;
        JSONObject meta;
        try {
            String metaJson = exportPortableBundle(stateDir.getAbsolutePath(), ownerKey, outBundle.getAbsolutePath(), pubkey);
            meta = new JSONObject(metaJson);
            bytes = Files.readAllBytes(outBundle.toPath());
        } finally {
            Files.deleteIfExists(outBundle.toPath());
        }
        if (bytes.length <= 0 || bytes.length > MAX_BUNDLE_BYTES) {
            throw new IOException("portable bundle size out of range");
        }
        byte[] rawSha = MessageDigest.getInstance("SHA-256").digest(bytes);
        return new CachedBundle(
            meta.getInt("generation_id"),
            meta.getString("hot_sha256"),
            meta.getString("cold_sha256"),
            sha(bytes),
            rawSha,
            bytes
        );
    }

    // An unpaired build continues to run 100% offline without opening a socket.
    static void enter(Context ctx) {
        final Context app = ctx.getApplicationContext();
        final int lifeToken;
        synchronized (LocalRelay.class) {
            ++users;
            lifeToken = ++lifecycle;
            if (current != null) return;
        }
        new Thread(() -> {
            synchronized (LocalRelay.class) {
                if (users == 0 || current != null || lifecycle != lifeToken) return;
                try {
                    String pubkey = readPairedReceiverPubkey(app);
                    if (pubkey == null) return;
                    // Ensure native libraries are loaded before serving JNI bundle exports.
                    Engine.wearState();
                    current = new LocalRelay(app, pubkey);
                    new Thread(current::serve, "Rokid peer Wi-Fi").start();
                } catch (Exception e) {
                    Log.w(TAG, "peer_start_failed " + e.getClass().getSimpleName());
                }
            }
        }, "Rokid peer identity").start();
    }

    static void leave() {
        final int lifeToken;
        synchronized (LocalRelay.class) {
            users = Math.max(0, users - 1);
            lifeToken = ++lifecycle;
        }
        main.postDelayed(() -> {
            synchronized (LocalRelay.class) {
                if (users != 0 || lifeToken != lifecycle || current == null) return;
                try {
                    current.listener.close();
                } catch (IOException ignored) {
                }
                current.pool.shutdown();
                current = null;
            }
        }, 45000);
    }

    static native String devicePublicKey(String keystoreDir);
    static native String exportPortableBundle(String stateDir, String ownerKey, String bundleOutPath, String recipientPubkey);
    static native int importPortableBundle(String bundlePath, String targetStateDir, String keystoreDir);

    private LocalRelay(Context ctx, String receiverPubkey) throws Exception {
        this.receiverPubkey = receiverPubkey;
        this.state = new File(ctx.getNoBackupFilesDir(), "vision-hc");
        this.stagingDir = new File(ctx.getCacheDir(), "relay-bundles");
        if (!stagingDir.isDirectory() && !stagingDir.mkdirs()) {
            throw new IOException("unable to create relay staging dir");
        }
        SecretKey master = Engine.masterKey();
        this.owner = Engine.derive(master, "owner");

        KeyStore keys = KeyStore.getInstance("AndroidKeyStore");
        keys.load(null);
        if (!keys.containsAlias(TLS_ALIAS)) {
            KeyPairGenerator gen = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore");
            Calendar until = Calendar.getInstance();
            until.add(Calendar.YEAR, 10);
            gen.initialize(new KeyGenParameterSpec.Builder(TLS_ALIAS, KeyProperties.PURPOSE_SIGN | KeyProperties.PURPOSE_VERIFY)
                .setAlgorithmParameterSpec(new ECGenParameterSpec("secp256r1"))
                .setDigests(KeyProperties.DIGEST_SHA256, KeyProperties.DIGEST_NONE)
                .setCertificateSubject(new X500Principal("CN=Rokid Vision"))
                .setCertificateSerialNumber(BigInteger.ONE)
                .setCertificateNotBefore(new Date(System.currentTimeMillis() - 86400000L))
                .setCertificateNotAfter(until.getTime())
                .build());
            gen.generateKeyPair();
        }
        final PrivateKey priv = (PrivateKey) keys.getKey(TLS_ALIAS, null);
        final X509Certificate cert = (X509Certificate) keys.getCertificate(TLS_ALIAS);
        final String tlsPin = sha(cert.getEncoded());

        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(receiverPubkey.getBytes(StandardCharsets.UTF_8), "HmacSHA256"));
        byte[] macTag = mac.doFinal(("rokid.relay.wifi.v1:" + tlsPin).getBytes(StandardCharsets.UTF_8));
        this.token = ("Bearer " + b64(macTag)).getBytes(StandardCharsets.US_ASCII);

        X509ExtendedKeyManager identity = new X509ExtendedKeyManager() {
            public String[] getClientAliases(String t, Principal[] p) { return null; }
            public String chooseClientAlias(String[] t, Principal[] p, Socket s) { return null; }
            public String[] getServerAliases(String t, Principal[] p) { return "EC".equals(t) ? new String[]{TLS_ALIAS} : null; }
            public String chooseServerAlias(String t, Principal[] p, Socket s) { return "EC".equals(t) ? TLS_ALIAS : null; }
            public X509Certificate[] getCertificateChain(String a) { return TLS_ALIAS.equals(a) ? new X509Certificate[]{cert} : null; }
            public PrivateKey getPrivateKey(String a) { return TLS_ALIAS.equals(a) ? priv : null; }
        };
        SSLContext tls = SSLContext.getInstance("TLS");
        tls.init(new KeyManager[]{identity}, null, null);
        listener = (SSLServerSocket) tls.getServerSocketFactory().createServerSocket();
        listener.setReuseAddress(true);
        listener.bind(new InetSocketAddress(PORT), 4);
        Log.i(TAG, "tls_pin_sha256=" + tlsPin + " port=" + PORT);
    }

    private void serve() {
        while (!listener.isClosed()) {
            try {
                SSLSocket socket = (SSLSocket) listener.accept();
                try {
                    pool.execute(() -> exchange(socket));
                } catch (RejectedExecutionException busy) {
                    socket.close();
                }
            } catch (IOException e) {
                if (!listener.isClosed()) Log.w(TAG, "accept_failed");
            }
        }
    }

    private static String line(InputStream in, int max) throws IOException {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        for (int i = 0; i < max; i++) {
            int ch = in.read();
            if (ch < 0) throw new EOFException();
            if (ch == '\n') return bytes.toString("US-ASCII");
            if (ch != '\r') bytes.write(ch);
        }
        throw new IOException("header length");
    }

    private void exchange(SSLSocket socket) {
        try (SSLSocket s = socket) {
            // Restrict strictly to Wi-Fi / Hotspot interfaces; USB and loopback are excluded.
            NetworkInterface iface = NetworkInterface.getByInetAddress(s.getLocalAddress());
            if (iface == null || !(iface.getName().startsWith("wlan") || iface.getName().startsWith("ap"))) {
                return;
            }
            s.setSoTimeout(8000);
            s.startHandshake();
            InputStream in = new BufferedInputStream(s.getInputStream());
            OutputStream out = new BufferedOutputStream(s.getOutputStream());
            String[] request = line(in, 512).split(" ", -1);
            if (request.length != 3 || !"GET".equals(request[0])) {
                reply(out, 400, "text/plain", null);
                return;
            }
            String authorization = "";
            int n = 0;
            while (true) {
                String h = line(in, 2048);
                if (h.isEmpty()) break;
                if (++n > 32) {
                    reply(out, 400, "text/plain", null);
                    return;
                }
                if (h.regionMatches(true, 0, "Authorization:", 0, 14)) {
                    authorization = h.substring(14).trim();
                }
            }
            if (!MessageDigest.isEqual(token, authorization.getBytes(StandardCharsets.US_ASCII))) {
                reply(out, 403, "text/plain", null);
                return;
            }
            if ("/relay/status".equals(request[1])) {
                CachedBundle cur = refreshIfNeeded();
                JSONObject status = new JSONObject();
                if (cur == null) {
                    status.put("generation_id", 0);
                    status.put("bundle_bytes", 0);
                    status.put("bundle_sha256", "");
                    status.put("hot_sha256", "");
                    status.put("cold_sha256", "");
                } else {
                    status.put("generation_id", cur.generation);
                    status.put("bundle_bytes", cur.bundleBytes.length);
                    status.put("bundle_sha256", cur.bundleSha256);
                    status.put("hot_sha256", cur.hotSha256);
                    status.put("cold_sha256", cur.coldSha256);
                }
                reply(out, 200, "application/json", status.toString().getBytes(StandardCharsets.UTF_8));
                return;
            }
            if ("/relay/bundle.v9b".equals(request[1])) {
                CachedBundle cur = refreshIfNeeded();
                if (cur == null) {
                    reply(out, 404, "text/plain", null);
                } else {
                    reply(out, 200, "application/octet-stream", cur.bundleBytes);
                }
                return;
            }
            reply(out, 404, "text/plain", null);
        } catch (Exception e) {
            Log.w(TAG, "request_closed " + e.getClass().getSimpleName());
        }
    }

    private synchronized CachedBundle refreshIfNeeded() throws Exception {
        File manifestPath = new File(state, "generation_manifest.json");
        if (!manifestPath.isFile()) return null;
        JSONObject head = new JSONObject(new String(Files.readAllBytes(manifestPath.toPath()), StandardCharsets.UTF_8));
        int headGen = head.getInt("generation_id");
        if (cached != null && cached.generation == headGen) {
            return cached;
        }
        File outBundle = File.createTempFile("rokid_gen_" + headGen + "_", ".v9b", stagingDir);
        JSONObject meta;
        byte[] bytes;
        try {
            String metaJson = exportPortableBundle(
                state.getAbsolutePath(),
                owner,
                outBundle.getAbsolutePath(),
                receiverPubkey
            );
            meta = new JSONObject(metaJson);
            bytes = Files.readAllBytes(outBundle.toPath());
        } finally {
            Files.deleteIfExists(outBundle.toPath());
        }
        if (bytes.length <= 0 || bytes.length > MAX_BUNDLE_BYTES) {
            throw new IOException("portable bundle size out of range");
        }
        byte[] rawSha = MessageDigest.getInstance("SHA-256").digest(bytes);
        cached = new CachedBundle(
            meta.getInt("generation_id"),
            meta.getString("hot_sha256"),
            meta.getString("cold_sha256"),
            sha(bytes),
            rawSha,
            bytes
        );
        Log.i(TAG, "portable_bundle_generation=" + cached.generation + " bytes=" + bytes.length);
        return cached;
    }

    private static void reply(OutputStream out, int code, String contentType, byte[] data) throws IOException {
        int size = data == null ? 0 : data.length;
        String headers = "HTTP/1.1 " + code + " " + (code == 200 ? "OK" : "Error")
            + "\r\nConnection: close\r\nCache-Control: no-store\r\nContent-Type: " + contentType
            + "\r\nContent-Length: " + size + "\r\n\r\n";
        out.write(headers.getBytes(StandardCharsets.US_ASCII));
        if (data != null) out.write(data);
        out.flush();
    }

    static final class CachedBundle {
        final int generation;
        final String hotSha256;
        final String coldSha256;
        final String bundleSha256;
        final byte[] bundleSha256Raw;
        final byte[] bundleBytes;

        CachedBundle(int generation, String hotSha256, String coldSha256, String bundleSha256, byte[] bundleSha256Raw, byte[] bundleBytes) {
            this.generation = generation;
            this.hotSha256 = hotSha256;
            this.coldSha256 = coldSha256;
            this.bundleSha256 = bundleSha256;
            this.bundleSha256Raw = bundleSha256Raw;
            this.bundleBytes = bundleBytes;
        }
    }

    private static String b64(byte[] raw) {
        return Base64.encodeToString(raw, Base64.NO_WRAP | Base64.NO_PADDING | Base64.URL_SAFE);
    }

    private static String sha(byte[] data) throws Exception {
        StringBuilder hex = new StringBuilder();
        for (byte v : MessageDigest.getInstance("SHA-256").digest(data)) {
            hex.append(String.format(Locale.ROOT, "%02x", v & 255));
        }
        return hex.toString();
    }
}
