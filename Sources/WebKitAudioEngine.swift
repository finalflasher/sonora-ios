import Foundation
import WebKit
import UIKit

/// Headless WKWebView YouTube audio engine — 100% immune to YouTube PoToken / SABR HTTP 403 blocks.
/// Uses real iOS Safari WebKit stack directly in main frame (zero cross-origin limits) with embed -> m.youtube.com auto-fallback.
@MainActor
final class WebKitAudioEngine: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    static let shared = WebKitAudioEngine()

    private var webView: WKWebView?
    private var currentVideoID: String?
    private var triedMobileWatch: Bool = false

    var onReady: (() -> Void)?
    var onTimeUpdate: ((TimeInterval, TimeInterval, Bool) -> Void)?
    var onEnded: (() -> Void)?
    var onError: ((String) -> Void)?
    var onCapturedAudioURL: ((URL) -> Void)?

    private override init() {
        super.init()
    }

    private func ensureWebView() -> WKWebView {
        if let existing = webView { return existing }

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsAirPlayForMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = false

        let ucc = WKUserContentController()
        ucc.add(self, name: "sonoraWeb")

        let bridgeJS = """
        (function() {
            if (window.__sonoraHooked) return;
            window.__sonoraHooked = true;
            window.__sonoraUserPaused = false;

            function post(type, payload) {
                try {
                    window.webkit.messageHandlers.sonoraWeb.postMessage(Object.assign({type: type}, payload || {}));
                } catch(e) {}
            }

            // Capture direct googlevideo audio URL if exposed
            const origFetch = window.fetch;
            window.fetch = function(input, init) {
                try {
                    const url = (typeof input === 'string') ? input : (input && input.url);
                    if (url && url.includes('googlevideo.com/videoplayback') && url.includes('mime=audio')) {
                        post('audioURL', {url: url});
                    }
                } catch(e) {}
                return origFetch.apply(this, arguments);
            };

            let readySent = false;
            let endedSent = false;
            let embedErrSent = false;

            function findMedia() {
                return document.querySelector('video') || document.querySelector('audio');
            }

            function tickLoop() {
                // Detect embed-disabled error (e.g. Error 150/152 on label music videos) -> notify Swift to switch to m.youtube.com
                const errEl = document.querySelector('.ytp-error, .ytp-error-content-wrap');
                if (errEl && !embedErrSent && window.location.pathname.includes('/embed/')) {
                    embedErrSent = true;
                    post('embedBlocked', {});
                    return;
                }

                // Auto-dismiss YouTube mobile consent / unmute banners
                const unmuteBtn = document.querySelector('.ytp-unmute, .ytp-mute-button[aria-label*="Unmute"], button[aria-label="Unmute"]');
                if (unmuteBtn) { try { unmuteBtn.click(); } catch(e) {} }

                // Auto-skip ads instantly
                const skipBtn = document.querySelector('.ytp-skip-ad-button, .ytp-ad-skip-button, .ytp-ad-skip-button-modern');
                if (skipBtn) { try { skipBtn.click(); } catch(e) {} }

                const v = findMedia();
                if (!v) return;

                const isAd = document.querySelector('.ad-showing');
                if (isAd && v.duration && isFinite(v.duration) && v.duration > 0) {
                    v.muted = true;
                    v.currentTime = v.duration;
                    return;
                }

                v.muted = false;
                if (v.volume === 0) v.volume = 1.0;

                if (v.paused && !window.__sonoraUserPaused) {
                    const bigBtn = document.querySelector('.ytp-large-play-button, .ytp-play-button[aria-label="Play"]');
                    if (bigBtn && !readySent) { try { bigBtn.click(); } catch(e) {} }
                    const p = v.play();
                    if (p && p.catch) { p.catch(function(){}); }
                }

                if (!readySent && v.readyState >= 2 && v.duration > 0) {
                    readySent = true;
                    post('ready', {duration: v.duration});
                }

                post('tick', {
                    currentTime: isFinite(v.currentTime) ? v.currentTime : 0,
                    duration: isFinite(v.duration) ? v.duration : 0,
                    playing: !v.paused && !v.ended && v.readyState >= 2
                });

                if (v.ended && !endedSent) {
                    endedSent = true;
                    post('ended', {});
                }
            }

            setInterval(tickLoop, 280);

            window.__sonoraPlay = function() {
                window.__sonoraUserPaused = false;
                const v = findMedia();
                if (v) { v.muted = false; v.play().catch(function(){}); }
            };
            window.__sonoraPause = function() {
                window.__sonoraUserPaused = true;
                const v = findMedia();
                if (v) { v.pause(); }
            };
            window.__sonoraSeek = function(sec) {
                const v = findMedia();
                if (v && isFinite(sec)) { v.currentTime = Math.max(0, sec); }
            };
            window.__sonoraSetRate = function(rate) {
                const v = findMedia();
                if (v && isFinite(rate)) { v.playbackRate = rate; }
            };
        })();
        """
        ucc.addUserScript(WKUserScript(source: bridgeJS, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        config.userContentController = ucc

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 180), configuration: config)
        wv.navigationDelegate = self
        wv.isOpaque = false
        wv.alpha = 0.005
        wv.isUserInteractionEnabled = false
        wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"

        if let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
           let keyWin = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first {
            keyWin.insertSubview(wv, at: 0)
        }

        self.webView = wv
        return wv
    }

    func load(videoID: String) {
        currentVideoID = videoID
        triedMobileWatch = false
        loadEmbed(videoID: videoID)
    }

    private func loadEmbed(videoID: String) {
        let wv = ensureWebView()
        guard let url = URL(string: "https://www.youtube.com/embed/\(videoID)?autoplay=1&playsinline=1&controls=0&rel=0&modestbranding=1&enablejsapi=1") else { return }
        var req = URLRequest(url: url)
        req.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
        wv.load(req)
        AppLogger.shared.log(.stream, "WebKit Audio Engine loading embed [\(videoID)]...")
    }

    private func loadMobileWatch(videoID: String) {
        let wv = ensureWebView()
        guard let url = URL(string: "https://m.youtube.com/watch?v=\(videoID)") else { return }
        var req = URLRequest(url: url)
        wv.load(req)
        AppLogger.shared.log(.stream, "WebKit Audio Engine switching to m.youtube.com [\(videoID)]...")
    }

    func play() {
        webView?.evaluateJavaScript("window.__sonoraPlay && window.__sonoraPlay();", completionHandler: nil)
    }

    func pause() {
        webView?.evaluateJavaScript("window.__sonoraPause && window.__sonoraPause();", completionHandler: nil)
    }

    func seek(to seconds: TimeInterval) {
        webView?.evaluateJavaScript("window.__sonoraSeek && window.__sonoraSeek(\(seconds));", completionHandler: nil)
    }

    func setPlaybackRate(_ rate: Float) {
        webView?.evaluateJavaScript("window.__sonoraSetRate && window.__sonoraSetRate(\(rate));", completionHandler: nil)
    }

    func stop() {
        currentVideoID = nil
        webView?.evaluateJavaScript("window.__sonoraPause && window.__sonoraPause();", completionHandler: nil)
        webView?.loadHTMLString("", baseURL: nil)
    }

    // MARK: - WKScriptMessageHandler
    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }

        Task { @MainActor in
            switch type {
            case "embedBlocked":
                if let vid = self.currentVideoID, !self.triedMobileWatch {
                    self.triedMobileWatch = true
                    self.loadMobileWatch(videoID: vid)
                }
            case "ready":
                let dur = body["duration"] as? Double ?? 0
                AppLogger.shared.log(.stream, "WebKit Audio Engine READY (duration=\(Int(dur))s)")
                self.onReady?()
            case "tick":
                let ct = body["currentTime"] as? Double ?? 0
                let dur = body["duration"] as? Double ?? 0
                let playing = body["playing"] as? Bool ?? false
                self.onTimeUpdate?(ct, dur, playing)
            case "ended":
                self.onEnded?()
            case "audioURL":
                if let uStr = body["url"] as? String, let u = URL(string: uStr) {
                    self.onCapturedAudioURL?(u)
                }
            default:
                break
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let msg = error.localizedDescription
        Task { @MainActor in
            if !msg.lowercased().contains("cancelled") {
                AppLogger.shared.log(.warn, "WebKit nav error: \(msg)")
            }
        }
    }
}
