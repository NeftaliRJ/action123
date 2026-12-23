import Foundation
import CoreGraphics

/// JavaScript bridges injected at documentStart for deterministic 60fps virtual clock,
/// real CSS :hover activation, DOM mutation tracking, and safety guardrails.
public enum VirtualClockScript {
    /// Runs at `.atDocumentStart`: preserves native timing APIs in `window.__a123Native`,
    /// installs controllable `window.__a123Clock`, and sets up `window.__a123Hover`.
    public static let documentStartJS: String = """
    (function() {
        if (window.__a123Native) return;

        const nativeRAF = window.requestAnimationFrame.bind(window);
        const nativeCancelRAF = window.cancelAnimationFrame.bind(window);
        const nativeSetTimeout = window.setTimeout.bind(window);
        const nativeClearTimeout = window.clearTimeout.bind(window);
        const nativeSetInterval = window.setInterval.bind(window);
        const nativeClearInterval = window.clearInterval.bind(window);
        const nativePerfNow = performance.now.bind(performance);
        const NativeDate = window.Date;

        window.__a123AllowSubmit = false;
        window.__a123BlockedSubmits = 0;

        // Global safety guardrail: cancel form submit events & programmatic submits unless allow_submit=true
        document.addEventListener('submit', function(e) {
            if (!window.__a123AllowSubmit) {
                e.preventDefault();
                e.stopImmediatePropagation();
                window.__a123BlockedSubmits = (window.__a123BlockedSubmits || 0) + 1;
            }
        }, true);

        try {
            const nativeFormSubmit = HTMLFormElement.prototype.submit;
            HTMLFormElement.prototype.submit = function() {
                if (!window.__a123AllowSubmit) {
                    window.__a123BlockedSubmits = (window.__a123BlockedSubmits || 0) + 1;
                    return;
                }
                return nativeFormSubmit.apply(this, arguments);
            };
            if (typeof HTMLFormElement.prototype.requestSubmit === 'function') {
                const nativeRequestSubmit = HTMLFormElement.prototype.requestSubmit;
                HTMLFormElement.prototype.requestSubmit = function() {
                    if (!window.__a123AllowSubmit) {
                        window.__a123BlockedSubmits = (window.__a123BlockedSubmits || 0) + 1;
                        return;
                    }
                    return nativeRequestSubmit.apply(this, arguments);
                };
            }
        } catch (_) {}

        window.__a123Native = {
            rAF: nativeRAF,
            cancelRAF: nativeCancelRAF,
            setTimeout: nativeSetTimeout,
            clearTimeout: nativeClearTimeout,
            setInterval: nativeSetInterval,
            clearInterval: nativeClearInterval,
            perfNow: nativePerfNow,
            Date: NativeDate
        };

        let active = false;
        let virtualPerfNow = 0;
        let virtualEpochNow = 0;
        let nextTimerId = 100000;
        let nextRafId = 100000;
        let rafQueue = [];
        let timers = new Map();
        let domDirty = true;
        let observer = null;

        function captureNewAnimations() {
            if (!active) return;
            try {
                if (document.documentElement) {
                    void document.documentElement.offsetHeight;
                }
                for (const anim of document.getAnimations({ subtree: true })) {
                    if (anim.playState === 'idle' || anim.playState === 'finished') continue;
                    if (!anim.__a123Controlled) {
                        anim.pause();
                        anim.__a123Controlled = true;
                        anim.__a123Time = 0;
                        try { anim.currentTime = 0; } catch (_) {}
                        domDirty = true;
                    }
                }
            } catch (_) {}
        }

        function ensureObserver() {
            if (observer || !document.documentElement) return;
            observer = new MutationObserver(() => {
                domDirty = true;
                if (active) captureNewAnimations();
            });
            observer.observe(document.documentElement, {
                subtree: true,
                childList: true,
                attributes: true,
                characterData: true
            });
            document.addEventListener('transitionrun', () => {
                if (active) captureNewAnimations();
            }, true);
            document.addEventListener('animationstart', () => {
                if (active) captureNewAnimations();
            }, true);
        }

        function VirtualDate(...args) {
            if (!(this instanceof VirtualDate)) {
                return new NativeDate(active ? virtualEpochNow : NativeDate.now()).toString();
            }
            if (args.length === 0) {
                return new NativeDate(active ? virtualEpochNow : NativeDate.now());
            }
            return new NativeDate(...args);
        }
        VirtualDate.prototype = NativeDate.prototype;
        VirtualDate.now = () => active ? Math.floor(virtualEpochNow) : NativeDate.now();
        VirtualDate.parse = NativeDate.parse.bind(NativeDate);
        VirtualDate.UTC = NativeDate.UTC.bind(NativeDate);

        window.__a123Clock = {
            isActive: () => active,
            markDirty: () => { domDirty = true; },
            captureNewAnimations: () => { captureNewAnimations(); },
            enable: () => {
                if (active) return;
                active = true;
                virtualPerfNow = nativePerfNow();
                virtualEpochNow = NativeDate.now();
                rafQueue = [];
                timers.clear();
                domDirty = true;
                ensureObserver();

                performance.now = () => virtualPerfNow;
                window.Date = VirtualDate;

                window.requestAnimationFrame = (cb) => {
                    const id = ++nextRafId;
                    rafQueue.push({ id, cb });
                    return id;
                };
                window.cancelAnimationFrame = (id) => {
                    rafQueue = rafQueue.filter(item => item.id !== id);
                };
                window.setTimeout = (fn, delay = 0, ...args) => {
                    const id = ++nextTimerId;
                    const ms = Math.max(0, Number(delay) || 0);
                    timers.set(id, { id, fn, args, due: virtualPerfNow + ms, interval: null });
                    return id;
                };
                window.clearTimeout = (id) => {
                    timers.delete(id);
                    nativeClearTimeout(id);
                };
                window.setInterval = (fn, delay = 0, ...args) => {
                    const id = ++nextTimerId;
                    const ms = Math.max(16, Number(delay) || 16);
                    timers.set(id, { id, fn, args, due: virtualPerfNow + ms, interval: ms });
                    return id;
                };
                window.clearInterval = (id) => {
                    timers.delete(id);
                    nativeClearInterval(id);
                };

                try {
                    if (document.documentElement) {
                        void document.documentElement.offsetHeight;
                    }
                    for (const anim of document.getAnimations({ subtree: true })) {
                        if (anim.playState === 'running') {
                            anim.pause();
                            if (!anim.__a123Controlled) {
                                anim.__a123Controlled = true;
                                anim.__a123Time = typeof anim.currentTime === 'number' ? anim.currentTime : 0;
                            }
                        }
                    }
                } catch (_) {}
            },
            disable: () => {
                if (!active) return;
                active = false;
                performance.now = nativePerfNow;
                window.Date = NativeDate;
                window.requestAnimationFrame = nativeRAF;
                window.cancelAnimationFrame = nativeCancelRAF;
                window.setTimeout = nativeSetTimeout;
                window.clearTimeout = nativeClearTimeout;
                window.setInterval = nativeSetInterval;
                window.clearInterval = nativeClearInterval;
                rafQueue = [];
                timers.clear();
                try {
                    for (const anim of document.getAnimations({ subtree: true })) {
                        anim.__a123Controlled = false;
                        if (anim.playState === 'paused') {
                            anim.play();
                        }
                    }
                } catch (_) {}
            },
            step: (ms = 16.6667) => {
                ensureObserver();
                if (active) {
                    virtualPerfNow += ms;
                    virtualEpochNow += ms;

                    // Run due virtual timers
                    const dueTimers = Array.from(timers.values())
                        .filter(t => t.due <= virtualPerfNow)
                        .sort((a, b) => a.due - b.due);
                    for (const t of dueTimers) {
                        if (!timers.has(t.id)) continue;
                        if (t.interval !== null) {
                            t.due = virtualPerfNow + t.interval;
                        } else {
                            timers.delete(t.id);
                        }
                        try {
                            if (typeof t.fn === 'function') t.fn(...t.args);
                        } catch (_) {}
                    }

                    // Run one frame of queued rAF callbacks
                    const currentRafs = rafQueue.slice();
                    rafQueue = [];
                    for (const item of currentRafs) {
                        try { item.cb(virtualPerfNow); } catch (_) {}
                    }
                }

                // Flush styles so transitions triggered by clicks/timers/rAF exist right now
                try {
                    if (document.documentElement) {
                        void document.documentElement.offsetHeight;
                    }
                } catch (_) {}

                let activeAnimations = 0;
                const finishedNow = [];
                try {
                    const anims = document.getAnimations({ subtree: true });
                    for (const anim of anims) {
                        if (anim.playState === 'idle' || anim.playState === 'finished') continue;
                        if (!anim.__a123Controlled) {
                            // Brand-new animation discovered in this frame: start deterministically from 0
                            // instead of inheriting wall-clock latency from takeSnapshot().
                            anim.pause();
                            anim.__a123Controlled = true;
                            anim.__a123Time = 0;
                        } else if (anim.playState === 'running') {
                            anim.pause();
                        }
                        const timing = anim.effect && anim.effect.getComputedTiming ? anim.effect.getComputedTiming() : null;
                        const cur = typeof anim.__a123Time === 'number' ? anim.__a123Time : 0;
                        const next = cur + ms;
                        const endTime = timing && typeof timing.endTime === 'number' && Number.isFinite(timing.endTime) ? timing.endTime : null;
                        if (endTime !== null && next >= endTime) {
                            anim.__a123Time = endTime;
                            anim.currentTime = endTime;
                            finishedNow.push(anim);
                            domDirty = true;
                        } else {
                            anim.__a123Time = next;
                            anim.currentTime = next;
                            activeAnimations++;
                            domDirty = true;
                        }
                    }

                    // Finish completed transitions and immediately capture/freeze any chained transitions
                    // (e.g. Bootstrap modal opening after backdrop fade, or backdrop fading out after modal close)
                    // at currentTime = 0 BEFORE returning to takeSnapshot().
                    if (finishedNow.length > 0) {
                        for (const anim of finishedNow) {
                            try { anim.finish(); } catch (_) {}
                        }
                        if (active) captureNewAnimations();
                        const afterAnims = document.getAnimations({ subtree: true });
                        for (const anim of afterAnims) {
                            if (anim.playState === 'paused' && anim.__a123Controlled && anim.__a123Time === 0) {
                                activeAnimations++;
                            }
                        }
                    }
                } catch (_) {}

                const wasDirty = domDirty;
                domDirty = false;
                return JSON.stringify({
                    dirty: wasDirty || activeAnimations > 0 || rafQueue.length > 0,
                    activeAnimations: activeAnimations,
                    pendingRAF: rafQueue.length
                });
            }
        };

        // Real CSS :hover cloner into .a123-hover
        let hoveredEl = null;
        let lastClonedSheetCount = -1;

        function cloneHoverRules() {
            const sheets = Array.from(document.styleSheets || []);
            if (lastClonedSheetCount === sheets.length && document.getElementById('action123-hover-clone')) return;
            lastClonedSheetCount = sheets.length;
            const cloned = [];
            function processRules(rules) {
                for (const rule of rules) {
                    if (rule.type === CSSRule.STYLE_RULE && rule.selectorText && rule.selectorText.includes(':hover')) {
                        const selectors = rule.selectorText.split(',')
                            .filter(s => s.includes(':hover'))
                            .map(s => s.replace(/:hover/g, '.a123-hover'));
                        if (selectors.length > 0 && rule.style && rule.style.cssText) {
                            cloned.push(selectors.join(', ') + ' { ' + rule.style.cssText + ' }');
                        }
                    } else if (rule.cssRules) {
                        processRules(rule.cssRules);
                    }
                }
            }
            for (const sheet of sheets) {
                try {
                    if (sheet.cssRules) processRules(sheet.cssRules);
                } catch (_) {}
            }
            if (cloned.length > 0) {
                let st = document.getElementById('action123-hover-clone');
                if (!st) {
                    st = document.createElement('style');
                    st.id = 'action123-hover-clone';
                    (document.head || document.documentElement).appendChild(st);
                }
                st.textContent = cloned.join('\\n');
            }
        }

        window.__a123Hover = {
            leave: () => {
                if (hoveredEl) {
                    const r = hoveredEl.getBoundingClientRect();
                    const opts = { bubbles: true, cancelable: true, view: window, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 };
                    hoveredEl.dispatchEvent(new MouseEvent('mouseout', opts));
                    hoveredEl.dispatchEvent(new MouseEvent('mouseleave', { ...opts, bubbles: false }));
                    hoveredEl = null;
                }
                for (const el of document.querySelectorAll('.a123-hover')) {
                    el.classList.remove('a123-hover');
                }
                if (window.__a123Clock) window.__a123Clock.markDirty();
            },
            enter: (selector) => {
                cloneHoverRules();
                window.__a123Hover.leave();
                const el = document.querySelector(selector);
                if (!el) return false;
                let cur = el;
                while (cur && cur.nodeType === 1 && cur !== document.documentElement) {
                    cur.classList.add('a123-hover');
                    cur = cur.parentElement;
                }
                hoveredEl = el;
                const r = el.getBoundingClientRect();
                const opts = { bubbles: true, cancelable: true, view: window, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 };
                try {
                    el.dispatchEvent(new PointerEvent('pointerover', opts));
                    el.dispatchEvent(new PointerEvent('pointerenter', { ...opts, bubbles: false }));
                    el.dispatchEvent(new PointerEvent('pointermove', opts));
                } catch (_) {}
                el.dispatchEvent(new MouseEvent('mouseover', opts));
                el.dispatchEvent(new MouseEvent('mouseenter', { ...opts, bubbles: false }));
                el.dispatchEvent(new MouseEvent('mousemove', opts));
                if (window.__a123Clock) {
                    window.__a123Clock.markDirty();
                    window.__a123Clock.captureNewAnimations();
                }
                return true;
            }
        };
    })();
    """

    /// Deterministic human-like typing delay per character in [45, 90] ms.
    public static func typingDelayMs(character: Character, index: Int) -> Int {
        let scalar = Int(character.unicodeScalars.first?.value ?? 65)
        return 45 + ((scalar * 31 + index * 17) % 46)
    }

    /// Calculates an optimal zoom scale in [1.2, 2.0] to cleanly frame a result element.
    public static func focusZoomScale(normalizedWidth: Double, normalizedHeight: Double) -> Double {
        let w = max(normalizedWidth, 0.05)
        let h = max(normalizedHeight, 0.05)
        let fit = min(0.72 / w, 0.72 / h)
        return min(2.0, max(1.2, (fit * 20).rounded() / 20))
    }

    /// Computes camera framing `(focusX, focusY, zoomScale)` that fully contains `elementRect` AND
    /// any visible `tooltipRect` (in normalized [0, 1] viewport coordinates) without clipping.
    /// If the union doesn't fit at `preferredScale`, reduces `zoomScale` and shifts focus accordingly.
    public static func frameContainingElementAndTooltip(
        elementRect: CGRect,
        tooltipRect: CGRect?,
        preferredScale: Double,
        minScale: Double = 1.0,
        maxScale: Double = 2.0,
        margin: Double = 0.05
    ) -> (focusX: Double, focusY: Double, zoomScale: Double) {
        let rawUnion = tooltipRect.map { elementRect.union($0) } ?? elementRect
        let minX = max(0.0, Double(rawUnion.minX) - margin)
        let minY = max(0.0, Double(rawUnion.minY) - margin)
        let maxX = min(1.0, Double(rawUnion.maxX) + margin)
        let maxY = min(1.0, Double(rawUnion.maxY) + margin)
        let spanW = max(maxX - minX, 0.04)
        let spanH = max(maxY - minY, 0.04)

        let maxFitScale = min(1.0 / spanW, 1.0 / spanH)
        var scale = min(max(preferredScale, minScale), maxScale, maxFitScale)
        if scale < 1.05 {
            scale = 1.0
        } else {
            scale = (scale * 20.0).rounded() / 20.0
            // Re-verify after rounding so we never clip due to rounding up
            if 1.0 / scale < spanW || 1.0 / scale < spanH {
                scale = max(1.0, floor(maxFitScale * 20.0) / 20.0)
            }
        }

        let halfSpan = 0.5 / scale
        let desiredX = (minX + maxX) * 0.5
        let desiredY = (minY + maxY) * 0.5
        let clampedX = min(max(desiredX, halfSpan), 1.0 - halfSpan)
        let clampedY = min(max(desiredY, halfSpan), 1.0 - halfSpan)
        return (clampedX, clampedY, scale)
    }

    /// Formats a chart tooltip string into a concise, data-rich caption (max 6 words) preserving the key value
    /// (e.g. "2014 contratos: 884" -> "2014: 884 contratos", "ADJUDICACIÓN DIRECTA 421" -> "Adjudicación directa: 421").
    public static func formatChartTooltipCaption(
        tooltipText: String?,
        fallbackLabel: String,
        isSpanish: Bool = true
    ) -> String {
        guard let raw = tooltipText?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return fallbackLabel
        }
        let cleaned = raw
            .replacingOccurrences(of: "[•▪■●◆▶]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return fallbackLabel }

        // Pattern 1: Year + metric label + value (e.g. "2014 Contratos: 884" or "2014 contratos 884")
        if let m = cleaned.range(of: #"^(19|20)\d{2}\b"#, options: .regularExpression) {
            let year = String(cleaned[m])
            let rest = String(cleaned[m.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " :-—·"))
            let tokens = rest.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if let numIdx = tokens.lastIndex(where: { $0.range(of: #"^[$€]?[\d,.]+%?$"#, options: .regularExpression) != nil }) {
                let valueToken = tokens[numIdx]
                var labelTokens = tokens
                labelTokens.remove(at: numIdx)
                let metricWord = labelTokens
                    .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ":-")) }
                    .filter { !$0.isEmpty }
                    .prefix(3)
                    .joined(separator: " ")
                    .lowercased()
                if !metricWord.isEmpty {
                    return "\(year): \(valueToken) \(metricWord)"
                }
                return "\(year): \(valueToken)"
            }
            if !rest.isEmpty {
                let formattedRest = sentenceCasePreservingAcronyms(rest)
                return "\(year): \(formattedRest)"
            }
        }

        // Pattern 2: Label + trailing numeric value (e.g. "ADJUDICACIÓN DIRECTA 421" or "INVITACIÓN A CUANDO MENOS 3 PERSONAS 975")
        let tokens = cleaned.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if tokens.count >= 2,
           let last = tokens.last,
           last.range(of: #"^[$€]?[\d,.]+%?$"#, options: .regularExpression) != nil {
            let labelPart = tokens.dropLast().joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ":-—"))
            let formattedLabel = sentenceCasePreservingAcronyms(labelPart)
            // Keep label concise (<= 4 words) so the numeric value at the end is NEVER truncated by the 6-word cap
            let labelWords = formattedLabel.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let shortLabel: String
            if labelWords.count > 4 {
                shortLabel = labelWords.prefix(4).joined(separator: " ")
            } else {
                shortLabel = formattedLabel
            }
            if !shortLabel.isEmpty {
                return "\(shortLabel): \(last)"
            }
        }

        let formatted = sentenceCasePreservingAcronyms(cleaned)
        let words = formatted.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return words.prefix(6).joined(separator: " ")
    }

    /// Safety filter preventing accidental form submits, purchases, deletions, logouts, or downloads.
    /// Any `<button>` without an explicit `type` inside a `<form>` submits by default in HTML and is
    /// blocked regardless of its label unless `allowSubmit == true`.
    public static func isBlockedInteractiveAction(
        text: String,
        href: String?,
        inputType: String?,
        tagName: String,
        isInsideForm: Bool = false,
        allowSubmit: Bool
    ) -> Bool {
        let lowText = text.lowercased()
        let lowHref = (href ?? "").lowercased()
        let lowType = (inputType ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowTag = tagName.lowercased()

        if !allowSubmit {
            if lowType == "submit" { return true }
            if lowTag == "button" && isInsideForm && (lowType.isEmpty || lowType == "submit") {
                return true
            }
            if lowTag == "button" && lowType.isEmpty {
                let submitWords = ["submit", "enviar", "send", "guardar", "save", "confirmar", "confirm", "pagar", "pay", "comprar", "buy", "checkout", "ordenar", "order"]
                if submitWords.contains(where: { lowText.contains($0) }) { return true }
            }
        }

        let dangerousWords = [
            "delete", "eliminar", "borrar", "remove", "destroy",
            "logout", "log out", "sign out", "cerrar sesión", "cerrar sesion", "salir",
            "buy now", "comprar", "checkout", "pagar", "purchase", "subscribe", "upgrade plan",
            "download", "descargar", "export pdf", "export csv"
        ]
        if dangerousWords.contains(where: { lowText.contains($0) }) {
            return true
        }

        let dangerousHrefTokens = ["logout", "signout", "sign-out", "delete", "checkout", "download", ".pdf", ".zip", ".dmg", ".exe", ".csv", "mailto:", "tel:"]
        if dangerousHrefTokens.contains(where: { lowHref.contains($0) }) {
            return true
        }

        return false
    }

    /// Strict unique selector generator JS helper shared by WebDemoEngine and WebDemoExplorer.
    /// Guarantees `document.querySelectorAll(sel).length === 1` across the ENTIRE DOM (including hidden elements).
    /// Anchors to the nearest ancestor with a unique `#id` (e.g. `#Modal27001 .modal-footer button`)
    /// or unique `data-bs-target`, `href`, `aria-label`, `data-bs-dismiss`.
    public static let uniqueSelectorHelperJS: String = """
    function isUniqueSel(sel, el) {
        if (!sel) return false;
        try {
            const list = document.querySelectorAll(sel);
            return list.length === 1 && list[0] === el;
        } catch (_) {
            return false;
        }
    }
    function uniqueSel(el) {
        if (!el || el.nodeType !== 1) return '';
        const tag = el.tagName.toLowerCase();

        if (el.id) {
            const s = '#' + CSS.escape(el.id);
            if (isUniqueSel(s, el)) return s;
        }

        const attrNames = ['data-testid', 'data-bs-target', 'data-target', 'href', 'aria-label', 'name'];
        for (const attr of attrNames) {
            const val = el.getAttribute(attr);
            if (!val || val.length > 160) continue;
            const s = tag + '[' + attr + '="' + CSS.escape(val) + '"]';
            if (isUniqueSel(s, el)) return s;
        }

        // Anchor to nearest ancestor with a unique id (e.g. "#Modal27001 .modal-footer button")
        let anchor = el.parentElement;
        let anchorSel = '';
        while (anchor && anchor.nodeType === 1 && anchor !== document.documentElement) {
            if (anchor.id) {
                const candidateAnchor = '#' + CSS.escape(anchor.id);
                try {
                    if (document.querySelectorAll(candidateAnchor).length === 1) {
                        anchorSel = candidateAnchor;
                        break;
                    }
                } catch (_) {}
            }
            anchor = anchor.parentElement;
        }

        if (anchorSel) {
            for (const attr of ['data-bs-dismiss', 'data-dismiss', 'data-bs-target', 'data-target', 'href', 'aria-label', 'name']) {
                const val = el.getAttribute(attr);
                if (!val || val.length > 160) continue;
                const s = anchorSel + ' ' + tag + '[' + attr + '="' + CSS.escape(val) + '"]';
                if (isUniqueSel(s, el)) return s;
            }
            const chain = [];
            let cur = el;
            while (cur && cur !== anchor) {
                let part = cur.tagName.toLowerCase();
                if (cur !== el && cur.classList) {
                    const cls = Array.from(cur.classList).find(c => c && !c.startsWith('a123-') && c !== 'show' && c !== 'active' && c !== 'fade' && c !== 'open' && c !== 'in');
                    if (cls) part = '.' + CSS.escape(cls);
                }
                chain.unshift(part);
                const s = anchorSel + ' ' + chain.join(' ');
                if (isUniqueSel(s, el)) return s;
                cur = cur.parentElement;
            }
            const exactParts = [];
            cur = el;
            while (cur && cur !== anchor) {
                let s = cur.tagName.toLowerCase();
                if (cur.parentElement) {
                    const sibs = Array.from(cur.parentElement.children).filter(c => c.tagName === cur.tagName);
                    if (sibs.length > 1) s += ':nth-of-type(' + (sibs.indexOf(cur) + 1) + ')';
                }
                exactParts.unshift(s);
                const cand = anchorSel + ' > ' + exactParts.join(' > ');
                if (isUniqueSel(cand, el)) return cand;
                const descCand = anchorSel + ' ' + exactParts.join(' > ');
                if (isUniqueSel(descCand, el)) return descCand;
                cur = cur.parentElement;
            }
        }

        // Full body-anchored :nth-of-type path guaranteed unique across entire DOM (including hidden elements)
        const parts = [];
        let cur = el;
        while (cur && cur.nodeType === 1 && cur !== document.documentElement) {
            let s = cur.tagName.toLowerCase();
            if (cur.id) {
                const idSel = '#' + CSS.escape(cur.id);
                try {
                    if (document.querySelectorAll(idSel).length === 1) {
                        parts.unshift(idSel);
                        const cand = parts.join(' > ');
                        if (isUniqueSel(cand, el)) return cand;
                        break;
                    }
                } catch (_) {}
            }
            if (cur.parentElement) {
                const sibs = Array.from(cur.parentElement.children).filter(c => c.tagName === cur.tagName);
                if (sibs.length > 1) s += ':nth-of-type(' + (sibs.indexOf(cur) + 1) + ')';
            }
            parts.unshift(s);
            const cand = parts.join(' > ');
            if (isUniqueSel(cand, el)) return cand;
            cur = cur.parentElement;
        }
        const finalCand = parts.join(' > ');
        return isUniqueSel(finalCand, el) ? finalCand : '';
    }
    """

    /// Classifies a form input into a semantic field kind based on `label`, `name`, `id`, `placeholder`,
    /// `inputType`, and `tagName`. Returns `nil` if the field cannot be recognized (do NOT use unrecognized fields).
    public static func inferFieldKind(
        fieldName: String = "",
        fieldId: String = "",
        placeholder: String = "",
        label: String = "",
        inputType: String = "",
        tagName: String = ""
    ) -> String? {
        let lowType = inputType.lowercased()
        let lowTag = tagName.lowercased()
        let haystack = "\(label) \(fieldName) \(fieldId) \(placeholder)".lowercased()

        if lowType == "email" || haystack.contains("email") || haystack.contains("e-mail") || haystack.contains("correo") || haystack.contains("mail") {
            return "email"
        }
        // Bank (before name, e.g. "Nombre del banco")
        if haystack.contains("banco") || haystack.contains("bank") || haystack.contains("institución financiera") || haystack.contains("institucion financiera") || haystack.contains("entidad financiera") || haystack.contains("acreedor") {
            return "bank"
        }
        // Credit / account / folio number (before generic number)
        if haystack.contains("crédito") || haystack.contains("credito") || haystack.contains("cuenta") || haystack.contains("folio") || haystack.contains("contrato") || haystack.contains("póliza") || haystack.contains("poliza") || haystack.contains("referencia") || haystack.contains("expediente") || haystack.contains("account") || haystack.contains("credit") || haystack.contains("loan") {
            return "account_number"
        }
        // State / province (before city)
        if haystack.contains("estado") || haystack.contains("entidad federativa") || haystack.contains("provincia") || haystack.contains("province") || haystack.range(of: #"\bstate\b"#, options: .regularExpression) != nil {
            return "state"
        }
        if lowType == "tel" || haystack.contains("phone") || haystack.contains("teléfono") || haystack.contains("telefono") || haystack.contains("celular") || haystack.contains("móvil") || haystack.contains("movil") || haystack.contains("whatsapp") || haystack.range(of: #"\btel\b"#, options: .regularExpression) != nil {
            return "phone"
        }
        if haystack.contains("ciudad") || haystack.contains("city") || haystack.contains("municipio") || haystack.contains("localidad") || haystack.contains("ubicación") || haystack.contains("ubicacion") || haystack.contains("location") {
            return "city"
        }
        if lowTag == "textarea" || haystack.contains("mensaje") || haystack.contains("message") || haystack.contains("comentario") || haystack.contains("comment") || haystack.contains("consulta") || haystack.contains("descripción") || haystack.contains("descripcion") || haystack.contains("notas") || haystack.contains("notes") || haystack.contains("asunto") || haystack.contains("subject") || haystack.contains("duda") {
            return "message"
        }
        if lowType == "number" || haystack.contains("cantidad") || haystack.contains("qty") || haystack.contains("amount") || haystack.contains("monto") || haystack.contains("edad") || haystack.contains("empleados") || haystack.contains("employees") || haystack.contains("código postal") || haystack.contains("codigo postal") || haystack.contains("zip") {
            return "number"
        }
        if lowType == "search" || haystack.contains("buscar") || haystack.contains("search") {
            return "search"
        }
        // Person name ONLY for explicit name fields
        if haystack.contains("nombre") || haystack.contains("apellido") || haystack.contains("titular") || haystack.contains("solicitante") || haystack.range(of: #"\b(first|last|full)?\s*name\b"#, options: .regularExpression) != nil || haystack.contains("contacto") || haystack.contains("empresa") || haystack.contains("company") {
            return "name"
        }
        return nil
    }

    /// Returns realistic, localized dummy input matching the recognized field kind, or `nil` if unrecognized.
    public static func dummyFormValue(
        fieldKind: String? = nil,
        fieldName: String = "",
        fieldId: String = "",
        placeholder: String = "",
        label: String = "",
        inputType: String = "",
        tagName: String = "",
        language: String = "en"
    ) -> String? {
        let resolvedKind: String?
        if let fk = fieldKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !fk.isEmpty, fk != "text" {
            resolvedKind = fk
        } else {
            resolvedKind = inferFieldKind(
                fieldName: fieldName,
                fieldId: fieldId,
                placeholder: placeholder,
                label: label,
                inputType: inputType,
                tagName: tagName
            )
        }
        guard let kind = resolvedKind else { return nil }
        let isSpanish = language.lowercased().hasPrefix("es")

        switch kind {
        case "bank":
            return "BBVA"
        case "account_number":
            return "4815 2034 7721"
        case "state":
            return "Coahuila"
        case "email":
            return isSpanish ? "ana.martinez@ejemplo.com" : "alex.rivera@example.com"
        case "phone":
            return isSpanish ? "+52 55 1234 5678" : "+1 415 555 0148"
        case "number":
            return "25"
        case "city":
            return isSpanish ? "Ciudad de México" : "San Francisco"
        case "message":
            return isSpanish ? "Me interesa conocer más sobre sus servicios." : "Looking forward to learning more about this product."
        case "search":
            return isSpanish ? "Servicios" : "Analytics"
        case "name":
            return isSpanish ? "Ana Martínez" : "Alex Rivera"
        default:
            return nil
        }
    }

    /// Builds the scoped Bootstrap modal backdrop + scroll restoration script for `hide_selectors`.
    /// - Checks `classList.contains` before every `add`/`remove` so its `MutationObserver` never loops.
    /// - Never marks more `.a123-hidden-backdrop` elements than currently open hidden modals (so when
    ///   Bootstrap inserts a new `.modal-backdrop` before adding `.show` to another modal, that new
    ///   backdrop stays visible).
    public static func buildScopedHideSelectorsJS(selectorsJSON: String, cssJSON: String) -> String {
        return """
        (function() {
            let style = document.getElementById('action123-hide-selectors');
            if (!style) {
                style = document.createElement('style');
                style.id = 'action123-hide-selectors';
                (document.head || document.documentElement).appendChild(style);
            }
            const nextCss = \(cssJSON);
            if (style.textContent !== nextCss) {
                style.textContent = nextCss;
            }

            const hiddenSels = \(selectorsJSON);
            window.__a123HiddenSelectors = hiddenSels;

            function addClassIfNeeded(el, cls) {
                if (el && el.classList && !el.classList.contains(cls)) {
                    el.classList.add(cls);
                }
            }
            function removeClassIfNeeded(el, cls) {
                if (el && el.classList && el.classList.contains(cls)) {
                    el.classList.remove(cls);
                }
            }
            function matchesAnyHidden(el) {
                for (const s of (window.__a123HiddenSelectors || [])) {
                    try { if (el.matches(s) || el.closest(s)) return true; } catch (_) {}
                }
                return false;
            }

            let syncing = false;
            function syncScopedBackdrops() {
                if (syncing) return;
                syncing = true;
                try {
                    const allModals = Array.from(document.querySelectorAll('.modal, [role="dialog"][aria-modal="true"]'));
                    let hiddenOpenCount = 0;
                    let otherOpenCount = 0;
                    const openHiddenModals = [];

                    for (const m of allModals) {
                        const isOpen = m.classList.contains('show')
                            || m.classList.contains('in')
                            || m.style.display === 'block'
                            || m.getAttribute('aria-modal') === 'true';
                        if (matchesAnyHidden(m)) {
                            if (isOpen) {
                                hiddenOpenCount++;
                                openHiddenModals.push(m);
                            }
                        } else if (isOpen) {
                            const st = window.getComputedStyle(m);
                            if (st.display !== 'none' && st.visibility !== 'hidden') {
                                otherOpenCount++;
                            }
                        }
                    }

                    // Never mark more hidden backdrops than currently open hidden modals.
                    let hiddenBackdrops = Array.from(document.querySelectorAll('.modal-backdrop.a123-hidden-backdrop'));
                    if (hiddenBackdrops.length > hiddenOpenCount) {
                        const excess = hiddenBackdrops.length - hiddenOpenCount;
                        for (let i = hiddenBackdrops.length - 1; i >= hiddenBackdrops.length - excess; i--) {
                            removeClassIfNeeded(hiddenBackdrops[i], 'a123-hidden-backdrop');
                        }
                        hiddenBackdrops = Array.from(document.querySelectorAll('.modal-backdrop.a123-hidden-backdrop'));
                    }

                    let needed = hiddenOpenCount - hiddenBackdrops.length;
                    if (needed > 0) {
                        // Prefer immediate sibling backdrop of an open hidden modal first.
                        for (const hm of openHiddenModals) {
                            if (needed <= 0) break;
                            const next = hm.nextElementSibling;
                            if (next && next.classList && next.classList.contains('modal-backdrop') && !next.classList.contains('a123-hidden-backdrop')) {
                                addClassIfNeeded(next, 'a123-hidden-backdrop');
                                needed--;
                            }
                        }
                    }
                    if (needed > 0) {
                        const unhiddenBackdrops = Array.from(document.querySelectorAll('.modal-backdrop:not(.a123-hidden-backdrop)'));
                        const limit = Math.min(needed, unhiddenBackdrops.length);
                        for (let i = 0; i < limit; i++) {
                            addClassIfNeeded(unhiddenBackdrops[i], 'a123-hidden-backdrop');
                        }
                    }

                    if (document.body) {
                        const shouldRestoreScroll = otherOpenCount === 0
                            && hiddenOpenCount > 0
                            && document.body.classList.contains('modal-open');
                        if (shouldRestoreScroll) {
                            addClassIfNeeded(document.body, 'a123-restore-scroll');
                        } else {
                            removeClassIfNeeded(document.body, 'a123-restore-scroll');
                        }
                    }
                } finally {
                    syncing = false;
                }
            }

            window.__a123SyncScopedBackdrops = syncScopedBackdrops;
            syncScopedBackdrops();
            if (!window.__a123HideModalObserver && document.body) {
                window.__a123HideModalObserver = new MutationObserver(() => syncScopedBackdrops());
                window.__a123HideModalObserver.observe(document.body, {
                    childList: true,
                    subtree: true,
                    attributes: true,
                    attributeFilter: ['class', 'style', 'aria-modal']
                });
            }
        })();
        """
    }

    /// Detects website language primarily from visible text; falls back to `<html lang>` ONLY when
    /// visible text is not conclusive.
    public static func detectLanguage(visibleText: String, htmlLang: String?) -> String {
        let lower = visibleText.lowercased()
        let tokens = lower.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        let tokenSet = Set(tokens)

        let esStrong: Set<String> = [
            "inicio", "servicios", "contacto", "nosotros", "productos", "precios", "cotizar",
            "cotización", "cotizacion", "solicitar", "correo", "teléfono", "telefono", "enviar",
            "conoce", "soluciones", "empresa", "empresas", "nuestros", "nuestras", "preguntas",
            "clientes", "seguridad", "capacitación", "capacitacion", "proyectos", "información",
            "informacion", "bienvenido", "bienvenidos", "equipo", "calidad", "normas"
        ]
        let esCommon: Set<String> = [
            "para", "por", "con", "más", "mas", "qué", "cómo", "está", "están", "también",
            "sobre", "todos", "todas", "tus", "sus", "del", "los", "las", "una", "uno", "nuestro"
        ]
        let enStrong: Set<String> = [
            "home", "features", "pricing", "contact", "about", "services", "started", "learn",
            "dashboard", "overview", "trial", "product", "products", "solutions", "company",
            "customers", "workflow", "workflows", "analytics", "settings", "account", "welcome",
            "support", "resources", "solutions", "trusted", "explore"
        ]
        let enCommon: Set<String> = [
            "the", "and", "for", "with", "your", "our", "from", "that", "this", "what", "how",
            "all", "more", "free", "sign", "get", "team"
        ]

        var esScore = 0
        var enScore = 0
        for tok in tokenSet {
            if esStrong.contains(tok) { esScore += 2 }
            else if esCommon.contains(tok) { esScore += 1 }
            if enStrong.contains(tok) { enScore += 2 }
            else if enCommon.contains(tok) { enScore += 1 }
        }
        // Spanish-specific diacritics/punctuation in visible text add strong signal
        let spanishChars = CharacterSet(charactersIn: "áéíóúñ¿¡")
        if lower.unicodeScalars.contains(where: { spanishChars.contains($0) }) {
            esScore += 2
        }

        // Conclusive visible text overrides <html lang>
        if esScore >= 3 && esScore >= enScore + 2 {
            return "es"
        }
        if enScore >= 3 && enScore >= esScore + 2 {
            return "en"
        }

        // Visible text was inconclusive -> use <html lang> if valid
        if let rawLang = htmlLang?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !rawLang.isEmpty {
            let primary = rawLang.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
            if primary.count >= 2 && primary.count <= 3 && primary.allSatisfy({ $0.isASCII && $0.isLetter }) {
                return primary
            }
        }

        return esScore > enScore ? "es" : "en"
    }

    /// Converts ALL-CAPS strings into natural sentence case while preserving known acronyms
    /// (e.g. `ISO`, `BBVA`, `API`, `KPI`, `SAT`, `RFC`, `PYMES`, `HR`). Mixed-case strings are kept intact.
    public static func sentenceCasePreservingAcronyms(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        guard !trimmed.isEmpty else { return "" }

        let letters = trimmed.filter { $0.isLetter }
        guard letters.count >= 2 else { return trimmed }
        let upperCount = letters.filter { $0.isUppercase }.count
        // Only normalize texts that are predominantly ALL-CAPS (>= 85% uppercase letters)
        guard Double(upperCount) / Double(letters.count) >= 0.85 else {
            return trimmed
        }

        let knownAcronyms: Set<String> = [
            "ISO", "IEC", "BBVA", "API", "KPI", "KPIS", "CRM", "ERP", "ROI", "URL", "SQL", "PDF",
            "AI", "IA", "UI", "UX", "SAT", "RFC", "CURP", "CFDI", "MXN", "USD", "CEO", "CTO",
            "B2B", "B2C", "HR", "PYMES", "USAID", "ICFJ", "INEGI", "IMSS", "INFONAVIT",
            "FOVISSSTE", "CONDUSEF", "CDMX", "MX", "FAQ", "CTA", "MCP", "4K"
        ]
        let commonShortWords: Set<String> = [
            "DE", "LA", "EL", "EN", "UN", "AL", "DEL", "LOS", "LAS", "CON", "POR", "SIN", "SUS",
            "TUS", "MAS", "MÁS", "QUE", "QUÉ", "NOS", "UNA", "UNO", "TU", "SU", "MI", "SI", "SÍ",
            "NO", "YA", "YO", "ES", "SE", "LO", "LE", "TE", "ME", "Y", "E", "O", "U", "A",
            "THE", "AND", "FOR", "OUR", "ALL", "NEW", "TOP", "PRO", "APP", "WEB", "GET", "TRY"
        ]

        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var out: [String] = []

        for (idx, token) in tokens.enumerated() {
            let leading = String(token.prefix(while: { !$0.isLetter && !$0.isNumber }))
            let rest = String(token.dropFirst(leading.count))
            let trailing = String(rest.reversed().prefix(while: { !$0.isLetter && !$0.isNumber }).reversed())
            let core = String(rest.dropLast(trailing.count))
            let upperCore = core.uppercased()

            if core.isEmpty {
                out.append(token)
                continue
            }

            let isKnownAcronym = knownAcronyms.contains(upperCore)
            let isRomanOrCode = upperCore.contains(where: { $0.isNumber }) && upperCore.contains(where: { $0.isLetter })
            let hasNoVowels = upperCore.count >= 2 && upperCore.count <= 4
                && !upperCore.contains(where: { "AEIOUÁÉÍÓÚ".contains($0) })
                && !commonShortWords.contains(upperCore)

            if isKnownAcronym || isRomanOrCode || hasNoVowels {
                out.append(leading + upperCore + trailing)
            } else {
                let lower = core.lowercased()
                if idx == 0 {
                    let cap = lower.prefix(1).uppercased() + lower.dropFirst()
                    out.append(leading + cap + trailing)
                } else {
                    out.append(leading + lower + trailing)
                }
            }
        }
        return out.joined(separator: " ")
    }

    /// Cleans an interaction label, rejecting raw DOM IDs (e.g. `#myModal`, `contact_form_1`, `btnOpenModal`),
    /// generic placeholders (`"modal"`, `"Details"`, `"Filter"`, banned generic texts), purely numeric strings,
    /// and empty search counters like `"Buscar... (0)"`. Normalizes ALL-CAPS to sentence case preserving acronyms.
    public static func sanitizeHumanLabel(_ raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-–—"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return fallback }
        let low = trimmed.lowercased()
        let bannedExact: Set<String> = [
            "modal", "open modal", "abrir modal", "dialog", "popup",
            "details", "detail", "detalles", "detalle",
            "filter", "filters", "filtro", "filtros",
            "buscar...", "search...", "buscar", "search",
            "ir a siguiente sección", "siguiente sección", "vista ampliada",
            "selector de vista", "gráfica interactiva", "grafica interactiva"
        ]
        if bannedExact.contains(low) {
            return fallback
        }
        // Reject purely numeric / currency KPI labels (e.g. "4355", "$35,747,948.00")
        if trimmed.range(of: #"^[\d\s.,$%+-]+$"#, options: .regularExpression) != nil {
            return fallback
        }
        // Reject empty-count labels like "Buscar... (0)", "Results (0)", "(0)"
        if low.contains("(0)") || low.range(of: #"\(\s*0\s*\)"#, options: .regularExpression) != nil {
            return fallback
        }
        if low.range(of: #"^(buscar|search)\s*\.{2,}"#, options: .regularExpression) != nil {
            return fallback
        }
        if trimmed.hasPrefix("#") || trimmed.hasPrefix(".") {
            return fallback
        }
        // Reject raw code-like identifiers (single token with underscores/hyphens/digits or true camelCase)
        if !trimmed.contains(" ") {
            if trimmed.contains("_") || trimmed.contains("-") {
                return fallback
            }
            let isCamelCase = trimmed.range(of: #"[a-z][A-Z]"#, options: .regularExpression) != nil
            let hasDigit = trimmed.contains(where: { $0.isNumber })
            if isCamelCase || (hasDigit && trimmed.count > 4) {
                return fallback
            }
            if ["btn", "button", "input", "field", "form", "tab", "card", "menu", "tooltip", "select", "dropdown", "accordion"].contains(low) {
                return fallback
            }
        }
        let formatted = sentenceCasePreservingAcronyms(trimmed)
        return String(formatted.prefix(60))
    }
}
