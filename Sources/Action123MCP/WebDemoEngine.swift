import Foundation
import AppKit
import WebKit
import AVFoundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Action123Core

public enum WebDemoError: LocalizedError {
    case invalidURL(String)
    case navigationFailed(String)
    case navigationTimeout(String, Double)
    case javascriptTimeout(String, Double)
    case writerSetupFailed
    case writerFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw): return "Invalid URL: \(raw)"
        case .navigationFailed(let msg): return "Navigation failed: \(msg)"
        case .navigationTimeout(let url, let seconds): return "Navigation timed out after \(Int(seconds))s: \(url)"
        case .javascriptTimeout(let context, let seconds): return "JavaScript evaluation timed out after \(Int(seconds))s (\(context))"
        case .writerSetupFailed: return "Failed to initialize video writer for demo."
        case .writerFailed(let msg): return "Demo video writer/export failed: \(msg)"
        }
    }
}

/// Headless WebKit browser + 60fps choreographer that inspects web apps, logs in via Keychain secrets,
/// generates storyboards, and renders 4K 60fps Action123 demo videos.
@MainActor
public final class WebDemoEngine: NSObject, WKNavigationDelegate {
    private let viewportSize = CGSize(width: 1440, height: 900)
    private var window: NSWindow?
    private var webView: WKWebView?
    private var navContinuation: CheckedContinuation<Void, Error>?
    private var navTimeoutTask: Task<Void, Never>?

    public override init() {
        super.init()
    }

    public func close() {
        navTimeoutTask?.cancel()
        navTimeoutTask = nil
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        webView?.navigationDelegate = nil
        webView = nil
    }

    func ensureWebView() -> WKWebView {
        if let webView { return webView }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")
        // Phase 1: Virtual clock + native timer preservation + :hover cloner at documentStart
        config.userContentController.addUserScript(WKUserScript(
            source: VirtualClockScript.documentStartJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        // Legacy (always-visible) scrollbars reserve a blank gutter that pushes the page off-center in the video.
        config.userContentController.addUserScript(WKUserScript(
            source: """
            const style = document.createElement('style');
            style.textContent = 'html { scrollbar-width: none !important; }';
            document.documentElement.appendChild(style);
            """,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))

        let view = WKWebView(frame: CGRect(origin: .zero, size: viewportSize), configuration: config)
        view.navigationDelegate = self
        // Keep standard opaque background so pages without explicit body background render cleanly.
        view.setValue(true, forKey: "drawsBackground")

        // Non-activating, click-through floating NSPanel with alpha 0.001 keeps WindowServer
        // occlusionState = .visible (so document.visibilityState === "visible", CSS transitions
        // and requestAnimationFrame advance at full speed) without showing the window or stealing focus.
        let screenOrigin = NSScreen.main?.visibleFrame.origin ?? .zero
        let hostPanel = NSPanel(
            contentRect: CGRect(origin: screenOrigin, size: viewportSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hostPanel.isReleasedWhenClosed = false
        hostPanel.ignoresMouseEvents = true
        hostPanel.alphaValue = 0.001
        hostPanel.level = .floating
        hostPanel.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .stationary, .fullScreenAuxiliary]
        hostPanel.contentView = view
        hostPanel.orderFrontRegardless()

        self.window = hostPanel
        self.webView = view
        return view
    }

    public func load(urlString: String, hideSelectors: [String] = [], timeoutSeconds: Double = 20.0) async throws {
        guard let url = URL(string: urlString) else {
            throw WebDemoError.invalidURL(urlString)
        }
        let view = ensureWebView()
        navTimeoutTask?.cancel()
        navTimeoutTask = nil
        if let pending = navContinuation {
            navContinuation = nil
            pending.resume(throwing: WebDemoError.navigationFailed("Superseded by a new navigation request."))
        }
        defer {
            navTimeoutTask?.cancel()
            navTimeoutTask = nil
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.navContinuation = continuation
            self.navTimeoutTask = Task { @MainActor [weak self, weak view] in
                try? await Task.sleep(nanoseconds: UInt64(max(timeoutSeconds, 1.0) * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                if let cont = self.navContinuation {
                    self.navContinuation = nil
                    view?.stopLoading()
                    cont.resume(throwing: WebDemoError.navigationTimeout(urlString, timeoutSeconds))
                }
            }
            view.load(URLRequest(url: url))
        }
        await waitForPageReady(maxSeconds: 5.0)
        if !hideSelectors.isEmpty {
            await applyHideSelectors(hideSelectors)
        }
    }

    /// Evaluates JavaScript with an explicit timeout (default 20s) so a hung page/observer never stalls MCP calls.
    public func evaluateJavaScriptWithTimeout(
        _ script: String,
        timeoutSeconds: Double = 20.0,
        context: String = "script"
    ) async throws -> Any? {
        let view = ensureWebView()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Any?, Error>) in
            var settled = false
            let timerTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(max(timeoutSeconds, 0.5) * 1_000_000_000))
                guard !Task.isCancelled, !settled else { return }
                settled = true
                continuation.resume(throwing: WebDemoError.javascriptTimeout(context, timeoutSeconds))
            }
            view.evaluateJavaScript(script) { result, error in
                Task { @MainActor in
                    guard !settled else { return }
                    settled = true
                    timerTask.cancel()
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: result)
                    }
                }
            }
        }
    }

    /// Injects CSS to hide specified selectors, scoping Bootstrap backdrop hiding & scroll restoration
    /// strictly to open hidden modal(s) without triggering MutationObserver loops.
    public func applyHideSelectors(_ selectors: [String]) async {
        guard !selectors.isEmpty else { return }
        let detectModalJS = """
        (function() {
            const sels = \(jsJSONArray(selectors));
            if (document.body && document.body.classList.contains('modal-open')) return true;
            for (const s of sels) {
                try {
                    const el = document.querySelector(s);
                    if (el && (el.classList.contains('modal') || el.closest('.modal') || el.querySelector('[data-bs-dismiss="modal"]'))) {
                        return true;
                    }
                } catch (_) {}
            }
            return false;
        })();
        """
        let hasBootstrapModal = (try? await evaluateJavaScriptWithTimeout(detectModalJS, timeoutSeconds: 20.0, context: "applyHideSelectors.detect") as? Bool) ?? false
        let css = HideSelectorsCSS.build(selectors: selectors, hasBootstrapModal: hasBootstrapModal)
        guard !css.isEmpty else { return }

        let injectJS = VirtualClockScript.buildScopedHideSelectorsJS(
            selectorsJSON: jsJSONArray(selectors),
            cssJSON: jsString(css)
        )
        _ = try? await evaluateJavaScriptWithTimeout(injectJS, timeoutSeconds: 20.0, context: "applyHideSelectors.inject")
    }

    /// Waits for `document.readyState === 'complete'` and visible `<img>` / `background-image` assets (max 5s).
    public func waitForPageReady(maxSeconds: Double = 5.0) async {
        let view = ensureWebView()
        let deadline = Date().addingTimeInterval(maxSeconds)
        while view.isLoading && Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let remainingMs = max(200, Int(deadline.timeIntervalSinceNow * 1000))
        let js = """
        const _setTimeout = (window.__a123Native && window.__a123Native.setTimeout) || window.setTimeout.bind(window);
        const _clearTimeout = (window.__a123Native && window.__a123Native.clearTimeout) || window.clearTimeout.bind(window);
        return await new Promise((resolve) => {
            const timer = _setTimeout(() => resolve(true), \(remainingMs));
            function done() {
                _clearTimeout(timer);
                resolve(true);
            }
            function checkAssets() {
                const vw = window.innerWidth;
                const vh = window.innerHeight;
                const isInViewport = (el) => {
                    const r = el.getBoundingClientRect();
                    return r.width > 0 && r.height > 0 && r.bottom >= 0 && r.top <= vh && r.right >= 0 && r.left <= vw;
                };
                const promises = [];
                for (const img of document.querySelectorAll('img')) {
                    if (!isInViewport(img) || img.complete) continue;
                    promises.push(new Promise((res) => {
                        img.addEventListener('load', res, { once: true });
                        img.addEventListener('error', res, { once: true });
                    }));
                }
                for (const el of document.querySelectorAll('*')) {
                    if (!isInViewport(el)) continue;
                    const bg = window.getComputedStyle(el).backgroundImage;
                    if (!bg || bg === 'none') continue;
                    const matches = bg.match(/url\\((["']?)(.*?)\\1\\)/g);
                    if (!matches) continue;
                    for (const m of matches) {
                        const url = m.replace(/^url\\((["']?)/, '').replace(/(["']?)\\)$/, '');
                        if (!url || url.startsWith('data:')) continue;
                        promises.push(new Promise((res) => {
                            const pre = new Image();
                            pre.onload = res;
                            pre.onerror = res;
                            pre.src = url;
                        }));
                    }
                }
                if (promises.length === 0) {
                    done();
                } else {
                    Promise.all(promises).then(done).catch(done);
                }
            }
            if (document.readyState === 'complete') {
                checkAssets();
            } else {
                window.addEventListener('load', checkAssets, { once: true });
            }
        });
        """
        _ = try? await view.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .page)
    }

    nonisolated public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            self.navTimeoutTask?.cancel()
            self.navTimeoutTask = nil
            self.navContinuation?.resume()
            self.navContinuation = nil
        }
    }

    nonisolated public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            self.navTimeoutTask?.cancel()
            self.navTimeoutTask = nil
            self.navContinuation?.resume(throwing: WebDemoError.navigationFailed(error.localizedDescription))
            self.navContinuation = nil
        }
    }

    nonisolated public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            self.navTimeoutTask?.cancel()
            self.navTimeoutTask = nil
            self.navContinuation?.resume(throwing: WebDemoError.navigationFailed(error.localizedDescription))
            self.navContinuation = nil
        }
    }

    // MARK: - Authentication with Keychain Secrets

    public func performLoginIfNeeded(login: LoginPlan?) async throws {
        guard let login else { return }
        if let loginUrl = login.loginUrl, !loginUrl.isEmpty {
            try await load(urlString: loginUrl)
        }

        let view = ensureWebView()
        let hasPasswordField = (try? await view.evaluateJavaScript("Boolean(document.querySelector('input[type=\"password\"]'))") as? Bool) ?? false
        if !hasPasswordField && login.loginUrl == nil {
            return
        }

        if let userKey = login.usernameSecret {
            let username = try SecretsStore.resolve(key: userKey)
            let sel = login.usernameSelector ?? "input[type=\"email\"], input[name*=\"user\"], input[name*=\"email\"], input[type=\"text\"]"
            try await fillInput(selector: sel, value: username)
        }

        if let passKey = login.passwordSecret {
            let password = try SecretsStore.resolve(key: passKey)
            let sel = login.passwordSelector ?? "input[type=\"password\"]"
            try await fillInput(selector: sel, value: password)
        }

        let submitSel = login.submitSelector ?? "button[type=\"submit\"], input[type=\"submit\"]"
        _ = try? await view.evaluateJavaScript("window.__a123AllowSubmit = true; document.querySelector(\(jsString(submitSel)))?.click(); window.__a123AllowSubmit = false;")
        let waitSec = login.waitAfterLoginSeconds ?? 2.5
        try await Task.sleep(nanoseconds: UInt64(waitSec * 1_000_000_000))
    }

    private func fillInput(selector: String, value: String) async throws {
        let view = ensureWebView()
        let script = """
        (function() {
            const el = document.querySelector(\(jsString(selector)));
            if (!el) return false;
            el.focus();
            const proto = el.tagName === 'TEXTAREA' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
            const setter = Object.getOwnPropertyDescriptor(proto, 'value').set;
            setter.call(el, \(jsString(value)));
            el.dispatchEvent(new Event('input', { bubbles: true }));
            el.dispatchEvent(new Event('change', { bubbles: true }));
            return true;
        })();
        """
        _ = try await view.evaluateJavaScript(script)
    }

    // MARK: - DOM Inspection

    public func inspect(urlString: String, login: LoginPlan? = nil, hideSelectors: [String] = []) async throws -> WebInspectionReport {
        try await load(urlString: urlString, hideSelectors: hideSelectors)
        if let login {
            try await performLoginIfNeeded(login: login)
            if login.loginUrl != nil {
                try await load(urlString: urlString, hideSelectors: hideSelectors)
            } else if !hideSelectors.isEmpty {
                await applyHideSelectors(hideSelectors)
            }
        }

        _ = ensureWebView()
        let js = """
        (function() {
            function isVisible(el) {
                const style = window.getComputedStyle(el);
                if (style.display === 'none' || style.visibility === 'hidden' || parseFloat(style.opacity) === 0) return false;
                const r = el.getBoundingClientRect();
                if (r.width < 20 || r.height < 16) return false;
                if (r.right < 0 || r.left > window.innerWidth) return false;
                return true;
            }
            \(VirtualClockScript.uniqueSelectorHelperJS)
            function uniqueSelector(el) { return uniqueSel(el); }
            function pick(els, role, limit, skipHomeLinks) {
                const out = [];
                const seen = new Set();
                for (const el of els) {
                    if (!isVisible(el)) continue;
                    const text = (el.innerText || el.getAttribute('aria-label') || '').trim().replace(/\\s+/g, ' ').slice(0, 70);
                    if (skipHomeLinks) {
                        const href = el.getAttribute('href') || '';
                        if (href === '/' || href === '#') continue;
                        if (text.length < 2) continue;
                    }
                    const sel = uniqueSelector(el);
                    if (!sel || seen.has(sel)) continue;
                    seen.add(sel);
                    const r = el.getBoundingClientRect();
                    out.push({
                        tag: el.tagName.toLowerCase(),
                        role: role,
                        text: text,
                        selector: sel,
                        x: r.left + r.width / 2,
                        y: r.top + r.height / 2 + window.scrollY,
                        width: r.width,
                        height: r.height
                    });
                    if (out.length >= limit) break;
                }
                return out;
            }
            function isAboveFoldVisible(el) {
                if (!isVisible(el)) return false;
                if (el.closest('.modal, [role="dialog"], .carousel-item:not(.active), [aria-hidden="true"]')) return false;
                const r = el.getBoundingClientRect();
                return r.top >= -10 && r.bottom <= window.innerHeight * 1.05 && r.top < window.innerHeight * 0.92;
            }
            const rawHeadingEls = Array.from(document.querySelectorAll('h1, h2, h3')).filter(isVisible);
            const aboveFoldHeadings = rawHeadingEls
                .filter(isAboveFoldVisible)
                .map(h => (h.innerText || '').trim().replace(/\\s+/g, ' '))
                .filter(t => t.length >= 3 && !/^[\\d\\s.,$%+-]+$/.test(t));
            const allHeadings = rawHeadingEls
                .map(h => (h.innerText || '').trim().replace(/\\s+/g, ' '))
                .filter(t => t.length >= 3 && !/^[\\d\\s.,$%+-]+$/.test(t));
            // Above-the-fold visible headings always come first; ignore hidden or below-the-fold headings for heroHeading
            const headings = Array.from(new Set([...aboveFoldHeadings, ...allHeadings])).slice(0, 12);
            // Empty string signals "inspected, no visible heading above the fold" so director uses defaultHook
            const heroHeading = aboveFoldHeadings.length > 0 ? aboveFoldHeadings[0] : '';
            const navItems = pick(document.querySelectorAll('nav a, aside a, [role="navigation"] a, [role="tab"]'), 'nav', 10, true);
            const actions = pick(document.querySelectorAll('main a[href], main button, section a[href], section button, a[href], button'), 'action', 14, true);
            const widgets = pick(document.querySelectorAll('canvas, table, [class*="chart"], [class*="card"], [class*="metric"], [class*="kpi"]'), 'widget', 10, false);
            const overlayCandidates = [];
            const seenOverlays = new Set();
            for (const el of document.querySelectorAll('[role="dialog"], [aria-modal="true"], .modal.show, .modal[style*="display: block"], [class*="cookie"], [class*="banner"], [class*="popup"], [class*="modal"], div, aside, section')) {
                const st = window.getComputedStyle(el);
                if (st.display === 'none' || st.visibility === 'hidden') continue;
                const isExplicitDialog = el.getAttribute('role') === 'dialog'
                    || el.getAttribute('aria-modal') === 'true'
                    || (el.classList.contains('modal') && el.classList.contains('show'));
                const isDialog = isExplicitDialog || el.classList.contains('modal');
                // Do not discard role="dialog", aria-modal="true", or .modal.show even if opacity is still 0 (e.g. mid-fade).
                if (!isExplicitDialog && parseFloat(st.opacity) === 0) continue;
                const isFixed = st.position === 'fixed' || st.position === 'sticky';
                const z = parseInt(st.zIndex, 10);
                if (!isDialog && !(isFixed && !Number.isNaN(z) && z >= 10)) continue;
                const r = el.getBoundingClientRect();
                if (r.width < 200 || r.height < 100) continue;
                if (r.right < 0 || r.left > window.innerWidth) continue;
                // Exclude standard top navigation headers
                if (r.top <= 10 && r.height < 96 && !isDialog) continue;
                const sel = uniqueSelector(el);
                if (!sel || seenOverlays.has(sel)) continue;
                seenOverlays.add(sel);
                const text = (el.innerText || '').trim().replace(/\\s+/g, ' ').slice(0, 70);
                overlayCandidates.push({
                    tag: el.tagName.toLowerCase(),
                    role: 'overlay',
                    text: text,
                    selector: sel,
                    x: r.left + r.width / 2,
                    y: r.top + r.height / 2 + window.scrollY,
                    width: r.width,
                    height: r.height
                });
                if (overlayCandidates.length >= 8) break;
            }
            const authDetected = Boolean(document.querySelector('input[type="password"]'));
            const hasSidebarOrCharts = navItems.length >= 3 && (widgets.length >= 2 || document.querySelectorAll('aside, table, canvas').length > 0);
            const pageType = authDetected ? 'auth_wall' : (hasSidebarOrCharts ? 'dashboard' : 'landing_page');

            const rawHtmlLang = (document.documentElement.getAttribute('lang')
                || document.querySelector('meta[http-equiv="content-language"]')?.getAttribute('content')
                || '').trim().toLowerCase();
            const visibleSample = ((document.title || '') + ' ' + headings.join(' ') + ' ' + (document.body?.innerText || '').slice(0, 2200));
            const ctaActionRegex = /\\b(solicitar|cotizar|cotización|contáctanos|contactanos|contactar|comenzar|empezar|probar|agendar|regístrate|registrate|descubrir|start|try|book|request|contact us|get started|schedule|demo|sign up|free trial|learn more)\\b/i;
            const navNoiseRegex = /^(inicio|home|nosotros|about|about us|servicios|services|noticias|news|blog|contacto|contact|menú|menu|estadísticas|estadisticas|productos|products|empresa|quiénes somos|quienes somos)$/i;
            const ctaCandidate = actions.find(a =>
                a.text && a.text.length >= 3 && a.text.length <= 40
                && ctaActionRegex.test(a.text)
                && !navNoiseRegex.test(a.text.trim())
                && !/(login|iniciar sesión|cerrar|logout|delete|eliminar)/i.test(a.text)
            );

            const metaDescEl = document.querySelector('meta[name="description"], meta[property="og:description"]');
            const metaDescription = (metaDescEl && metaDescEl.getAttribute('content') ? metaDescEl.getAttribute('content') : '').trim().replace(/\\s+/g, ' ').slice(0, 180) || null;

            return JSON.stringify({
                url: window.location.href,
                title: document.title || window.location.hostname,
                pageType: pageType,
                authDetected: authDetected,
                viewportWidth: window.innerWidth,
                viewportHeight: window.innerHeight,
                scrollHeight: Math.max(document.body.scrollHeight, document.documentElement.scrollHeight),
                headings: headings,
                navigationItems: navItems,
                primaryActions: actions,
                dashboardWidgets: widgets,
                overlays: overlayCandidates,
                visibilityState: document.visibilityState,
                language: rawHtmlLang || null,
                visibleSample: visibleSample,
                primaryCtaText: ctaCandidate ? ctaCandidate.text : null,
                heroHeading: heroHeading,
                metaDescription: metaDescription
            });
        })();
        """

        guard let jsonStr = try await evaluateJavaScriptWithTimeout(js, timeoutSeconds: 20.0, context: "inspect") as? String,
              let data = jsonStr.data(using: .utf8) else {
            throw WebDemoError.navigationFailed("Failed to serialize DOM inspection.")
        }
        struct RawInspection: Decodable {
            let url: String
            let title: String
            let pageType: String
            let authDetected: Bool
            let viewportWidth: Double
            let viewportHeight: Double
            let scrollHeight: Double
            let headings: [String]
            let navigationItems: [InspectedElement]
            let primaryActions: [InspectedElement]
            let dashboardWidgets: [InspectedElement]
            let overlays: [InspectedElement]?
            let visibilityState: String?
            let language: String?
            let visibleSample: String?
            let primaryCtaText: String?
            let heroHeading: String?
            let metaDescription: String?
        }
        let raw = try JSONDecoder().decode(RawInspection.self, from: data)
        let detectedLang = VirtualClockScript.detectLanguage(
            visibleText: raw.visibleSample ?? ([raw.title] + raw.headings).joined(separator: " "),
            htmlLang: raw.language
        )
        return WebInspectionReport(
            url: raw.url,
            title: raw.title,
            pageType: raw.pageType,
            authDetected: raw.authDetected,
            viewportWidth: raw.viewportWidth,
            viewportHeight: raw.viewportHeight,
            scrollHeight: raw.scrollHeight,
            headings: raw.headings,
            navigationItems: raw.navigationItems,
            primaryActions: raw.primaryActions,
            dashboardWidgets: raw.dashboardWidgets,
            overlays: raw.overlays,
            visibilityState: raw.visibilityState,
            language: detectedLang,
            primaryCtaText: raw.primaryCtaText,
            heroHeading: raw.heroHeading,
            metaDescription: raw.metaDescription
        )
    }

    // MARK: - Storyboard Generator

    public func generateStoryboard(
        from report: WebInspectionReport,
        productDescription: String? = nil,
        demoStyle: String = "auto",
        targetDuration: Double = 16.0,
        zoomScale: Double = 1.5
    ) -> DemoStoryboard {
        let resolvedType: String
        if demoStyle == "landing_tour" {
            resolvedType = "landing_page"
        } else if demoStyle == "dashboard_walkthrough" {
            resolvedType = "dashboard"
        } else {
            resolvedType = report.pageType == "dashboard" ? "dashboard" : "landing_page"
        }

        var scenes: [DemoScene] = []
        let summary = productDescription ?? (report.headings.first ?? report.title)

        if resolvedType == "dashboard" {
            scenes.append(DemoScene(
                title: "Dashboard Overview",
                caption: "Full overview of \(report.title)",
                steps: [
                    DemoStep(action: .scrollTo, scrollY: 0, duration: 1.5),
                    DemoStep(action: .wait, duration: 0.8)
                ]
            ))

            if let firstWidget = report.dashboardWidgets.first {
                scenes.append(DemoScene(
                    title: "Key Metrics & Analytics",
                    caption: firstWidget.text.isEmpty ? "Highlight core KPIs" : firstWidget.text,
                    steps: [
                        DemoStep(action: .hover, selector: firstWidget.selector, zoomScale: zoomScale, duration: 2.2)
                    ]
                ))
            }

            for nav in report.navigationItems.prefix(2) {
                scenes.append(DemoScene(
                    title: "Explore \(nav.text)",
                    caption: "Navigate to \(nav.text)",
                    steps: [
                        DemoStep(action: .click, selector: nav.selector, zoomScale: zoomScale, duration: 2.2),
                        DemoStep(action: .wait, duration: 1.2)
                    ]
                ))
            }

            if report.scrollHeight > report.viewportHeight * 1.2 {
                scenes.append(DemoScene(
                    title: "Data & Details",
                    caption: "Scroll through detailed records",
                    steps: [
                        DemoStep(action: .scrollTo, scrollY: min(report.scrollHeight * 0.45, 700), duration: 2.0),
                        DemoStep(action: .wait, duration: 1.0)
                    ]
                ))
            }
        } else {
            scenes.append(DemoScene(
                title: "Hero & Value Proposition",
                caption: summary,
                steps: [
                    DemoStep(action: .scrollTo, scrollY: 0, duration: 1.6),
                    DemoStep(action: .wait, duration: 0.8)
                ]
            ))

            let scrollTargets = [
                report.scrollHeight * 0.25,
                report.scrollHeight * 0.55
            ].filter { $0 > 120 && $0 < report.scrollHeight }

            for (idx, y) in scrollTargets.enumerated() {
                let heading = report.headings.dropFirst(idx + 1).first ?? "Product Highlights"
                scenes.append(DemoScene(
                    title: heading,
                    caption: heading,
                    steps: [
                        DemoStep(action: .scrollTo, scrollY: y, duration: 2.2),
                        DemoStep(action: .wait, duration: 1.0)
                    ]
                ))
            }

            if let cta = report.primaryActions.first(where: { $0.y > 120 }) ?? report.primaryActions.first {
                scenes.append(DemoScene(
                    title: "Primary Action: \(cta.text)",
                    caption: "Focus on \(cta.text)",
                    steps: [
                        DemoStep(action: .scrollTo, scrollY: max(0, cta.y - report.viewportHeight * 0.45), duration: 1.4),
                        DemoStep(action: .click, selector: cta.selector, zoomScale: zoomScale, duration: 2.2)
                    ]
                ))
            }
        }

        let rawTotal = scenes.flatMap(\.steps).reduce(0.0) { $0 + $1.duration }
        if rawTotal > 0 {
            let factor = max(0.6, min(1.8, targetDuration / rawTotal))
            for i in scenes.indices {
                for j in scenes[i].steps.indices {
                    scenes[i].steps[j].duration = (scenes[i].steps[j].duration * factor * 10).rounded() / 10
                }
            }
        }

        return DemoStoryboard(
            title: "\(report.title) — Product Demo",
            url: report.url,
            productType: resolvedType,
            productSummary: summary,
            scenes: scenes
        )
    }

    // MARK: - 60fps Demo Recorder + 4K Exporter

    public func recordDemo(
        storyboard: DemoStoryboard,
        login: LoginPlan? = nil,
        destinationURL: URL,
        style: CanvasStyle = CanvasStyle(),
        motion: MotionConfig = MotionConfig(),
        hideSelectors: [String] = [],
        captionsEnabled: Bool = true,
        introCard: TitleCardSpec? = nil,
        outroCard: TitleCardSpec? = nil
    ) async throws -> (outputURL: URL, duration: Double, zoomCount: Int, warnings: [String], capturedSnapshots: Int) {
        try await load(urlString: storyboard.url, hideSelectors: hideSelectors)
        if let login {
            try await performLoginIfNeeded(login: login)
            if login.loginUrl != nil {
                try await load(urlString: storyboard.url, hideSelectors: hideSelectors)
            } else if !hideSelectors.isEmpty {
                await applyHideSelectors(hideSelectors)
            }
        }

        let view = ensureWebView()
        let sessionID = UUID().uuidString
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("Action123MCP", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let rawVideoURL = tempDir.appendingPathComponent("raw-\(sessionID).mov")
        let eventsURL = tempDir.appendingPathComponent("events-\(sessionID).json")
        // Keep intermediate rawVideoURL & eventsURL until export finishes successfully.

        let is4K = style.activeResolution == .uhd4K
        let captureScale: CGFloat = is4K ? 4.0 : 2.0
        let captureWidth = Int(viewportSize.width * captureScale)
        let captureHeight = Int(viewportSize.height * captureScale)
        let backingScale = max(view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0, 1.0)

        let writer = try AVAssetWriter(outputURL: rawVideoURL, fileType: .mov)
        let rawCodec: AVVideoCodecType = is4K ? .hevc : .h264
        let rawBitrate = is4K ? 75_000_000 : 32_000_000
        let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: rawCodec,
            AVVideoWidthKey: captureWidth,
            AVVideoHeightKey: captureHeight,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: rawBitrate,
                AVVideoExpectedSourceFrameRateKey: 60,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoMaxKeyFrameIntervalKey: 30
            ]
        ])
        writerInput.expectsMediaDataInRealTime = false

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: writerInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: captureWidth,
                kCVPixelBufferHeightKey as String: captureHeight
            ]
        )

        guard writer.canAdd(writerInput) else { throw WebDemoError.writerSetupFailed }
        writer.add(writerInput)
        guard writer.startWriting() else {
            throw WebDemoError.writerFailed("Failed to start intermediate writer: \(writer.error?.localizedDescription ?? "unknown")")
        }
        writer.startSession(atSourceTime: .zero)

        var cursorEvents: [CursorEvent] = []
        var zoomSegments: [ZoomSegment] = []
        var captionSegments: [CaptionSegment] = []
        var titleCards: [TitleCardData] = []
        var pageTransitions: [PageTransition] = []
        var warnings: [String] = StoryboardValidator.validate(storyboard)
        var currentCursor = CGPoint(x: 0.5, y: 0.5)
        var currentScrollY: Double = 0
        var elapsed: TimeInterval = 0
        var frameIndex: Int64 = 0
        var capturedSnapshots = 0

        let snapConfig = WKSnapshotConfiguration()
        snapConfig.snapshotWidth = NSNumber(value: Int((Double(captureWidth) / Double(backingScale)).rounded()))

        var lastBuffer: CVPixelBuffer?

        func captureFreshBuffer() async throws -> CVPixelBuffer? {
            let image = try await view.takeSnapshot(configuration: snapConfig)
            capturedSnapshots += 1
            if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
               let pool = adaptor.pixelBufferPool {
                return makePixelBuffer(from: cgImage, pool: pool, width: captureWidth, height: captureHeight)
            }
            return nil
        }

        func appendFrame(_ buffer: CVPixelBuffer) async throws {
            while !writerInput.isReadyForMoreMediaData {
                guard writer.status == .writing else {
                    throw WebDemoError.writerFailed("Intermediate writer stopped before frame \(frameIndex): \(writer.error?.localizedDescription ?? "status \(writer.status.rawValue)")")
                }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            let appended = adaptor.append(buffer, withPresentationTime: CMTime(value: frameIndex, timescale: 60))
            guard appended else {
                throw WebDemoError.writerFailed("adaptor.append failed at frame \(frameIndex): \(writer.error?.localizedDescription ?? "status \(writer.status.rawValue)")")
            }
            frameIndex += 1
        }

        func resolveCardBackground(_ raw: String?) -> CanvasStyle.BackgroundPreset? {
            guard let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
            return CanvasStyle.BackgroundPreset(rawValue: name)
                ?? CanvasStyle.BackgroundPreset.allCases.first { $0.rawValue.caseInsensitiveCompare(name) == .orderedSame }
        }

        let effectiveCaptionsEnabled = captionsEnabled && (storyboard.captionsEnabled ?? true)

        // Optional Intro Title Card
        let resolvedIntro = introCard ?? storyboard.introCard
        if let intro = resolvedIntro {
            let introDur = max(intro.duration ?? 2.0, 0.8)
            titleCards.append(TitleCardData(
                startTime: elapsed,
                endTime: elapsed + introDur,
                title: intro.title,
                subtitle: intro.subtitle,
                cta: intro.cta,
                logoPath: intro.logoPath,
                fadeOut: true,
                background: resolveCardBackground(intro.background)
            ))
            lastBuffer = try await captureFreshBuffer()
            let introFrames = max(1, Int((introDur * 60).rounded()))
            for _ in 0..<introFrames {
                if let buf = lastBuffer { try await appendFrame(buf) }
            }
            elapsed += introDur
        }

        // Flatten scenes into (step, sceneCaption, sceneIndex, sceneTitle) tuples
        var flatSteps: [(step: DemoStep, sceneCaption: String, sceneIndex: Int, sceneTitle: String)] = []
        for (sIdx, scene) in storyboard.scenes.enumerated() {
            for step in scene.steps {
                flatSteps.append((step, scene.caption, sIdx, scene.title))
            }
        }
        var activeZoomSelector: String?
        var currentlyHoveredSelector: String?
        var lastSceneIndex = -1
        var skippedScenes: Set<Int> = []

        /// Steps virtual clock and captures frames while modal/backdrop close animations finish (up to 45 frames = 0.75s).
        func settleModalCloseFrames(maxFrames: Int = 45) async throws {
            await enableVirtualClock()
            var settled = 0
            for _ in 0..<maxFrames {
                let st = await stepVirtualClock(ms: 1000.0 / 60.0)
                let stillOpen = !(await visibleOpenModals()).isEmpty
                let backdropActive = await hasVisibleOrTransitioningModalBackdrop()
                if st.dirty || st.activeAnimations > 0 || st.pendingRAF > 0 || stillOpen || backdropActive {
                    if let fresh = try await captureFreshBuffer() { lastBuffer = fresh }
                    settled = 0
                } else {
                    settled += 1
                }
                cursorEvents.append(CursorEvent(timestamp: elapsed, normalizedX: currentCursor.x, normalizedY: currentCursor.y, kind: .move))
                if let buf = lastBuffer { try await appendFrame(buf) }
                elapsed += 1.0 / 60.0
                if !stillOpen && !backdropActive && st.activeAnimations == 0 && st.pendingRAF == 0 && settled >= 2 {
                    break
                }
            }
            await disableVirtualClock()
        }

        /// Verifies open modals are closed, falling back to each modal's own `[data-bs-dismiss]` then `Escape`.
        /// Returns remaining still-open modal selectors (empty if all closed cleanly).
        func forceVerifyModalsClosed(contextLabel: String) async throws -> [String] {
            var open = await visibleOpenModals()
            if open.isEmpty { return [] }

            // Fallback 1: click each open modal's own [data-bs-dismiss] / close button
            for m in open {
                if let dismissSel = m.dismissSelector, !dismissSel.isEmpty {
                    await enableVirtualClock()
                    _ = try? await dispatchMouseEvents(selector: dismissSel, isClick: true)
                    try await settleModalCloseFrames()
                }
            }
            open = await visibleOpenModals()
            if open.isEmpty { return [] }

            // Fallback 2: Escape key on each remaining open modal
            for m in open {
                await enableVirtualClock()
                await pressKey(key: "Escape", selector: m.selector)
                try await settleModalCloseFrames()
            }
            open = await visibleOpenModals()
            if !open.isEmpty {
                let list = open.map(\.selector).joined(separator: ", ")
                warnings.append("Modal remained open after close attempts (\(contextLabel)): \(list)")
            }
            return open.map(\.selector)
        }

        for (stepIdx, entry) in flatSteps.enumerated() {
            if skippedScenes.contains(entry.sceneIndex) {
                continue
            }
            let step = entry.step

            // Scene boundary guard: never run a new scene while an unrelated modal is still open.
            if entry.sceneIndex != lastSceneIndex {
                lastSceneIndex = entry.sceneIndex
                let openBeforeScene = await visibleOpenModals()
                if !openBeforeScene.isEmpty {
                    let targetSel = step.selector ?? step.focusSelector
                    var targetsOpenModal = false
                    if let tSel = targetSel {
                        for om in openBeforeScene {
                            if tSel == om.selector {
                                targetsOpenModal = true
                                break
                            }
                            if await isSelectorInsideModal(selector: tSel, modalSelector: om.selector) {
                                targetsOpenModal = true
                                break
                            }
                        }
                    }
                    if !targetsOpenModal {
                        let remaining = try await forceVerifyModalsClosed(contextLabel: "before scene '\(entry.sceneTitle)'")
                        if !remaining.isEmpty {
                            warnings.append("Skipped scene '\(entry.sceneTitle)' because modal \(remaining.joined(separator: ", ")) could not be closed.")
                            skippedScenes.insert(entry.sceneIndex)
                            continue
                        }
                    }
                }
            }

            // Never begin the next step while a .modal-backdrop is still visible or transitioning
            // (unless this step intentionally interacts with or dismisses a currently open modal).
            let openBeforeStep = await visibleOpenModals()
            var stepTargetsOpenModal = false
            if !openBeforeStep.isEmpty {
                if step.action == .pressKey && (step.key ?? step.text ?? "").lowercased() == "escape" {
                    stepTargetsOpenModal = true
                } else if let tSel = step.selector ?? step.focusSelector {
                    for om in openBeforeStep {
                        if tSel == om.selector {
                            stepTargetsOpenModal = true
                            break
                        }
                        if await isSelectorInsideModal(selector: tSel, modalSelector: om.selector) {
                            stepTargetsOpenModal = true
                            break
                        }
                    }
                }
            }
            if !stepTargetsOpenModal {
                let backdropStillActive = await hasVisibleOrTransitioningModalBackdrop()
                if backdropStillActive {
                    try await settleModalCloseFrames(maxFrames: 60)
                }
            }
            // Handle navigation / go_back / wait_for before choreography
            if step.action == .navigate, let targetURL = step.url {
                await setHover(selector: nil)
                currentlyHoveredSelector = nil
                await disableVirtualClock()
                pageTransitions.append(PageTransition(time: elapsed, duration: 0.30))
                try await load(urlString: targetURL, hideSelectors: hideSelectors)
                lastBuffer = try await captureFreshBuffer()
                let navFrames = max(1, Int((max(step.duration, 0.4) * 60).rounded()))
                for f in 0..<navFrames {
                    let t = elapsed + Double(f) / 60.0
                    cursorEvents.append(CursorEvent(timestamp: t, normalizedX: currentCursor.x, normalizedY: currentCursor.y, kind: .move))
                    if let buf = lastBuffer { try await appendFrame(buf) }
                }
                elapsed += Double(navFrames) / 60.0
                activeZoomSelector = nil
                continue
            }

            if step.action == .goBack {
                await setHover(selector: nil)
                currentlyHoveredSelector = nil
                await disableVirtualClock()
                pageTransitions.append(PageTransition(time: elapsed, duration: 0.30))
                _ = try? await view.evaluateJavaScript("window.history.back()")
                try? await Task.sleep(nanoseconds: 200_000_000)
                await waitForPageReady(maxSeconds: 5.0)
                if !hideSelectors.isEmpty { await applyHideSelectors(hideSelectors) }
                lastBuffer = try await captureFreshBuffer()
                let backFrames = max(1, Int((max(step.duration, 0.4) * 60).rounded()))
                for f in 0..<backFrames {
                    let t = elapsed + Double(f) / 60.0
                    cursorEvents.append(CursorEvent(timestamp: t, normalizedX: currentCursor.x, normalizedY: currentCursor.y, kind: .move))
                    if let buf = lastBuffer { try await appendFrame(buf) }
                }
                elapsed += Double(backFrames) / 60.0
                activeZoomSelector = nil
                continue
            }

            if step.action == .waitFor, let sel = step.selector {
                await disableVirtualClock()
                let appeared = await waitForSelector(sel, timeout: step.timeout ?? 5.0)
                if !appeared {
                    warnings.append("wait_for timed out waiting for selector: \(sel)")
                }
                lastBuffer = try await captureFreshBuffer()
                continue
            }

            // Read real window.scrollY at start of step
            await disableVirtualClock()
            currentScrollY = await readCurrentScrollY()

            let isSelectorStep: Bool = {
                switch step.action {
                case .hover, .click, .typeText, .typeSecret, .selectOption, .pressKey, .drag: return true
                default: return false
                }
            }()

            // Clear previous hover if moving to a different element
            if let prevHover = currentlyHoveredSelector, prevHover != step.selector {
                await setHover(selector: nil)
                currentlyHoveredSelector = nil
            }

            var targetPoint = currentCursor
            var selectorFound = true
            if let selector = step.selector {
                if let scrollInfo = try await elementScrollTarget(selector: selector) {
                    if scrollInfo.needsScroll, abs(scrollInfo.targetScrollY - currentScrollY) > 2 {
                        let preScrollFrames = 30 // 0.5s smooth pre-scroll
                        let preStartY = currentScrollY
                        for pf in 0..<preScrollFrames {
                            let p = Double(pf) / Double(max(preScrollFrames - 1, 1))
                            let sy = preStartY + (scrollInfo.targetScrollY - preStartY) * MotionEngine.easeInOut(p)
                            await scrollAndWaitRAF(y: sy)
                            let tPre = elapsed + Double(pf) / 60.0
                            cursorEvents.append(CursorEvent(timestamp: tPre, normalizedX: currentCursor.x, normalizedY: currentCursor.y, kind: .move))
                            if let fresh = try await captureFreshBuffer() { lastBuffer = fresh }
                            if let buf = lastBuffer { try await appendFrame(buf) }
                        }
                        currentScrollY = scrollInfo.targetScrollY
                        elapsed += Double(preScrollFrames) / 60.0
                    }
                    if let pt = try await elementCenterNormalized(selector: selector) {
                        targetPoint = pt
                    }
                } else {
                    selectorFound = false
                    warnings.append("Selector not found: \(selector)")
                }
            }

            // Safety check for click/submit actions
            var blockedBySafety = false
            if step.action == .click, selectorFound, let sel = step.selector {
                let allowSubmit = step.allowSubmit ?? false
                if await checkBlockedAction(selector: sel, allowSubmit: allowSubmit) {
                    blockedBySafety = true
                    warnings.append("Blocked unsafe/submit action on selector: \(sel) (set allowSubmit=true to allow form submit)")
                }
            }

            let stepStart = elapsed
            let hasFocusSelector = (step.focusSelector != nil && !(step.focusSelector ?? "").isEmpty)
            // When focusSelector is set, defer zoom creation until the result element is visible and stable
            // under the virtual clock (instead of zooming prematurely onto the trigger button).
            let effectiveZoomScale: Double? = (selectorFound && !hasFocusSelector && (step.zoomScale ?? 1.0) > 1.001)
                ? (step.zoomScale ?? motion.zoomScale)
                : nil
            let hasZoom = (effectiveZoomScale ?? 1.0) > 1.001

            let nextStep = (stepIdx + 1 < flatSteps.count) ? flatSteps[stepIdx + 1].step : nil
            let nextHasSameSelectorZoom = hasZoom
                && step.selector != nil
                && nextStep?.selector == step.selector
                && (nextStep?.zoomScale ?? 1.0) > 1.001
            let continuingSameSelector = hasZoom && step.selector != nil && activeZoomSelector == step.selector

            let navigatesAway: Bool
            if step.action == .click, selectorFound, !blockedBySafety, let sel = step.selector {
                navigatesAway = (try? await isNavigationLink(selector: sel)) ?? false
            } else {
                navigatesAway = false
            }

            // Pre-compute progressive typing schedule for type_text / type_secret
            var typingSchedule: [(frame: Int, partial: String, char: String)] = []
            var typingTotalDuration: Double = 0
            var resolvedTypingMasked = false
            if selectorFound, (step.action == .typeText || step.action == .typeSecret) {
                let rawString: String
                if step.action == .typeSecret, let key = step.secretKey {
                    rawString = (try? SecretsStore.resolve(key: key)) ?? ""
                    resolvedTypingMasked = true
                } else {
                    rawString = step.text ?? ""
                }
                var accMs = 0
                var built = ""
                for (ci, ch) in rawString.enumerated() {
                    accMs += VirtualClockScript.typingDelayMs(character: ch, index: ci)
                    built.append(ch)
                    let fOffset = Int((Double(accMs) / 1000.0 * 60.0).rounded())
                    typingSchedule.append((fOffset, built, String(ch)))
                }
                typingTotalDuration = Double(accMs) / 1000.0 + 0.25
            }

            let requestedHold = max(step.hold ?? motion.minHold, typingTotalDuration)
            let plan: StepChoreographyPlan
            if isSelectorStep && selectorFound {
                plan = DemoChoreographer.planSelectorStep(
                    startTime: stepStart,
                    requestedDuration: step.duration,
                    targetPoint: targetPoint,
                    zoomScale: effectiveZoomScale,
                    moveDuration: step.cursorMoveDuration ?? motion.cursorMoveDuration,
                    zoomDelay: step.zoomDelay ?? motion.zoomDelay,
                    zoomInDuration: step.zoomInDuration ?? motion.zoomInDuration,
                    zoomOutDuration: step.zoomOutDuration ?? motion.zoomOutDuration,
                    holdDuration: requestedHold,
                    continuingSameSelector: continuingSameSelector,
                    holdingForNextSameSelector: nextHasSameSelectorZoom && !navigatesAway,
                    clickAtEndForNavigation: navigatesAway
                )
            } else {
                let dur = max(step.duration, 0.3)
                plan = StepChoreographyPlan(
                    startTime: stepStart,
                    moveDuration: 0,
                    delayDuration: 0,
                    zoomInDuration: 0,
                    holdDuration: dur,
                    zoomOutDuration: 0,
                    totalDuration: dur,
                    actionTime: stepStart + dur,
                    zoomSegment: nil
                )
            }

            if let seg = plan.zoomSegment {
                zoomSegments.append(seg)
                activeZoomSelector = step.selector
            } else if continuingSameSelector, !zoomSegments.isEmpty {
                zoomSegments[zoomSegments.count - 1].endTime = stepStart + plan.totalDuration
                if !nextHasSameSelectorZoom || navigatesAway {
                    zoomSegments[zoomSegments.count - 1].zoomOutDuration = step.zoomOutDuration ?? motion.zoomOutDuration
                    activeZoomSelector = nil
                }
            } else {
                activeZoomSelector = nil
            }
            if nextHasSameSelectorZoom && !navigatesAway && hasZoom {
                activeZoomSelector = step.selector
            } else if !nextHasSameSelectorZoom {
                activeZoomSelector = nil
            }

            // Record caption segment for this step if enabled
            let rawCaption = step.caption ?? entry.sceneCaption
            let cleanCaption = CaptionOverlay.sanitize(rawCaption, maxWords: 6)
            var captionIdxForStep: Int?
            if effectiveCaptionsEnabled && !cleanCaption.isEmpty {
                if let lastCap = captionSegments.last, lastCap.text == cleanCaption, abs(lastCap.endTime - stepStart) < 0.05 {
                    captionIdxForStep = captionSegments.count - 1
                    captionSegments[captionSegments.count - 1] = CaptionSegment(
                        startTime: lastCap.startTime,
                        endTime: stepStart + plan.totalDuration,
                        text: cleanCaption
                    )
                } else {
                    captionIdxForStep = captionSegments.count
                    captionSegments.append(CaptionSegment(
                        startTime: stepStart,
                        endTime: stepStart + plan.totalDuration,
                        text: cleanCaption
                    ))
                }
            }

            var framesInStep = max(1, Int((plan.totalDuration * 60).rounded()))
            let startScrollY = currentScrollY
            let targetScrollY = step.scrollY ?? currentScrollY
            var didTriggerAction = false
            var actionTriggerFrame = Int.max
            var nextTypingIdx = 0
            var dragStarted = false
            var dragEnded = false

            // Deferred focusSelector state: wait under virtual clock until visible and stable
            var awaitingFocusResult = hasFocusSelector && selectorFound && !navigatesAway
            var lastFocusRect: CGRect?
            var focusStableStreak = 0
            var focusWaitFrames = 0
            let maxFocusWaitFrames = 45 // up to 0.75s under virtual clock

            // Enable virtual clock for dynamic selector steps (not raw page scroll)
            let useVirtualClock = isSelectorStep && selectorFound && !navigatesAway
            if useVirtualClock {
                await enableVirtualClock()
            }

            var f = 0
            while f < framesInStep {
                let frameOffset = Double(f) / 60.0
                let t = stepStart + frameOffset

                var cx: Double
                var cy: Double
                if plan.moveDuration > 0.001 {
                    let moveProgress = min(max(frameOffset / plan.moveDuration, 0.0), 1.0)
                    let easedMove = MotionEngine.easeInOut(moveProgress)
                    cx = currentCursor.x + (targetPoint.x - currentCursor.x) * easedMove
                    cy = currentCursor.y + (targetPoint.y - currentCursor.y) * easedMove
                } else {
                    cx = targetPoint.x
                    cy = targetPoint.y
                }

                // Drag cursor motion during hold
                if step.action == .drag, didTriggerAction, let sel = step.selector {
                    let dx = step.deltaX ?? 180
                    let dy = step.deltaY ?? 0
                    let dragFrames = max(1, Int((max(plan.holdDuration * 0.7, 0.3) * 60).rounded()))
                    let dragElapsed = f - actionTriggerFrame
                    if dragElapsed >= 0 && dragElapsed <= dragFrames {
                        let dp = Double(dragElapsed) / Double(dragFrames)
                        let ep = MotionEngine.easeInOut(dp)
                        if !dragStarted {
                            dragStarted = true
                            await dispatchDrag(from: sel, dx: dx, dy: dy, progress: 0, phase: "start")
                        }
                        await dispatchDrag(from: sel, dx: dx, dy: dy, progress: ep, phase: "move")
                        cx = min(max(targetPoint.x + (dx / Double(viewportSize.width)) * ep, 0.02), 0.98)
                        cy = min(max(targetPoint.y + (dy / Double(viewportSize.height)) * ep, 0.02), 0.98)
                        if dragElapsed == dragFrames && !dragEnded {
                            dragEnded = true
                            await dispatchDrag(from: sel, dx: dx, dy: dy, progress: 1.0, phase: "end")
                        }
                    }
                }

                cursorEvents.append(CursorEvent(timestamp: t, normalizedX: cx, normalizedY: cy, kind: .move))

                var domMutated = false

                if step.action == .scrollTo && abs(targetScrollY - startScrollY) > 1 {
                    let progress = Double(f) / Double(max(framesInStep - 1, 1))
                    let eased = MotionEngine.easeInOut(progress)
                    let sy = startScrollY + (targetScrollY - startScrollY) * eased
                    await scrollAndWaitRAF(y: sy)
                    currentScrollY = sy
                    domMutated = true
                }

                if selectorFound && !didTriggerAction && (t >= plan.actionTime - 0.0001 || (navigatesAway && f == framesInStep - 1)) {
                    didTriggerAction = true
                    actionTriggerFrame = f

                    if step.action == .hover, let sel = step.selector {
                        await setHover(selector: sel)
                        currentlyHoveredSelector = sel
                        domMutated = true
                    } else if step.action == .click, let sel = step.selector {
                        if !blockedBySafety {
                            let beforeURL = view.url?.absoluteString
                            await setHover(selector: sel)
                            currentlyHoveredSelector = sel
                            let explicitSubmit = (step.allowSubmit == true)
                            if explicitSubmit {
                                _ = try? await view.evaluateJavaScript("window.__a123AllowSubmit = true;")
                            }
                            _ = try? await dispatchMouseEvents(selector: sel, isClick: true)
                            if explicitSubmit {
                                _ = try? await view.evaluateJavaScript("window.__a123AllowSubmit = false;")
                            }
                            cursorEvents.append(CursorEvent(timestamp: t, normalizedX: targetPoint.x, normalizedY: targetPoint.y, kind: .leftClick))
                            if navigatesAway {
                                await disableVirtualClock()
                                pageTransitions.append(PageTransition(time: t, duration: 0.30))
                                try? await Task.sleep(nanoseconds: 150_000_000)
                                await waitForPageReady(maxSeconds: 5.0)
                                if !hideSelectors.isEmpty { await applyHideSelectors(hideSelectors) }
                                if view.url?.absoluteString != beforeURL {
                                    currentScrollY = await readCurrentScrollY()
                                }
                            }
                            domMutated = true
                        }
                    } else if step.action == .selectOption, let sel = step.selector {
                        await selectOption(selector: sel, value: step.value ?? step.text)
                        cursorEvents.append(CursorEvent(timestamp: t, normalizedX: targetPoint.x, normalizedY: targetPoint.y, kind: .leftClick))
                        domMutated = true
                    } else if step.action == .pressKey {
                        await pressKey(key: step.key ?? step.text ?? "Enter", selector: step.selector)
                        domMutated = true
                    } else if step.action == .drag, let sel = step.selector {
                        cursorEvents.append(CursorEvent(timestamp: t, normalizedX: targetPoint.x, normalizedY: targetPoint.y, kind: .leftClick))
                        dragStarted = true
                        await dispatchDrag(from: sel, dx: step.deltaX ?? 180, dy: step.deltaY ?? 0, progress: 0, phase: "start")
                        domMutated = true
                    }
                }

                // Progressive character-by-character typing across frames
                if didTriggerAction, let sel = step.selector, (step.action == .typeText || step.action == .typeSecret) {
                    let framesSinceAction = f - actionTriggerFrame
                    while nextTypingIdx < typingSchedule.count && typingSchedule[nextTypingIdx].frame <= framesSinceAction {
                        let item = typingSchedule[nextTypingIdx]
                        await typeCharacter(selector: sel, currentValue: item.partial, char: item.char, masked: resolvedTypingMasked)
                        nextTypingIdx += 1
                        domMutated = true
                    }
                }

                // Advance virtual clock by exact 1/60s and check if animations/DOM are active
                var clockDirty = false
                if useVirtualClock {
                    let stepStatus = await stepVirtualClock(ms: 1000.0 / 60.0)
                    clockDirty = stepStatus.dirty || stepStatus.activeAnimations > 0 || stepStatus.pendingRAF > 0
                }

                // Wait under the virtual clock until focusSelector is visible and stable, then move the camera
                if didTriggerAction && awaitingFocusResult, let focusSel = step.focusSelector, !focusSel.isEmpty {
                    focusWaitFrames += 1
                    let rect = await elementVisibleNormalizedRect(selector: focusSel)
                    if let rect {
                        if let prev = lastFocusRect,
                           abs(rect.origin.x - prev.origin.x) < 0.005,
                           abs(rect.origin.y - prev.origin.y) < 0.005,
                           abs(rect.width - prev.width) < 0.005,
                           abs(rect.height - prev.height) < 0.005 {
                            focusStableStreak += 1
                        } else {
                            focusStableStreak = 1
                        }
                        lastFocusRect = rect
                    } else {
                        focusStableStreak = 0
                        lastFocusRect = nil
                    }

                    let reachedTimeout = focusWaitFrames >= maxFocusWaitFrames
                    var hoverTooltipRect: CGRect? = nil
                    var tooltipReady = true
                    if step.action == .hover {
                        hoverTooltipRect = await visibleTooltipNormalizedRect()
                        // Give React/Recharts tooltips up to 10 virtual frames (~166ms) to appear before locking zoom
                        if hoverTooltipRect == nil && focusWaitFrames < 10 {
                            tooltipReady = false
                        }
                    }

                    if (focusStableStreak >= 2 && tooltipReady) || (reachedTimeout && lastFocusRect != nil) {
                        if let resolvedRect = lastFocusRect {
                            let zIn = max(step.zoomInDuration ?? motion.zoomInDuration, 0.1)
                            let zOut = max(step.zoomOutDuration ?? motion.zoomOutDuration, 0.1)
                            let zHold = max(requestedHold, 0.8)
                            let preferredScale = step.zoomScale ?? VirtualClockScript.focusZoomScale(
                                normalizedWidth: Double(resolvedRect.width),
                                normalizedHeight: Double(resolvedRect.height)
                            )

                            // If a tooltip is visible (e.g. Recharts hover tooltip), frame the union of the
                            // hovered element + tooltip + focus container so labels are NEVER clipped!
                            var finalFocusX = Double(resolvedRect.midX)
                            var finalFocusY = Double(resolvedRect.midY)
                            var finalScale = preferredScale
                            if step.action == .hover {
                                let tooltipRect: CGRect?
                                if let existingTip = hoverTooltipRect {
                                    tooltipRect = existingTip
                                } else {
                                    tooltipRect = await visibleTooltipNormalizedRect()
                                }
                                let elemRect: CGRect
                                if let sel = step.selector, let r = await elementVisibleNormalizedRect(selector: sel) {
                                    elemRect = r
                                } else {
                                    elemRect = resolvedRect
                                }
                                let baseRect = elemRect.union(resolvedRect)
                                let framed = VirtualClockScript.frameContainingElementAndTooltip(
                                    elementRect: baseRect,
                                    tooltipRect: tooltipRect,
                                    preferredScale: preferredScale
                                )
                                finalFocusX = framed.focusX
                                finalFocusY = framed.focusY
                                finalScale = framed.zoomScale
                            }

                            let segEnd = t + zIn + zHold + zOut
                            zoomSegments.append(ZoomSegment(
                                startTime: t,
                                endTime: segEnd,
                                focusX: finalFocusX,
                                focusY: finalFocusY,
                                followsCursor: false,
                                zoomScale: finalScale,
                                zoomInDuration: zIn,
                                zoomOutDuration: zOut
                            ))
                            let requiredTotalFrames = Int(((segEnd - stepStart) * 60.0).rounded())
                            if requiredTotalFrames > framesInStep {
                                framesInStep = requiredTotalFrames
                                if let cIdx = captionIdxForStep, cIdx < captionSegments.count {
                                    let existing = captionSegments[cIdx]
                                    captionSegments[cIdx] = CaptionSegment(
                                        startTime: existing.startTime,
                                        endTime: stepStart + Double(framesInStep) / 60.0,
                                        text: existing.text
                                    )
                                }
                            }
                        }
                        awaitingFocusResult = false
                    } else if reachedTimeout {
                        warnings.append("focusSelector not visible/stable after action: \(focusSel)")
                        awaitingFocusResult = false
                    }
                }

                // Capture every frame while animating or DOM changed; reuse lastBuffer only when still
                let shouldSnapshot = (lastBuffer == nil) || domMutated || clockDirty
                if shouldSnapshot {
                    if let fresh = try await captureFreshBuffer() {
                        lastBuffer = fresh
                    }
                }

                if let buf = lastBuffer {
                    try await appendFrame(buf)
                }
                f += 1
            }

            currentCursor = targetPoint
            elapsed += Double(framesInStep) / 60.0

            // Point #2 & Backdrop settle: If this step attempted to close a modal (Escape or dismiss/close button),
            // finish any remaining modal/backdrop fade-out BEFORE disabling the virtual clock so Bootstrap's
            // queued transition timers complete cleanly, then verify no modal or backdrop remains.
            let wasModalCloseAttempt: Bool = {
                if step.action == .pressKey && (step.key ?? step.text ?? "").lowercased() == "escape" {
                    return true
                }
                if step.action == .click, let sel = step.selector?.lowercased() {
                    return sel.contains("dismiss") || sel.contains("btn-close") || sel.contains("modal-close") || sel.contains("modal-footer") || sel.contains(".close")
                }
                return false
            }()
            if wasModalCloseAttempt {
                let openNow = await visibleOpenModals()
                let backdropNow = await hasVisibleOrTransitioningModalBackdrop()
                if !openNow.isEmpty || backdropNow {
                    try await settleModalCloseFrames(maxFrames: 45)
                    let stillOpenAfterSettle = await visibleOpenModals()
                    if !stillOpenAfterSettle.isEmpty {
                        _ = try await forceVerifyModalsClosed(contextLabel: "after close step '\(step.selector ?? step.key ?? "Escape")'")
                    }
                    if await hasVisibleOrTransitioningModalBackdrop() {
                        try await settleModalCloseFrames(maxFrames: 45)
                    }
                }
            }
            if useVirtualClock {
                await disableVirtualClock()
            }
        }

        // Clear any lingering hover
        await setHover(selector: nil)

        // Optional Outro Title Card (must NOT fade out at the end)
        let resolvedOutro = outroCard ?? storyboard.outroCard
        if let outro = resolvedOutro {
            let outroDur = max(outro.duration ?? 2.2, 0.8)
            titleCards.append(TitleCardData(
                startTime: elapsed,
                endTime: elapsed + outroDur,
                title: outro.title,
                subtitle: outro.subtitle,
                cta: outro.cta,
                logoPath: outro.logoPath,
                fadeOut: false,
                background: resolveCardBackground(outro.background)
            ))
            let outroFrames = max(1, Int((outroDur * 60).rounded()))
            for _ in 0..<outroFrames {
                if let buf = lastBuffer { try await appendFrame(buf) }
            }
            elapsed += Double(outroFrames) / 60.0
        }

        writer.endSession(atSourceTime: CMTime(value: frameIndex, timescale: 60))
        writerInput.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw WebDemoError.writerFailed(
                "Intermediate video finalization failed (status \(writer.status.rawValue)): \(writer.error?.localizedDescription ?? "unknown"). Intermediate preserved at \(rawVideoURL.path)"
            )
        }

        let eventData = try JSONEncoder().encode(cursorEvents)
        try eventData.write(to: eventsURL)

        var finalStyle = style
        finalStyle.showCaptions = effectiveCaptionsEnabled

        let session = RecordingSession(
            rawVideoURL: rawVideoURL,
            eventsURL: eventsURL,
            duration: elapsed,
            captureSize: CGSize(width: captureWidth, height: captureHeight),
            zoomSegments: zoomSegments,
            style: finalStyle,
            captionSegments: captionSegments.isEmpty ? nil : captionSegments,
            titleCards: titleCards.isEmpty ? nil : titleCards,
            pageTransitions: pageTransitions.isEmpty ? nil : pageTransitions
        )

        // Retry export without re-capturing if transient decoding fails; preserve intermediate until export succeeds.
        let maxExportAttempts = 3
        var lastExportError: Error?
        for attempt in 1...maxExportAttempts {
            do {
                let exporter = VideoExporter()
                try await exporter.export(
                    session: session,
                    events: cursorEvents,
                    destinationURL: destinationURL,
                    outputSize: finalStyle.outputSize,
                    format: .h264
                ) { _ in }
                lastExportError = nil
                break
            } catch {
                lastExportError = error
                if attempt < maxExportAttempts {
                    warnings.append("Export attempt \(attempt) failed (\(error.localizedDescription)); retrying from preserved intermediate without re-capturing.")
                    try? await Task.sleep(nanoseconds: 400_000_000)
                }
            }
        }

        if let exportError = lastExportError {
            throw WebDemoError.writerFailed(
                "\(exportError.localizedDescription) (retried \(maxExportAttempts)x; intermediate preserved at \(rawVideoURL.path))"
            )
        }

        // Clean up temporary intermediate files only after final export succeeds
        try? FileManager.default.removeItem(at: rawVideoURL)
        try? FileManager.default.removeItem(at: eventsURL)

        return (destinationURL, elapsed, zoomSegments.count, warnings, capturedSnapshots)
    }

    private func isNavigationLink(selector: String) async throws -> Bool {
        let view = ensureWebView()
        let js = """
        (function() {
            const el = document.querySelector(\(jsString(selector)));
            if (!el) return false;
            const link = el.closest('a[href]');
            if (!link) return false;
            const href = (link.getAttribute('href') || '').trim();
            return href.length > 0 && !href.startsWith('#') && !href.startsWith('javascript:');
        })();
        """
        return (try? await view.evaluateJavaScript(js) as? Bool) ?? false
    }

    // MARK: - 4K Video Cover / Thumbnail Generator

    public func captureCoverImage(
        urlString: String,
        login: LoginPlan? = nil,
        scrollY: Double = 0,
        destinationURL: URL,
        style: CanvasStyle = CanvasStyle(),
        hideSelectors: [String] = []
    ) async throws -> (outputURL: URL, size: CGSize) {
        try await load(urlString: urlString, hideSelectors: hideSelectors)
        if let login {
            try await performLoginIfNeeded(login: login)
            if login.loginUrl != nil {
                try await load(urlString: urlString, hideSelectors: hideSelectors)
            } else if !hideSelectors.isEmpty {
                await applyHideSelectors(hideSelectors)
            }
        }

        let view = ensureWebView()
        await scrollAndWaitRAF(y: scrollY)
        try await Task.sleep(nanoseconds: 250_000_000)

        let backingScale = max(view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0, 1.0)
        let coverCaptureWidth: Double = style.activeResolution == .uhd4K ? 3840.0 : 2880.0
        let snapConfig = WKSnapshotConfiguration()
        snapConfig.snapshotWidth = NSNumber(value: Int((coverCaptureWidth / Double(backingScale)).rounded()))
        let image = try await view.takeSnapshot(configuration: snapConfig)
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw WebDemoError.navigationFailed("Failed to capture web snapshot for cover.")
        }

        var coverStyle = style
        coverStyle.autoZoomEnabled = false
        coverStyle.cursorStyle = .hidden
        coverStyle.clickRippleEnabled = false

        let outputSize = coverStyle.outputSize
        let dummyURL = FileManager.default.temporaryDirectory
        let session = RecordingSession(
            rawVideoURL: dummyURL,
            eventsURL: dummyURL,
            duration: 1.0,
            captureSize: CGSize(width: cgImage.width, height: cgImage.height),
            zoomSegments: [],
            style: coverStyle
        )

        let compositor = FrameCompositor()
        let composited = compositor.frame(
            source: CIImage(cgImage: cgImage),
            at: 0,
            sourceTime: 0,
            session: session,
            events: [],
            outputSize: outputSize
        )

        let bounds = CGRect(origin: .zero, size: outputSize)
        let ciContext = CIContext(options: [.useSoftwareRenderer: false])
        guard let outCG = ciContext.createCGImage(composited, from: bounds) else {
            throw WebDemoError.writerSetupFailed
        }

        try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(destinationURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw WebDemoError.writerSetupFailed
        }
        CGImageDestinationAddImage(dest, outCG, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw WebDemoError.writerSetupFailed
        }

        return (destinationURL, outputSize)
    }

    func dispatchMouseEvents(selector: String, isClick: Bool) async throws {
        let view = ensureWebView()
        let js = """
        (function() {
            const el = document.querySelector(\(jsString(selector)));
            if (!el) return false;
            const r = el.getBoundingClientRect();
            const cx = r.left + r.width / 2;
            const cy = r.top + r.height / 2;
            const opts = { bubbles: true, cancelable: true, view: window, clientX: cx, clientY: cy };
            el.dispatchEvent(new MouseEvent('mouseover', opts));
            el.dispatchEvent(new MouseEvent('mouseenter', opts));
            el.dispatchEvent(new MouseEvent('mousemove', opts));
            if (\(isClick ? "true" : "false")) {
                el.dispatchEvent(new MouseEvent('mousedown', opts));
                el.dispatchEvent(new MouseEvent('mouseup', opts));
                el.click();
            }
            if (window.__a123Clock) {
                window.__a123Clock.markDirty();
                window.__a123Clock.captureNewAnimations();
            }
            return true;
        })();
        """
        _ = try await view.evaluateJavaScript(js)
    }

    func readCurrentScrollY() async -> Double {
        let view = ensureWebView()
        return (try? await view.evaluateJavaScript("Number(window.scrollY || 0)") as? Double) ?? 0
    }

    func scrollAndWaitRAF(y: Double) async {
        let view = ensureWebView()
        let js = """
        window.scrollTo({ top: \(y), behavior: 'instant' });
        const _rAF = (window.__a123Native && window.__a123Native.rAF) || window.requestAnimationFrame.bind(window);
        const _setTimeout = (window.__a123Native && window.__a123Native.setTimeout) || window.setTimeout.bind(window);
        const _clearTimeout = (window.__a123Native && window.__a123Native.clearTimeout) || window.clearTimeout.bind(window);
        return await new Promise((resolve) => {
            const cap = _setTimeout(() => resolve(true), 120);
            _rAF(() => {
                _rAF(() => {
                    _clearTimeout(cap);
                    resolve(true);
                });
            });
        });
        """
        _ = try? await view.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .page)
    }

    func enableVirtualClock() async {
        let view = ensureWebView()
        _ = try? await view.evaluateJavaScript("window.__a123Clock && window.__a123Clock.enable()")
    }

    func disableVirtualClock() async {
        let view = ensureWebView()
        _ = try? await view.evaluateJavaScript("window.__a123Clock && window.__a123Clock.disable()")
    }

    func stepVirtualClock(ms: Double = 1000.0 / 60.0) async -> (dirty: Bool, activeAnimations: Int, pendingRAF: Int) {
        let view = ensureWebView()
        guard let str = try? await view.evaluateJavaScript("window.__a123Clock ? window.__a123Clock.step(\(ms)) : '{\"dirty\":false,\"activeAnimations\":0,\"pendingRAF\":0}'") as? String,
              let data = str.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (false, 0, 0)
        }
        return (
            (dict["dirty"] as? Bool) ?? false,
            (dict["activeAnimations"] as? Int) ?? 0,
            (dict["pendingRAF"] as? Int) ?? 0
        )
    }

    func setHover(selector: String?) async {
        let view = ensureWebView()
        if let selector {
            _ = try? await view.evaluateJavaScript("window.__a123Hover && window.__a123Hover.enter(\(jsString(selector)))")
        } else {
            _ = try? await view.evaluateJavaScript("window.__a123Hover && window.__a123Hover.leave()")
        }
    }

    func typeCharacter(selector: String, currentValue: String, char: String, masked: Bool) async {
        let view = ensureWebView()
        let js = """
        (function() {
            const el = document.querySelector(\(jsString(selector)));
            if (!el) return false;
            el.focus();
            if (\(masked ? "true" : "false") && el.tagName === 'INPUT' && el.type !== 'password') {
                el.type = 'password';
            }
            const k = \(jsString(char));
            el.dispatchEvent(new KeyboardEvent('keydown', { key: k, bubbles: true }));
            el.dispatchEvent(new KeyboardEvent('keypress', { key: k, bubbles: true }));
            const proto = el.tagName === 'TEXTAREA' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
            const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
            if (setter) {
                setter.call(el, \(jsString(currentValue)));
            } else {
                el.value = \(jsString(currentValue));
            }
            el.dispatchEvent(new InputEvent('input', { data: k, inputType: 'insertText', bubbles: true }));
            el.dispatchEvent(new KeyboardEvent('keyup', { key: k, bubbles: true }));
            if (window.__a123Clock) window.__a123Clock.markDirty();
            return true;
        })();
        """
        _ = try? await view.evaluateJavaScript(js)
    }

    func selectOption(selector: String, value: String?) async {
        let view = ensureWebView()
        let valJS = value.map { jsString($0) } ?? "null"
        let js = """
        (function() {
            const el = document.querySelector(\(jsString(selector)));
            if (!el || el.tagName !== 'SELECT') return false;
            const target = \(valJS);
            if (target !== null) {
                for (let i = 0; i < el.options.length; i++) {
                    if (el.options[i].value === target || el.options[i].text.trim() === target) {
                        el.selectedIndex = i;
                        break;
                    }
                }
            } else if (el.options.length > 1) {
                el.selectedIndex = (el.selectedIndex + 1) % el.options.length;
            }
            el.dispatchEvent(new Event('input', { bubbles: true }));
            el.dispatchEvent(new Event('change', { bubbles: true }));
            if (window.__a123Clock) window.__a123Clock.markDirty();
            return true;
        })();
        """
        _ = try? await view.evaluateJavaScript(js)
    }

    func pressKey(key: String, selector: String?) async {
        let view = ensureWebView()
        let selJS = selector.map { jsString($0) } ?? "null"
        let js = """
        (function() {
            const target = (\(selJS) ? document.querySelector(\(selJS)) : null) || document.activeElement || document.body;
            if (target && target.focus) target.focus();
            const opts = { key: \(jsString(key)), bubbles: true, cancelable: true };
            target.dispatchEvent(new KeyboardEvent('keydown', opts));
            target.dispatchEvent(new KeyboardEvent('keypress', opts));
            target.dispatchEvent(new KeyboardEvent('keyup', opts));
            if (window.__a123Clock) {
                window.__a123Clock.markDirty();
                window.__a123Clock.captureNewAnimations();
            }
            return true;
        })();
        """
        _ = try? await view.evaluateJavaScript(js)
    }

    func waitForSelector(_ selector: String, timeout: Double) async -> Bool {
        let view = ensureWebView()
        let deadline = Date().addingTimeInterval(max(timeout, 0.2))
        while Date() < deadline {
            let js = """
            (function() {
                const el = document.querySelector(\(jsString(selector)));
                if (!el) return false;
                const st = window.getComputedStyle(el);
                if (st.display === 'none' || st.visibility === 'hidden') return false;
                const r = el.getBoundingClientRect();
                return r.width > 0 && r.height > 0;
            })();
            """
            if (try? await view.evaluateJavaScript(js) as? Bool) == true {
                return true
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return false
    }

    /// Returns true if any non-hidden `.modal-backdrop` is still visible or mid-transition.
    public func hasVisibleOrTransitioningModalBackdrop() async -> Bool {
        let js = """
        (function() {
            for (const bd of document.querySelectorAll('.modal-backdrop')) {
                if (bd.classList.contains('a123-hidden-backdrop')) continue;
                const st = window.getComputedStyle(bd);
                if (st.display === 'none' || st.visibility === 'hidden') continue;
                const op = parseFloat(st.opacity);
                const anims = typeof bd.getAnimations === 'function'
                    ? bd.getAnimations().filter(a => a.playState === 'running' || a.playState === 'paused')
                    : [];
                if (op > 0.005 || anims.length > 0 || bd.classList.contains('show')) {
                    return true;
                }
            }
            return false;
        })();
        """
        return (try? await evaluateJavaScriptWithTimeout(js, timeoutSeconds: 10.0, context: "hasVisibleOrTransitioningModalBackdrop") as? Bool) ?? false
    }

    func visibleOpenModals() async -> [(selector: String, dismissSelector: String?)] {
        let js = """
        (function() {
            \(VirtualClockScript.uniqueSelectorHelperJS)
            const hiddenSels = window.__a123HiddenSelectors || [];
            function isHiddenByRule(el) {
                for (const s of hiddenSels) {
                    try { if (el.matches(s) || el.closest(s)) return true; } catch (_) {}
                }
                return false;
            }
            const out = [];
            const seen = new Set();
            for (const m of document.querySelectorAll('.modal.show, .modal.in, .modal[style*="display: block"], [role="dialog"][aria-modal="true"], [role="dialog"].show, [role="dialog"].open')) {
                if (isHiddenByRule(m)) continue;
                const st = window.getComputedStyle(m);
                if (st.display === 'none' || st.visibility === 'hidden' || parseFloat(st.opacity) < 0.05) continue;
                const r = m.getBoundingClientRect();
                if (r.width < 20 || r.height < 20) continue;
                const sel = uniqueSel(m);
                if (!sel || seen.has(sel)) continue;
                seen.add(sel);
                const dismiss = m.querySelector('[data-bs-dismiss="modal"], [data-dismiss="modal"], .btn-close, .close, button[aria-label*="close" i], button[aria-label*="cerrar" i], .modal-close');
                const dismissSel = dismiss ? uniqueSel(dismiss) : null;
                out.push({ selector: sel, dismissSelector: dismissSel || null });
            }
            return JSON.stringify(out);
        })();
        """
        struct OpenModalInfo: Decodable {
            let selector: String
            let dismissSelector: String?
        }
        guard let str = try? await evaluateJavaScriptWithTimeout(js, timeoutSeconds: 10.0, context: "visibleOpenModals") as? String,
              let data = str.data(using: .utf8),
              let items = try? JSONDecoder().decode([OpenModalInfo].self, from: data) else {
            return []
        }
        return items.map { ($0.selector, $0.dismissSelector) }
    }

    func isSelectorInsideModal(selector: String, modalSelector: String) async -> Bool {
        let js = """
        (function() {
            try {
                const modal = document.querySelector(\(jsString(modalSelector)));
                const target = document.querySelector(\(jsString(selector)));
                if (!modal || !target) return false;
                return modal === target || modal.contains(target);
            } catch (_) {
                return false;
            }
        })();
        """
        return (try? await evaluateJavaScriptWithTimeout(js, timeoutSeconds: 10.0, context: "isSelectorInsideModal") as? Bool) ?? false
    }

    func checkBlockedAction(selector: String, allowSubmit: Bool) async -> Bool {
        let view = ensureWebView()
        let js = """
        (function() {
            const el = document.querySelector(\(jsString(selector)));
            if (!el) return null;
            return JSON.stringify({
                text: (el.innerText || el.value || el.getAttribute('aria-label') || '').trim(),
                href: el.getAttribute('href') || el.closest('a')?.getAttribute('href') || '',
                type: el.getAttribute('type') || '',
                tag: el.tagName || '',
                insideForm: Boolean(el.closest('form') || el.getAttribute('form'))
            });
        })();
        """
        guard let str = try? await view.evaluateJavaScript(js) as? String,
              let data = str.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return VirtualClockScript.isBlockedInteractiveAction(
            text: (dict["text"] as? String) ?? "",
            href: dict["href"] as? String,
            inputType: dict["type"] as? String,
            tagName: (dict["tag"] as? String) ?? "",
            isInsideForm: (dict["insideForm"] as? Bool) ?? false,
            allowSubmit: allowSubmit
        )
    }

    func visibleTooltipNormalizedRect() async -> CGRect? {
        let view = ensureWebView()
        let js = """
        (function() {
            const sels = ['.recharts-tooltip-wrapper', '[role="tooltip"]', '.tooltip.show', '.tooltip-bubble'];
            for (const q of sels) {
                for (const el of document.querySelectorAll(q)) {
                    const st = window.getComputedStyle(el);
                    if (st.display === 'none' || st.visibility === 'hidden' || parseFloat(st.opacity) < 0.1) continue;
                    const r = el.getBoundingClientRect();
                    const txt = (el.innerText || '').trim();
                    if (r.width <= 10 || r.height <= 10 || txt.length === 0) continue;
                    return JSON.stringify({
                        x: Math.min(Math.max(r.left / window.innerWidth, 0), 1),
                        y: Math.min(Math.max(r.top / window.innerHeight, 0), 1),
                        w: Math.min(Math.max(r.width / window.innerWidth, 0.02), 1),
                        h: Math.min(Math.max(r.height / window.innerHeight, 0.02), 1)
                    });
                }
            }
            return null;
        })();
        """
        guard let str = try? await view.evaluateJavaScript(js) as? String,
              let data = str.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Double],
              let x = dict["x"], let y = dict["y"], let w = dict["w"], let h = dict["h"] else {
            return nil
        }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    func elementVisibleNormalizedRect(selector: String) async -> CGRect? {
        let view = ensureWebView()
        let js = """
        (function() {
            const el = document.querySelector(\(jsString(selector)));
            if (!el) return null;
            const st = window.getComputedStyle(el);
            if (st.display === 'none' || st.visibility === 'hidden' || parseFloat(st.opacity) < 0.85) return null;
            const r = el.getBoundingClientRect();
            if (r.width <= 8 || r.height <= 8) return null;
            return JSON.stringify({
                x: Math.min(Math.max(r.left / window.innerWidth, 0), 1),
                y: Math.min(Math.max(r.top / window.innerHeight, 0), 1),
                w: Math.min(Math.max(r.width / window.innerWidth, 0.02), 1),
                h: Math.min(Math.max(r.height / window.innerHeight, 0.02), 1)
            });
        })();
        """
        guard let str = try? await view.evaluateJavaScript(js) as? String,
              let data = str.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Double],
              let x = dict["x"], let y = dict["y"], let w = dict["w"], let h = dict["h"] else {
            return nil
        }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    func elementNormalizedRect(selector: String) async -> CGRect? {
        let view = ensureWebView()
        let js = """
        (function() {
            const el = document.querySelector(\(jsString(selector)));
            if (!el) return null;
            const r = el.getBoundingClientRect();
            if (r.width <= 0 || r.height <= 0) return null;
            return JSON.stringify({
                x: Math.min(Math.max(r.left / window.innerWidth, 0), 1),
                y: Math.min(Math.max(r.top / window.innerHeight, 0), 1),
                w: Math.min(Math.max(r.width / window.innerWidth, 0.02), 1),
                h: Math.min(Math.max(r.height / window.innerHeight, 0.02), 1)
            });
        })();
        """
        guard let str = try? await view.evaluateJavaScript(js) as? String,
              let data = str.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Double],
              let x = dict["x"], let y = dict["y"], let w = dict["w"], let h = dict["h"] else {
            return nil
        }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    func dispatchDrag(from selector: String, dx: Double, dy: Double, progress: Double, phase: String) async {
        let view = ensureWebView()
        let js = """
        (function() {
            const el = document.querySelector(\(jsString(selector)));
            if (!el) return false;
            const r = el.getBoundingClientRect();
            const sx = r.left + r.width / 2;
            const sy = r.top + r.height / 2;
            const cx = sx + \(dx) * \(progress);
            const cy = sy + \(dy) * \(progress);
            const opts = { bubbles: true, cancelable: true, view: window, clientX: cx, clientY: cy };
            if (\(jsString(phase)) === 'start') {
                el.dispatchEvent(new MouseEvent('mousedown', { ...opts, clientX: sx, clientY: sy }));
            } else if (\(jsString(phase)) === 'move') {
                document.dispatchEvent(new MouseEvent('mousemove', opts));
            } else if (\(jsString(phase)) === 'end') {
                document.dispatchEvent(new MouseEvent('mouseup', opts));
            }
            if (window.__a123Clock) window.__a123Clock.markDirty();
            return true;
        })();
        """
        _ = try? await view.evaluateJavaScript(js)
    }

    func jsString(_ raw: String) -> String {
        let data = try? JSONEncoder().encode(raw)
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
    }

    func jsJSONArray(_ items: [String]) -> String {
        let data = try? JSONEncoder().encode(items)
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    private func elementScrollTarget(selector: String) async throws -> (needsScroll: Bool, targetScrollY: Double)? {
        let view = ensureWebView()
        let js = """
        (function() {
            const el = document.querySelector(\(jsString(selector)));
            if (!el) return null;
            let cur = el;
            let isFixedOrSticky = false;
            while (cur && cur.nodeType === 1) {
                const pos = window.getComputedStyle(cur).position;
                if (pos === 'fixed' || pos === 'sticky') {
                    isFixedOrSticky = true;
                    break;
                }
                cur = cur.parentElement;
            }
            if (isFixedOrSticky) {
                return JSON.stringify({ needsScroll: false, targetScrollY: window.scrollY });
            }
            const r = el.getBoundingClientRect();
            const vh = window.innerHeight;
            const centered = r.top >= vh * 0.15 && r.bottom <= vh * 0.85;
            if (centered) {
                return JSON.stringify({ needsScroll: false, targetScrollY: window.scrollY });
            }
            const targetY = Math.max(0, window.scrollY + r.top + r.height / 2 - vh * 0.5);
            return JSON.stringify({ needsScroll: true, targetScrollY: targetY });
        })();
        """
        guard let str = try await view.evaluateJavaScript(js) as? String,
              let data = str.data(using: .utf8),
              let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let needsScroll = dict["needsScroll"] as? Bool,
              let targetY = dict["targetScrollY"] as? Double else {
            return nil
        }
        return (needsScroll, targetY)
    }

    private func elementCenterNormalized(selector: String) async throws -> CGPoint? {
        let view = ensureWebView()
        let js = """
        (function() {
            const el = document.querySelector(\(jsString(selector)));
            if (!el) return null;
            const r = el.getBoundingClientRect();
            return JSON.stringify({
                x: Math.min(Math.max((r.left + r.width / 2) / window.innerWidth, 0.05), 0.95),
                y: Math.min(Math.max((r.top + r.height / 2) / window.innerHeight, 0.05), 0.95)
            });
        })();
        """
        guard let str = try await view.evaluateJavaScript(js) as? String,
              let data = str.data(using: .utf8),
              let dict = try JSONSerialization.jsonObject(with: data) as? [String: Double],
              let x = dict["x"], let y = dict["y"] else {
            return nil
        }
        return CGPoint(x: x, y: y)
    }

    private func makePixelBuffer(from cgImage: CGImage, pool: CVPixelBufferPool, width: Int, height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }
}
