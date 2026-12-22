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
    case writerSetupFailed

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw): return "Invalid URL: \(raw)"
        case .navigationFailed(let msg): return "Navigation failed: \(msg)"
        case .writerSetupFailed: return "Failed to initialize video writer for demo."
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

    public override init() {
        super.init()
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
    }

    private func ensureWebView() -> WKWebView {
        if let webView { return webView }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")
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

        // Place on main screen with tiny alpha so macOS assigns Retina backingScaleFactor
        // and WebKit runs its GPU compositor & animations normally without stealing focus.
        let screenOrigin = NSScreen.main?.frame.origin ?? .zero
        let hostWindow = NSWindow(
            contentRect: CGRect(origin: screenOrigin, size: viewportSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        hostWindow.isReleasedWhenClosed = false
        hostWindow.ignoresMouseEvents = true
        hostWindow.alphaValue = 0.01
        hostWindow.collectionBehavior = [.ignoresCycle, .stationary]
        hostWindow.contentView = view
        hostWindow.orderBack(nil)

        self.window = hostWindow
        self.webView = view
        return view
    }

    public func load(urlString: String) async throws {
        guard let url = URL(string: urlString) else {
            throw WebDemoError.invalidURL(urlString)
        }
        let view = ensureWebView()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.navContinuation = continuation
            view.load(URLRequest(url: url))
        }
        // Allow SPA frameworks (React/Next/Vue) and web fonts/images to settle
        try await Task.sleep(nanoseconds: 1_200_000_000)
    }

    nonisolated public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            self.navContinuation?.resume()
            self.navContinuation = nil
        }
    }

    nonisolated public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            self.navContinuation?.resume(throwing: WebDemoError.navigationFailed(error.localizedDescription))
            self.navContinuation = nil
        }
    }

    nonisolated public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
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
        _ = try? await view.evaluateJavaScript("document.querySelector(\(jsString(submitSel)))?.click()")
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

    public func inspect(urlString: String, login: LoginPlan? = nil) async throws -> WebInspectionReport {
        try await load(urlString: urlString)
        if let login {
            try await performLoginIfNeeded(login: login)
            if login.loginUrl != nil {
                try await load(urlString: urlString)
            }
        }

        let view = ensureWebView()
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
            function uniqueSelector(el) {
                if (el.id) {
                    const s = '#' + CSS.escape(el.id);
                    if (document.querySelector(s) === el) return s;
                }
                const testId = el.getAttribute('data-testid');
                if (testId) {
                    const s = '[data-testid="' + CSS.escape(testId) + '"]';
                    if (document.querySelector(s) === el) return s;
                }
                const parts = [];
                let cur = el;
                while (cur && cur.nodeType === 1 && cur !== document.body && parts.length < 5) {
                    let s = cur.tagName.toLowerCase();
                    if (cur.parentElement) {
                        const siblings = Array.from(cur.parentElement.children).filter(c => c.tagName === cur.tagName);
                        if (siblings.length > 1) {
                            s += ':nth-of-type(' + (siblings.indexOf(cur) + 1) + ')';
                        }
                    }
                    parts.unshift(s);
                    const candidate = parts.join(' > ');
                    try {
                        if (document.querySelector(candidate) === el) return candidate;
                    } catch (_) {}
                    cur = cur.parentElement;
                }
                return parts.join(' > ');
            }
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
            const headings = Array.from(document.querySelectorAll('h1, h2, h3'))
                .filter(isVisible)
                .map(h => (h.innerText || '').trim().replace(/\\s+/g, ' '))
                .filter(t => t.length >= 3)
                .slice(0, 12);
            const navItems = pick(document.querySelectorAll('nav a, aside a, [role="navigation"] a, [role="tab"]'), 'nav', 10, true);
            const actions = pick(document.querySelectorAll('main a[href], main button, section a[href], section button, a[href], button'), 'action', 14, true);
            const widgets = pick(document.querySelectorAll('canvas, table, [class*="chart"], [class*="card"], [class*="metric"], [class*="kpi"]'), 'widget', 10, false);
            const authDetected = Boolean(document.querySelector('input[type="password"]'));
            const hasSidebarOrCharts = navItems.length >= 3 && (widgets.length >= 2 || document.querySelectorAll('aside, table, canvas').length > 0);
            const pageType = authDetected ? 'auth_wall' : (hasSidebarOrCharts ? 'dashboard' : 'landing_page');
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
                dashboardWidgets: widgets
            });
        })();
        """

        guard let jsonStr = try await view.evaluateJavaScript(js) as? String,
              let data = jsonStr.data(using: .utf8) else {
            throw WebDemoError.navigationFailed("Failed to serialize DOM inspection.")
        }
        return try JSONDecoder().decode(WebInspectionReport.self, from: data)
    }

    // MARK: - Storyboard Generator

    public func generateStoryboard(
        from report: WebInspectionReport,
        productDescription: String? = nil,
        demoStyle: String = "auto",
        targetDuration: Double = 16.0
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
                        DemoStep(action: .hover, selector: firstWidget.selector, zoomScale: 1.65, duration: 2.2)
                    ]
                ))
            }

            for nav in report.navigationItems.prefix(2) {
                scenes.append(DemoScene(
                    title: "Explore \(nav.text)",
                    caption: "Navigate to \(nav.text)",
                    steps: [
                        DemoStep(action: .click, selector: nav.selector, zoomScale: 1.55, duration: 2.2),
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
                        DemoStep(action: .click, selector: cta.selector, zoomScale: 1.75, duration: 2.2)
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
        style: CanvasStyle = CanvasStyle()
    ) async throws -> (outputURL: URL, duration: Double, zoomCount: Int) {
        try await load(urlString: storyboard.url)
        if let login {
            try await performLoginIfNeeded(login: login)
            if login.loginUrl != nil {
                try await load(urlString: storyboard.url)
            }
        }

        let view = ensureWebView()
        let sessionID = UUID().uuidString
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("Action123MCP", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let rawVideoURL = tempDir.appendingPathComponent("raw-\(sessionID).mov")
        let eventsURL = tempDir.appendingPathComponent("events-\(sessionID).json")
        defer {
            try? FileManager.default.removeItem(at: rawVideoURL)
            try? FileManager.default.removeItem(at: eventsURL)
        }

        let captureWidth = Int(viewportSize.width * 2)
        let captureHeight = Int(viewportSize.height * 2)

        let writer = try AVAssetWriter(outputURL: rawVideoURL, fileType: .mov)
        let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: captureWidth,
            AVVideoHeightKey: captureHeight,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 32_000_000,
                AVVideoExpectedSourceFrameRateKey: 60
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
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        var cursorEvents: [CursorEvent] = []
        var zoomSegments: [ZoomSegment] = []
        var currentCursor = CGPoint(x: 0.5, y: 0.5)
        var currentScrollY: Double = 0
        var elapsed: TimeInterval = 0
        var frameIndex: Int64 = 0

        let snapConfig = WKSnapshotConfiguration()
        snapConfig.snapshotWidth = NSNumber(value: Int(viewportSize.width))

        var lastBuffer: CVPixelBuffer?

        for scene in storyboard.scenes {
            for step in scene.steps {
                let stepStart = elapsed
                let stepDuration = max(step.duration, 0.3)
                let framesInStep = max(1, Int((stepDuration * 60).rounded()))

                var targetPoint = currentCursor
                if let selector = step.selector, let pt = try await elementCenterNormalized(selector: selector) {
                    targetPoint = pt
                }

                let startScrollY = currentScrollY
                let targetScrollY = step.scrollY ?? currentScrollY
                var didTriggerAction = false

                if let zoom = step.zoomScale, zoom > 1.05 {
                    zoomSegments.append(ZoomSegment(
                        startTime: stepStart,
                        endTime: stepStart + stepDuration,
                        focusX: Double(targetPoint.x),
                        focusY: Double(targetPoint.y),
                        zoomScale: zoom
                    ))
                }

                for f in 0..<framesInStep {
                    let progress = Double(f) / Double(max(framesInStep - 1, 1))
                    let eased = MotionEngine.easeInOut(progress)
                    let t = stepStart + Double(f) / 60.0

                    let cx = currentCursor.x + (targetPoint.x - currentCursor.x) * eased
                    let cy = currentCursor.y + (targetPoint.y - currentCursor.y) * eased
                    cursorEvents.append(CursorEvent(timestamp: t, normalizedX: cx, normalizedY: cy, kind: .move))

                    var domMutated = false

                    if step.action == .scrollTo && abs(targetScrollY - startScrollY) > 1 {
                        let sy = startScrollY + (targetScrollY - startScrollY) * eased
                        _ = try? await view.evaluateJavaScript("window.scrollTo(0, \(sy))")
                        currentScrollY = sy
                        domMutated = true
                    }

                    if !didTriggerAction && progress >= 0.45 {
                        didTriggerAction = true
                        if step.action == .hover, let sel = step.selector {
                            _ = try? await dispatchMouseEvents(selector: sel, isClick: false)
                            domMutated = true
                        } else if step.action == .click, let sel = step.selector {
                            _ = try? await dispatchMouseEvents(selector: sel, isClick: true)
                            cursorEvents.append(CursorEvent(timestamp: t, normalizedX: cx, normalizedY: cy, kind: .leftClick))
                            try await Task.sleep(nanoseconds: 120_000_000)
                            domMutated = true
                        } else if step.action == .typeText, let sel = step.selector, let text = step.text {
                            try await fillInput(selector: sel, value: text)
                            domMutated = true
                        } else if step.action == .typeSecret, let sel = step.selector, let key = step.secretKey {
                            let val = try SecretsStore.resolve(key: key)
                            try await fillInput(selector: sel, value: val)
                            domMutated = true
                        }
                    }

                    // Capture fresh snapshot on first frame, DOM mutations, or every 6th frame (10Hz) for CSS animations
                    let shouldSnapshot = (lastBuffer == nil) || domMutated || (f % 6 == 0)
                    if shouldSnapshot {
                        if domMutated {
                            try await Task.sleep(nanoseconds: 16_000_000)
                        }
                        let image = try await view.takeSnapshot(configuration: snapConfig)
                        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                           let pool = adaptor.pixelBufferPool,
                           let freshBuffer = makePixelBuffer(from: cgImage, pool: pool, width: captureWidth, height: captureHeight) {
                            lastBuffer = freshBuffer
                        }
                    }

                    if let bufferToAppend = lastBuffer {
                        while !writerInput.isReadyForMoreMediaData {
                            try await Task.sleep(nanoseconds: 1_000_000)
                        }
                        adaptor.append(bufferToAppend, withPresentationTime: CMTime(value: frameIndex, timescale: 60))
                    }
                    frameIndex += 1
                }

                currentCursor = targetPoint
                elapsed += stepDuration
            }
        }

        writerInput.markAsFinished()
        await writer.finishWriting()

        let eventData = try JSONEncoder().encode(cursorEvents)
        try eventData.write(to: eventsURL)

        let session = RecordingSession(
            rawVideoURL: rawVideoURL,
            eventsURL: eventsURL,
            duration: elapsed,
            captureSize: CGSize(width: captureWidth, height: captureHeight),
            zoomSegments: zoomSegments,
            style: style
        )

        let exporter = VideoExporter()
        try await exporter.export(
            session: session,
            events: cursorEvents,
            destinationURL: destinationURL,
            outputSize: style.outputSize,
            format: .h264
        ) { _ in }

        return (destinationURL, elapsed, zoomSegments.count)
    }

    // MARK: - 4K Video Cover / Thumbnail Generator

    public func captureCoverImage(
        urlString: String,
        login: LoginPlan? = nil,
        scrollY: Double = 0,
        destinationURL: URL,
        style: CanvasStyle = CanvasStyle()
    ) async throws -> (outputURL: URL, size: CGSize) {
        try await load(urlString: urlString)
        if let login {
            try await performLoginIfNeeded(login: login)
            if login.loginUrl != nil {
                try await load(urlString: urlString)
            }
        }

        let view = ensureWebView()
        _ = try? await view.evaluateJavaScript("window.scrollTo(0, \(scrollY))")
        try await Task.sleep(nanoseconds: 350_000_000)

        let snapConfig = WKSnapshotConfiguration()
        snapConfig.snapshotWidth = NSNumber(value: Int(viewportSize.width))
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

    private func dispatchMouseEvents(selector: String, isClick: Bool) async throws {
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
            return true;
        })();
        """
        _ = try await view.evaluateJavaScript(js)
    }

    private func elementCenterNormalized(selector: String) async throws -> CGPoint? {
        let view = ensureWebView()
        let js = """
        (function() {
            const el = document.querySelector(\(jsString(selector)));
            if (!el) return null;
            el.scrollIntoView({ behavior: 'instant', block: 'center' });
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

    private func jsString(_ raw: String) -> String {
        let data = try? JSONEncoder().encode(raw)
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
    }
}
