// SPDX-License-Identifier: Apache-2.0
// Copyright (c) 2026 AtomGradient. All rights reserved.

#if os(iOS)
#if canImport(RokidRelayCore)
import RokidRelayCore
#endif
import CryptoKit
import Foundation
import Security

struct PeerConfig: Codable {
    let host: String
    let tlsPin: String
    let verifyQuestion: String?
    let windowStartUTC: String?
    let windowEndUTC: String?

    var endpoint: URL? {
        var c = URLComponents()
        c.scheme = "https"
        c.host = host
        c.port = RokidRelayConstants.httpsPort
        return c.url
    }
}

private final class PinDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let pin: String

    init(_ pin: String) {
        self.pin = pin.lowercased()
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let cert = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
              RokidRelayCrypto.sha256Hex(SecCertificateCopyData(cert) as Data) == pin else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

final class PeerTransport {
    private static let maxBundleBytes = 64 * 1024 * 1024
    let base: URL
    let authorizationHeader: String
    let session: URLSession

    init(_ config: PeerConfig, devicePubkeyToken: String, host: String? = nil) throws {
        var endpoint = config.endpoint.flatMap {
            URLComponents(url: $0, resolvingAgainstBaseURL: false)
        }
        if let host {
            endpoint?.host = host
        }
        guard let url = endpoint?.url,
              let resolvedHost = url.host,
              RokidRelayCrypto.isRFC1918OrLinkLocalIPv4(resolvedHost),
              config.tlsPin.count == 64,
              config.tlsPin.allSatisfy({ $0.isHexDigit }) else {
            throw PeerFailure.message("无线配对配置无效（仅允许本地热点/局域网地址与 64 位证书指纹）")
        }
        self.base = url
        self.authorizationHeader = try RokidRelayCrypto.deriveWiFiBearerAuthorization(
            devicePubkeyToken: devicePubkeyToken,
            tlsPinSha256Hex: config.tlsPin
        )

        let s = URLSessionConfiguration.ephemeral
        // iOS Personal Hotspot uses Cellular as primary NWPath; strict RFC1918/link-local validation above
        // guarantees 100% local hotspot/LAN transport without internet egress.
        s.allowsCellularAccess = true
        s.allowsExpensiveNetworkAccess = true
        s.allowsConstrainedNetworkAccess = true
        s.waitsForConnectivity = false
        s.timeoutIntervalForRequest = 12
        s.timeoutIntervalForResource = 45
        s.urlCache = nil
        s.httpCookieStorage = nil
        s.urlCredentialStorage = nil
        s.connectionProxyDictionary = [:]
        self.session = URLSession(configuration: s, delegate: PinDelegate(config.tlsPin), delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    private func get(_ path: String, limit: Int, exact: Bool = false) async throws -> Data {
        var req = URLRequest(
            url: base.appendingPathComponent(path),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 15
        )
        req.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            throw PeerFailure.message("眼镜暂未返回学习包 (HTTP \(code))")
        }
        guard data.count <= limit, !exact || data.count == limit else {
            throw PeerFailure.message("学习包传输长度不匹配")
        }
        return data
    }

    func fetchStatus() async throws -> RokidRelayStatusPayload {
        let data = try await get("relay/status", limit: 32 * 1024)
        let status = try JSONDecoder().decode(RokidRelayStatusPayload.self, from: data)
        guard status.generation_id >= 0,
              status.bundle_bytes >= 0,
              status.bundle_bytes <= Self.maxBundleBytes else {
            throw PeerFailure.message("眼镜返回的同步状态头部无效")
        }
        return status
    }

    func downloadPortableBundle(expectedBytes: Int, expectedSha256: String) async throws -> Data {
        guard (1...Self.maxBundleBytes).contains(expectedBytes),
              expectedSha256.count == 64 else {
            throw PeerFailure.message("Portable Bundle 摘要或尺寸超出安全边界")
        }
        let raw = try await get("relay/bundle.v9b", limit: expectedBytes, exact: true)
        let actualSha = RokidRelayCrypto.sha256Hex(raw)
        guard actualSha == expectedSha256.lowercased() else {
            throw PeerFailure.message("Portable Bundle 传输 SHA-256 校验失败")
        }
        return raw
    }
}
#endif
