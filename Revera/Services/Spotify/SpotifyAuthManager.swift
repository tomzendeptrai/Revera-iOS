// SPDX-License-Identifier: GPL-3.0-only
// Derived from Myspoti / Revera WebPlayerHost & SpotifyHttp token flow.

import Foundation
import WebKit
import Security

public struct SpotifyWebToken: Codable, Sendable {
    public let accessToken: String
    public let expiresAtMs: Int64
    public let clientId: String
    public let appVersion: String
    public let isAnonymous: Bool

    public var isFresh: Bool {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        return !isAnonymous && !accessToken.isEmpty && (expiresAtMs - nowMs) > 60_000
    }
}

@MainActor
public final class SpotifyAuthManager: NSObject, ObservableObject {
    public nonisolated static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Safari/605.1.15"

    @Published public private(set) var isSignedIn: Bool = false
    @Published public private(set) var currentToken: SpotifyWebToken?
    @Published public var isRefreshingToken: Bool = false
    @Published public var lastAuthError: String?

    private let tokenKey = "revera.spotify.webToken"
    private var hiddenWebView: WKWebView?
    private var pendingContinuations: [CheckedContinuation<SpotifyWebToken, Error>] = []

    public override init() {
        super.init()
        if let saved = loadTokenFromKeychain() {
            self.currentToken = saved
            self.isSignedIn = !saved.isAnonymous
        }
    }

    public func makeLoginWebViewConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        let ucc = WKUserContentController()
        ucc.add(self, name: "reveraAuth")
        ucc.addUserScript(WKUserScript(source: Self.tokenCaptureScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.addUserScript(WKUserScript(source: Self.domInspectScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        config.userContentController = ucc
        return config
    }

    public func validToken(forceRefresh: Bool = false) async throws -> SpotifyWebToken {
        if !forceRefresh, let token = currentToken, token.isFresh {
            return token
        }
        return try await refreshTokenInBackgroundWebView()
    }

    public func handleCapturedToken(_ token: SpotifyWebToken) {
        guard !token.isAnonymous, !token.accessToken.isEmpty else { return }
        self.currentToken = token
        self.isSignedIn = true
        self.isRefreshingToken = false
        self.lastAuthError = nil
        saveTokenToKeychain(token)
        let waiting = pendingContinuations
        pendingContinuations.removeAll()
        for c in waiting { c.resume(returning: token) }
    }

    public func signInWithSpDcCookie(_ rawSpDc: String) async throws -> SpotifyWebToken {
        let spDc = rawSpDc.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spDc.isEmpty else {
            throw NSError(domain: "ReveraAuth", code: 1, userInfo: [NSLocalizedDescriptionKey: "Empty sp_dc cookie"])
        }
        let cookieProps: [HTTPCookiePropertyKey: Any] = [
            .domain: ".spotify.com",
            .path: "/",
            .name: "sp_dc",
            .value: spDc,
            .secure: "TRUE",
            .expires: Date().addingTimeInterval(60 * 60 * 24 * 365)
        ]
        if let cookie = HTTPCookie(properties: cookieProps) {
            await WKWebsiteDataStore.default().httpCookieStore.setCookie(cookie)
        }
        return try await refreshTokenInBackgroundWebView()
    }

    public func signOut() async {
        currentToken = nil
        isSignedIn = false
        deleteTokenFromKeychain()
        UserDefaults.standard.removeObject(forKey: "revera.spotify.clientToken")
        hiddenWebView?.stopLoading()
        hiddenWebView = nil
        let store = WKWebsiteDataStore.default()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        let spotifyRecords = records.filter { $0.displayName.contains("spotify") }
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: spotifyRecords)
    }

    private func refreshTokenInBackgroundWebView() async throws -> SpotifyWebToken {
        isRefreshingToken = true
        return try await withCheckedThrowingContinuation { cont in
            pendingContinuations.append(cont)
            if pendingContinuations.count == 1 {
                let webView = hiddenWebView ?? {
                    let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: makeLoginWebViewConfiguration())
                    wv.customUserAgent = Self.desktopUserAgent
                    self.hiddenWebView = wv
                    return wv
                }()
                if let url = URL(string: "https://open.spotify.com/") {
                    webView.load(URLRequest(url: url))
                }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 18_000_000_000)
                    guard let self, !self.pendingContinuations.isEmpty else { return }
                    self.isRefreshingToken = false
                    let err = NSError(domain: "ReveraAuth", code: 408, userInfo: [
                        NSLocalizedDescriptionKey: "Could not refresh Spotify session. Please sign in again."
                    ])
                    self.lastAuthError = err.localizedDescription
                    let waiting = self.pendingContinuations
                    self.pendingContinuations.removeAll()
                    for c in waiting { c.resume(throwing: err) }
                }
            }
        }
    }

    // MARK: - Keychain Persistence

    private func saveTokenToKeychain(_ token: SpotifyWebToken) {
        guard let data = try? JSONEncoder().encode(token) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: tokenKey,
            kSecAttrService as String: "app.revera.ios"
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        SecItemAdd(item as CFDictionary, nil)
    }

    private func loadTokenFromKeychain() -> SpotifyWebToken? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: tokenKey,
            kSecAttrService as String: "app.revera.ios",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(SpotifyWebToken.self, from: data)
    }

    private func deleteTokenFromKeychain() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: tokenKey,
            kSecAttrService as String: "app.revera.ios"
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Injected Web Player Token Hooks

    private static let tokenCaptureScript = """
    (function() {
      if (window.__reveraHooked) return;
      window.__reveraHooked = true;
      function emit(obj) {
        try {
          if (!obj || !obj.accessToken || obj.isAnonymous) return;
          var ver = '1.2.62.0';
          try {
            var cfg = document.getElementById('appServerConfig');
            if (cfg) {
              var decoded = JSON.parse(atob(cfg.textContent.trim()));
              if (decoded && decoded.clientVersion) ver = decoded.clientVersion;
            }
          } catch (_) {}
          window.webkit.messageHandlers.reveraAuth.postMessage({
            accessToken: String(obj.accessToken),
            expiresAtMs: Number(obj.accessTokenExpirationTimestampMs || (Date.now() + 3300000)),
            clientId: String(obj.clientId || ''),
            appVersion: String(ver),
            isAnonymous: !!obj.isAnonymous
          });
        } catch (_) {}
      }
      var origFetch = window.fetch;
      window.fetch = function() {
        var p = origFetch.apply(this, arguments);
        try {
          var url = (typeof arguments[0] === 'string') ? arguments[0] : (arguments[0] && arguments[0].url || '');
          if (url.indexOf('/api/token') !== -1 || url.indexOf('get_access_token') !== -1) {
            p.then(function(resp) {
              return resp.clone().json().then(emit).catch(function(){});
            }).catch(function(){});
          }
        } catch (_) {}
        return p;
      };
    })();
    """

    private static let domInspectScript = """
    (function() {
      function appVersion() {
        try {
          var cfg = document.getElementById('appServerConfig');
          if (cfg) {
            var d = JSON.parse(atob(cfg.textContent.trim()));
            if (d && d.clientVersion) return String(d.clientVersion);
          }
        } catch (_) {}
        return '1.2.62.0';
      }
      function sendToken(t, ver) {
        if (!t || !t.accessToken || t.isAnonymous) return false;
        window.webkit.messageHandlers.reveraAuth.postMessage({
          accessToken: String(t.accessToken),
          expiresAtMs: Number(t.accessTokenExpirationTimestampMs || (Date.now() + 3300000)),
          clientId: String(t.clientId || ''),
          appVersion: String(ver || appVersion()),
          isAnonymous: !!t.isAnonymous
        });
        return true;
      }
      function findPlatform() {
        var host = document.getElementById('main') || document.body;
        if (!host) return null;
        var roots = [host].concat(Array.prototype.slice.call(host.querySelectorAll('*')));
        for (var i = 0; i < roots.length; i++) {
          var el = roots[i];
          var keys = Object.keys(el);
          var key = null;
          for (var j = 0; j < keys.length; j++) {
            if (keys[j].indexOf('__reactContainer$') === 0) { key = keys[j]; break; }
          }
          if (!key) continue;
          var stack = [el[key]];
          while (stack.length) {
            var f = stack.pop();
            var v = f && f.memoizedProps && f.memoizedProps.value;
            if (v && typeof v === 'object' && typeof v.getRegistry === 'function') return v;
            if (f && f.sibling) stack.push(f.sibling);
            if (f && f.child) stack.push(f.child);
          }
        }
        return null;
      }
      function probe() {
        try {
          if (location.hostname !== 'open.spotify.com') return;
          var el = document.getElementById('session');
          if (el && el.textContent) {
            var s = JSON.parse(el.textContent);
            if (sendToken(s)) return;
          }
          var platform = findPlatform();
          if (platform) {
            var reg = platform.getRegistry();
            var tokenKey = null;
            reg._map.forEach(function(_, k) {
              if (k && k.description === 'TokenProvider') tokenKey = k;
            });
            if (tokenKey) {
              var provider = reg.resolve(tokenKey);
              if (provider && typeof provider.getToken === 'function') {
                provider.getToken().then(function(t) {
                  sendToken(t, platform.version);
                }).catch(function(){});
              }
            }
          }
        } catch (_) {}
      }
      probe();
      setInterval(probe, 1200);
    })();
    """
}

extension SpotifyAuthManager: WKScriptMessageHandler {
    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "reveraAuth", let dict = message.body as? [String: Any] else { return }
        guard let access = dict["accessToken"] as? String, !access.isEmpty else { return }
        let expires: Int64 = (dict["expiresAtMs"] as? NSNumber)?.int64Value ?? Int64(Date().timeIntervalSince1970 * 1000) + 3_300_000
        let clientId = dict["clientId"] as? String ?? ""
        let appVersion = dict["appVersion"] as? String ?? "1.2.62.0"
        let isAnonymous = dict["isAnonymous"] as? Bool ?? false
        let token = SpotifyWebToken(
            accessToken: access,
            expiresAtMs: expires,
            clientId: clientId,
            appVersion: appVersion,
            isAnonymous: isAnonymous
        )
        handleCapturedToken(token)
    }
}
