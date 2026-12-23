import Foundation
import WebKit

extension WebDemoEngine {
    private struct DiscoveredLink: Codable {
        let url: String
        let selector: String
        let label: String
        let isContentPreferred: Bool?
    }

    private struct PageContentMeta: Codable {
        let contentCardSelectors: [String]
        let hasCharts: Bool
        let hasForm: Bool
    }

    /// Phase 2: Crawls up to `maxPages` (capped at 8) same-domain pages prioritizing content pages
    /// (services, news, statistics, business lines) over form-only pages, safely probes multiple charts
    /// (donut + bar), modals, tabs, accordions, recognized forms/selects, and hover cards.
    /// Every navigation and JavaScript evaluation enforces a 20s timeout, and every selector satisfies
    /// `document.querySelectorAll(sel).length === 1` across the entire DOM (including hidden elements).
    public func exploreWebApp(
        urlString: String,
        login: LoginPlan? = nil,
        hideSelectors: [String] = [],
        maxPages: Int = 8
    ) async throws -> WebExplorationReport {
        let cap = max(1, min(maxPages, 8))
        guard let rootURL = URL(string: urlString) else {
            throw WebDemoError.invalidURL(urlString)
        }
        let rootHost = rootURL.host?.lowercased()

        struct QueueItem {
            let url: String
            let navLinkSelector: String?
            let navLinkFromUrl: String?
            let navLinkLabel: String?
            let priority: Int
        }

        var queue: [QueueItem] = [QueueItem(url: urlString, navLinkSelector: nil, navLinkFromUrl: nil, navLinkLabel: nil, priority: 100)]
        var visited: Set<String> = []
        var exploredPages: [ExploredPage] = []
        var discardedPages: [String] = []
        var allInteractions: [ExploredInteraction] = []

        while !queue.isEmpty && (exploredPages.count + discardedPages.count) < cap {
            // Always dequeue highest-priority (content-rich) pages before form-only pages
            if let bestIdx = queue.indices.max(by: { queue[$0].priority < queue[$1].priority }) {
                let item = queue.remove(at: bestIdx)
                let currentURL = item.url
                let normKey = normalizeCrawlURL(currentURL)
                if visited.contains(normKey) { continue }
                visited.insert(normKey)
                let isRootPage = (visited.count == 1)

                do {
                    let report = try await inspect(urlString: currentURL, login: isRootPage ? login : nil, hideSelectors: hideSelectors)

                    // Always keep form submit blocked during exploration
                    _ = try await evaluateJavaScriptWithTimeout("window.__a123AllowSubmit = false;", timeoutSeconds: 20.0, context: "explore.disableSubmit")

                    // Check for empty/error page OR page whose main table has zero data rows
                    let emptyCheck = try await checkPageEmptyStatus()
                    if emptyCheck.isErrorOrBlank {
                        discardedPages.append("\(currentURL) (empty or error page)")
                        continue
                    }
                    if !isRootPage && emptyCheck.hasEmptyMainTable {
                        discardedPages.append("\(currentURL) (empty main table)")
                        continue
                    }

                    // Collect same-domain visible internal links with strict unique CSS selectors
                    let links = try await discoverSameDomainLinks(rootHost: rootHost)
                    for link in links {
                        let lk = normalizeCrawlURL(link.url)
                        if !visited.contains(lk)
                            && !queue.contains(where: { normalizeCrawlURL($0.url) == lk })
                            && (visited.count + queue.count) < cap * 3 {
                            let prio = crawlPriority(url: link.url, label: link.label, isContentPreferred: link.isContentPreferred ?? true)
                            queue.append(QueueItem(
                                url: link.url,
                                navLinkSelector: link.selector,
                                navLinkFromUrl: report.url,
                                navLinkLabel: link.label,
                                priority: prio
                            ))
                        }
                    }

                    let pageMeta = try await collectPageContentMeta()
                    let pageLang = report.language ?? "en"
                    let heroOrTitle = (report.heroHeading?.isEmpty == false ? report.heroHeading! : "")
                    let pageContextLabel = item.navLinkLabel ?? heroOrTitle
                    let interactions = try await probeInteractions(
                        pageURL: report.url,
                        language: pageLang,
                        pageContextLabel: pageContextLabel
                    )
                    allInteractions.append(contentsOf: interactions)

                    let hasNonFormInteraction = interactions.contains {
                        $0.interactionType != "form_input" && $0.interactionType != "select"
                    }
                    let lowURL = report.url.lowercased()
                    let urlLooksFormOnly = lowURL.contains("/contacto") || lowURL.contains("/contact") || lowURL.contains("/resuelve") || lowURL.contains("/cotizar") || lowURL.contains("/solicitar")
                    let isFormOnly = !isRootPage
                        && !pageMeta.hasCharts
                        && !hasNonFormInteraction
                        && (urlLooksFormOnly || (pageMeta.hasForm && pageMeta.contentCardSelectors.isEmpty))

                    exploredPages.append(ExploredPage(
                        url: report.url,
                        title: report.title,
                        pageType: report.pageType,
                        headings: report.headings,
                        overlays: report.overlays ?? [],
                        interactions: interactions,
                        language: pageLang,
                        navLinkSelector: item.navLinkSelector,
                        navLinkFromUrl: item.navLinkFromUrl,
                        navLinkLabel: item.navLinkLabel,
                        primaryCtaText: report.primaryCtaText,
                        hasEmptyMainTable: emptyCheck.hasEmptyMainTable,
                        isFormOnlyPage: isFormOnly,
                        contentCardSelectors: pageMeta.contentCardSelectors.isEmpty ? nil : pageMeta.contentCardSelectors,
                        scrollHeight: report.scrollHeight,
                        heroHeading: report.heroHeading,
                        metaDescription: report.metaDescription
                    ))
                } catch {
                    discardedPages.append("\(currentURL) (\(error.localizedDescription))")
                }
            }
        }

        let top = allInteractions
            .sorted { $0.interestScore > $1.interestScore }
            .prefix(28)

        let detectedLanguage = exploredPages.first?.language ?? "en"

        return WebExplorationReport(
            rootUrl: urlString,
            pagesVisited: exploredPages.count,
            discardedPages: discardedPages,
            pages: exploredPages,
            topInteractions: Array(top),
            language: detectedLanguage
        )
    }

    private func crawlPriority(url: String, label: String, isContentPreferred: Bool) -> Int {
        let low = "\(url) \(label)".lowercased()
        let highContent = ["estadistic", "stadistic", "noticia", "news", "blog", "linea", "línea", "servicio", "service", "producto", "product", "inmueble", "solucion", "solución", "analytics", "metric", "report", "quienes", "quiénes", "nosotros", "about"]
        let formPages = ["contacto", "contact", "resuelve", "cotiza", "solicita", "linea-etica", "ética", "etica", "aviso", "privacidad", "legal"]
        if formPages.contains(where: { low.contains($0) }) {
            return 20
        }
        if highContent.contains(where: { low.contains($0) }) {
            return 90
        }
        return isContentPreferred ? 60 : 30
    }

    private func normalizeCrawlURL(_ raw: String) -> String {
        guard var comps = URLComponents(string: raw) else { return raw.lowercased() }
        comps.fragment = nil
        return (comps.string ?? raw).trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
    }

    private func collectPageContentMeta() async throws -> PageContentMeta {
        let js = """
        (function() {
            \(VirtualClockScript.uniqueSelectorHelperJS)
            const cards = [];
            const seen = new Set();
            const q = 'main article, section article, main [class*="card"], section [class*="card"], [class*="noticia"], [class*="news"], [class*="service"], [class*="linea"], [class*="negocio"], [class*="feature"]';
            for (const el of document.querySelectorAll(q)) {
                if (el.closest('form, nav, header, footer, .modal')) continue;
                const st = window.getComputedStyle(el);
                if (st.display === 'none' || st.visibility === 'hidden' || parseFloat(st.opacity) === 0) continue;
                const r = el.getBoundingClientRect();
                if (r.width < 120 || r.height < 60 || r.width > window.innerWidth * 0.92 || r.height > window.innerHeight * 0.92) continue;
                const txt = (el.innerText || '').trim();
                if (txt.length < 15) continue;
                const sel = uniqueSel(el);
                if (!sel || seen.has(sel)) continue;
                seen.add(sel);
                cards.push(sel);
                if (cards.length >= 3) break;
            }
            const hasCharts = document.querySelectorAll('.recharts-wrapper, .recharts-surface, canvas').length > 0;
            const hasForm = document.querySelectorAll('form input, form select, form textarea').length > 0;
            return JSON.stringify({ contentCardSelectors: cards, hasCharts: hasCharts, hasForm: hasForm });
        })();
        """
        guard let str = try await evaluateJavaScriptWithTimeout(js, timeoutSeconds: 20.0, context: "explore.contentMeta") as? String,
              let data = str.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(PageContentMeta.self, from: data) else {
            return PageContentMeta(contentCardSelectors: [], hasCharts: false, hasForm: false)
        }
        return parsed
    }

    private func checkPageEmptyStatus() async throws -> (isErrorOrBlank: Bool, hasEmptyMainTable: Bool) {
        let js = """
        (function() {
            const title = (document.title || '').toLowerCase();
            const text = (document.body ? document.body.innerText : '').trim();
            const isErrorOrBlank = text.length < 30 || /\\b(404|500|502|503|not found|page not found|server error)\\b/.test(title);

            let hasEmptyMainTable = false;
            const visibleTables = Array.from(document.querySelectorAll('main table, section table, table')).filter(t => {
                const st = window.getComputedStyle(t);
                if (st.display === 'none' || st.visibility === 'hidden') return false;
                const r = t.getBoundingClientRect();
                return r.width > 120 && r.height > 20;
            });
            if (visibleTables.length > 0) {
                const emptyPattern = /(sin datos|no data|no results|sin resultados|no hay registros|ningún registro|ningun registro|no records|empty|0 resultados|0 results|no se encontraron)/i;
                let totalDataRows = 0;
                for (const table of visibleTables) {
                    const bodyRows = Array.from(table.querySelectorAll('tbody tr'));
                    const candidateRows = bodyRows.length > 0 ? bodyRows : Array.from(table.querySelectorAll('tr')).slice(1);
                    const realRows = candidateRows.filter(tr => {
                        const cells = Array.from(tr.querySelectorAll('td'));
                        if (cells.length === 0) return false;
                        const txt = (tr.innerText || '').trim();
                        if (txt.length === 0) return false;
                        if (cells.length === 1 && emptyPattern.test(txt)) return false;
                        if (emptyPattern.test(txt) && txt.length < 60) return false;
                        return true;
                    });
                    totalDataRows += realRows.length;
                }
                const hasCharts = document.querySelectorAll('.recharts-wrapper, canvas').length > 0;
                if (totalDataRows === 0 && !hasCharts) {
                    hasEmptyMainTable = true;
                }
            } else {
                const mainText = (document.querySelector('main')?.innerText || text).slice(0, 1200);
                const hasZeroSearch = Array.from(document.querySelectorAll('input')).some(inp => /\\(\\s*0\\s*\\)/.test(inp.getAttribute('placeholder') || ''));
                const hasEmptyCopy = /(sin datos|no hay datos|no data|no records|0 resultados|0 results|sin registros|no se encontraron)/i.test(mainText);
                const hasCharts = document.querySelectorAll('.recharts-wrapper, canvas').length > 0;
                if ((hasZeroSearch || hasEmptyCopy) && !hasCharts && mainText.length < 700) {
                    hasEmptyMainTable = true;
                }
            }
            return JSON.stringify({ isErrorOrBlank: isErrorOrBlank, hasEmptyMainTable: hasEmptyMainTable });
        })();
        """
        struct EmptyStatus: Decodable {
            let isErrorOrBlank: Bool
            let hasEmptyMainTable: Bool
        }
        guard let str = try await evaluateJavaScriptWithTimeout(js, timeoutSeconds: 20.0, context: "explore.checkPageEmptyStatus") as? String,
              let data = str.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(EmptyStatus.self, from: data) else {
            return (false, false)
        }
        return (parsed.isErrorOrBlank, parsed.hasEmptyMainTable)
    }

    private func discoverSameDomainLinks(rootHost: String?) async throws -> [DiscoveredLink] {
        let hostJS = jsString(rootHost ?? "")
        let js = """
        (function() {
            const rootHost = \(hostJS);
            \(VirtualClockScript.uniqueSelectorHelperJS)
            function isVis(el) {
                const st = window.getComputedStyle(el);
                if (st.display === 'none' || st.visibility === 'hidden' || parseFloat(st.opacity) === 0) return false;
                const r = el.getBoundingClientRect();
                return r.width >= 16 && r.height >= 14;
            }

            const out = [];
            const seen = new Set();
            const currentClean = window.location.href.split('#')[0].replace(/\\/+$/, '').toLowerCase();
            // Always inspect navbar/header/aside links first so real menu labels ("Estadísticas", "Noticias", "Líneas de negocio") win
            const linkGroups = [
                { els: document.querySelectorAll('nav a[href], header a[href], aside a[href]'), nav: true },
                { els: document.querySelectorAll('main a[href], section a[href]'), nav: false }
            ];
            for (const group of linkGroups) {
                for (const a of group.els) {
                    try {
                        if (!isVis(a)) continue;
                        const href = (a.getAttribute('href') || '').trim();
                        if (!href || href.startsWith('#') || href.startsWith('javascript:') || href.startsWith('mailto:') || href.startsWith('tel:')) continue;
                        const u = new URL(href, window.location.href);
                        if (rootHost && u.host.toLowerCase() !== rootHost) continue;
                        if (/(logout|signout|delete|download|checkout|cart|\\.pdf|\\.zip)/i.test(u.pathname)) continue;
                        u.hash = '';
                        const clean = u.toString();
                        const cleanNorm = clean.replace(/\\/+$/, '').toLowerCase();
                        if (cleanNorm === currentClean || seen.has(cleanNorm)) continue;
                        const sel = uniqueSel(a);
                        if (!sel) continue;
                        const label = (a.innerText || a.getAttribute('aria-label') || a.getAttribute('title') || '').trim().replace(/\\s+/g, ' ').slice(0, 60);
                        // Skip empty or purely numeric/currency KPI labels (e.g. "4355")
                        if (label.length < 2 || /^[\\d\\s.,$%+-]+$/.test(label)) continue;
                        seen.add(cleanNorm);
                        out.push({ url: clean, selector: sel, label: label, isContentPreferred: group.nav });
                        if (out.length >= 14) break;
                    } catch (_) {}
                }
                if (out.length >= 14) break;
            }
            return JSON.stringify(out);
        })();
        """
        guard let str = try await evaluateJavaScriptWithTimeout(js, timeoutSeconds: 20.0, context: "explore.discoverLinks") as? String,
              let data = str.data(using: .utf8),
              let arr = try? JSONDecoder().decode([DiscoveredLink].self, from: data) else {
            return []
        }
        return arr
    }

    private func probeInteractions(pageURL: String, language: String, pageContextLabel: String) async throws -> [ExploredInteraction] {
        // Trigger lazy-hydrated islands/charts below the fold (e.g. Astro client:visible bar charts)
        let hydrateJS = """
        (function() {
            if (document.documentElement.scrollHeight > window.innerHeight * 1.2) {
                window.scrollTo({ top: Math.floor(document.documentElement.scrollHeight * 0.55), behavior: 'instant' });
                return true;
            }
            return false;
        })();
        """
        if (try? await evaluateJavaScriptWithTimeout(hydrateJS, timeoutSeconds: 10.0, context: "explore.hydrateScroll") as? Bool) == true {
            try? await Task.sleep(nanoseconds: 280_000_000)
            _ = try? await evaluateJavaScriptWithTimeout("window.scrollTo({ top: 0, behavior: 'instant' });", timeoutSeconds: 10.0, context: "explore.hydrateReset")
            try? await Task.sleep(nanoseconds: 100_000_000)
        }

        let candidatesJS = """
        (function() {
            \(VirtualClockScript.uniqueSelectorHelperJS)
            function isVis(el, minSize) {
                const st = window.getComputedStyle(el);
                if (st.display === 'none' || st.visibility === 'hidden' || parseFloat(st.opacity) === 0) return false;
                const r = el.getBoundingClientRect();
                return r.width >= minSize && r.height >= minSize;
            }
            function isCaptchaOrIframe(el) {
                if (!el) return true;
                const tag = (el.tagName || '').toLowerCase();
                if (tag === 'iframe') return true;
                if (el.closest('iframe, .g-recaptcha, .recaptcha, [id*="recaptcha" i], [class*="recaptcha" i], [class*="captcha" i], [class*="turnstile" i], [class*="hcaptcha" i]')) return true;
                const meta = ((el.id || '') + ' ' + (el.getAttribute('name') || '') + ' ' + (el.getAttribute('class') || '') + ' ' + (el.getAttribute('title') || '')).toLowerCase();
                if (/(recaptcha|g-recaptcha|hcaptcha|turnstile|captcha)/.test(meta)) return true;
                return false;
            }
            function isEmptyTableOrSearchContext(el, type) {
                const ph = (el.getAttribute('placeholder') || '').toLowerCase();
                const aria = (el.getAttribute('aria-label') || '').toLowerCase();
                if (/\\(\\s*0\\s*\\)/.test(ph) || /\\(\\s*0\\s*\\)/.test(aria)) return true;

                const container = el.closest('section, [class*="card"], [class*="table"], main, div.container, form')?.parentElement || el.closest('section, [class*="card"], main');
                if (type === 'search' || type === 'select' || el.closest('table')) {
                    const scope = el.closest('table') || container;
                    if (scope) {
                        const table = scope.tagName === 'TABLE' ? scope : scope.querySelector('table');
                        if (table) {
                            const bodyRows = Array.from(table.querySelectorAll('tbody tr')).filter(tr => {
                                const txt = (tr.innerText || '').trim().toLowerCase();
                                return txt.length > 0 && !/(sin datos|no data|no results|sin resultados|ningún registro|empty|0 resultados|0 results)/.test(txt);
                            });
                            if (bodyRows.length === 0) return true;
                        }
                        if (type === 'search') {
                            const scopeText = (scope.innerText || '').toLowerCase().slice(0, 600);
                            if (/(sin datos|no data|no results|sin resultados|0 resultados|0 results|ningún resultado)/.test(scopeText)) {
                                return true;
                            }
                        }
                    }
                }
                return false;
            }
            function cleanText(s) {
                return (s || '').trim().replace(/\\s+/g, ' ').replace(/^[-–—\\s]+|[-–—\\s]+$/g, '').slice(0, 60);
            }
            function nearestSectionHeading(el) {
                const elRect = el.getBoundingClientRect();
                let cur = el.parentElement;
                for (let depth = 0; depth < 6 && cur && cur !== document.body; depth++) {
                    const candidates = Array.from(cur.querySelectorAll('h1, h2, h3, h4, h5, [class*="title"], legend'))
                        .filter(h => {
                            if (h.closest('.modal, [role="dialog"], header, nav')) return false;
                            if (!isVis(h, 8)) return false;
                            const txt = cleanText(h.innerText);
                            if (!txt || txt.length < 2 || txt.length > 50 || /^[\\d\\s.,$%+-]+$/.test(txt)) return false;
                            const hr = h.getBoundingClientRect();
                            // Must be visually above or near the same row as the element
                            return hr.top <= elRect.top + 40;
                        });
                    if (candidates.length > 0) {
                        candidates.sort((a, b) => {
                            const ra = a.getBoundingClientRect();
                            const rb = b.getBoundingClientRect();
                            const da = Math.hypot((ra.left + ra.width / 2) - (elRect.left + elRect.width / 2), Math.max(0, elRect.top - ra.bottom));
                            const db = Math.hypot((rb.left + rb.width / 2) - (elRect.left + elRect.width / 2), Math.max(0, elRect.top - rb.bottom));
                            return da - db;
                        });
                        return cleanText(candidates[0].innerText);
                    }
                    cur = cur.parentElement;
                }
                return '';
            }
            function resolveHumanLabel(el, type) {
                const tag = el.tagName.toLowerCase();
                if (type === 'chart_tooltip') {
                    // Find title of THIS specific chart card (e.g. "Procedimientos", "Contrataciones", "Contratos")
                    let cur = el.closest('.recharts-wrapper, .recharts-responsive-container, svg');
                    for (let depth = 0; depth < 5 && cur && cur !== document.body; depth++) {
                        const prev = cur.previousElementSibling;
                        if (prev && cleanText(prev.innerText) && cleanText(prev.innerText).length <= 45 && !/^[\\d\\s.,$%+-]+$/.test(cleanText(prev.innerText))) {
                            return cleanText(prev.innerText);
                        }
                        const hd = cur.querySelector('h1, h2, h3, h4, h5, p, .card-title');
                        if (hd && !hd.closest('.recharts-wrapper') && cleanText(hd.innerText) && cleanText(hd.innerText).length <= 45 && !/^[\\d\\s.,$%+-]+$/.test(cleanText(hd.innerText))) {
                            return cleanText(hd.innerText);
                        }
                        cur = cur.parentElement;
                    }
                    const nameAttr = cleanText(el.getAttribute('name') || el.getAttribute('aria-label'));
                    if (nameAttr) return nameAttr;
                    return nearestSectionHeading(el);
                }
                // Point #2: Form inputs & selects use ONLY label, aria-label, placeholder, or select's first option — NEVER page heading!
                if (tag === 'input' || tag === 'textarea' || tag === 'select') {
                    if (el.id) {
                        const lbl = document.querySelector('label[for="' + CSS.escape(el.id) + '"]');
                        if (lbl && cleanText(lbl.innerText)) return cleanText(lbl.innerText);
                    }
                    const parentLbl = el.closest('label');
                    if (parentLbl && cleanText(parentLbl.innerText)) return cleanText(parentLbl.innerText);
                    const aria = cleanText(el.getAttribute('aria-label'));
                    if (aria) return aria;
                    const ph = cleanText(el.getAttribute('placeholder'));
                    if (ph) return ph;
                    if (tag === 'select' && el.options && el.options.length > 0) {
                        const firstOpt = cleanText(el.options[0].textContent || el.options[0].text || '');
                        if (firstOpt) return firstOpt;
                    }
                    return '';
                }
                // Point #2: Modal triggers prefer the target modal's own title (e.g. "Política de Calidad")
                if (type === 'modal') {
                    const targetSel = el.getAttribute('data-bs-target') || el.getAttribute('data-target')
                        || ((el.getAttribute('href') || '').startsWith('#') ? el.getAttribute('href') : '');
                    if (targetSel && targetSel.length > 1) {
                        try {
                            const modalEl = document.querySelector(targetSel);
                            const titleEl = modalEl ? modalEl.querySelector('.modal-title, h1, h2, h3, h4, h5, .modal-header, strong') : null;
                            const mTitle = titleEl ? cleanText(titleEl.textContent) : '';
                            if (mTitle) return mTitle;
                        } catch (_) {}
                    }
                    const btnText = cleanText(el.innerText || el.getAttribute('aria-label'));
                    if (btnText && !/^(open\\s+)?modal$/i.test(btnText) && !/^(ver\\s+m[aá]s|m[aá]s\\s+info|details|detalles)$/i.test(btnText)) return btnText;
                    return '';
                }
                if (type === 'hover_card') {
                    const hd = el.querySelector('h1, h2, h3, h4, h5, .card-title');
                    if (hd && cleanText(hd.innerText)) return cleanText(hd.innerText);
                }
                const direct = cleanText(el.innerText || el.getAttribute('aria-label') || el.getAttribute('title'));
                if (direct) return direct;
                return nearestSectionHeading(el);
            }

            const found = [];
            const seen = new Set();

            // Point #5: Gather Recharts elements PER DISTINCT CHART WRAPPER (prioritizing donut + bar variety!)
            const chartWrappers = Array.from(document.querySelectorAll('.recharts-wrapper, .recharts-responsive-container, svg.recharts-surface'));
            const seenChartGroups = new Set();
            for (const wrap of chartWrappers) {
                if (isCaptchaOrIframe(wrap) || !isVis(wrap, 40)) continue;
                const canonicalWrap = wrap.closest('.recharts-wrapper') || wrap;
                const gKey = uniqueSel(canonicalWrap) || uniqueSel(wrap);
                if (!gKey || seenChartGroups.has(gKey)) continue;
                seenChartGroups.add(gKey);

                const rawBarTargets = Array.from(canonicalWrap.querySelectorAll('.recharts-bar-rectangle'))
                    .filter(el => isVis(el, 6))
                    .map(el => {
                        const r = el.getBoundingClientRect();
                        return { el: el, mag: Math.max(r.height, r.width), area: r.width * r.height };
                    });
                let chartTargets = [];
                if (rawBarTargets.length > 0) {
                    // Point #2: Skip near-empty bars (< 22% of max bar height/width) and pick the highest-value bars first!
                    const maxMag = Math.max(...rawBarTargets.map(b => b.mag), 1);
                    const strongBars = rawBarTargets
                        .filter(b => b.mag >= maxMag * 0.22 && b.mag >= 14)
                        .sort((a, b) => b.area - a.area);
                    chartTargets = (strongBars.length > 0 ? strongBars : rawBarTargets.sort((a, b) => b.area - a.area))
                        .map(b => b.el);
                } else {
                    chartTargets = Array.from(canonicalWrap.querySelectorAll('.recharts-sector, .recharts-pie-sector, .recharts-active-dot'))
                        .filter(el => isVis(el, 6))
                        .map(el => {
                            const r = el.getBoundingClientRect();
                            return { el: el, area: r.width * r.height };
                        })
                        .sort((a, b) => b.area - a.area)
                        .map(x => x.el);
                }
                let pickedInThisChart = 0;
                for (const el of chartTargets) {
                    const sel = uniqueSel(el);
                    if (!sel || seen.has(sel)) continue;
                    seen.add(sel);
                    found.push({
                        selector: sel,
                        type: 'chart_tooltip',
                        label: resolveHumanLabel(el, 'chart_tooltip'),
                        sectionHeading: nearestSectionHeading(canonicalWrap),
                        href: '',
                        inputType: '',
                        fieldName: '',
                        fieldId: el.id || '',
                        placeholder: '',
                        tag: el.tagName.toLowerCase(),
                        insideForm: false,
                        formSelector: '',
                        groupKey: gKey
                    });
                    pickedInThisChart++;
                    if (pickedInThisChart >= 2) break;
                }
                if (seenChartGroups.size >= 5) break;
            }

            const specs = [
                { q: '[role="tab"], [data-tab], .tab-btn, .nav-tabs button, .nav-tabs a', type: 'tab', minSize: 16 },
                { q: '[data-bs-toggle="modal"], [data-toggle="modal"], [data-modal], [aria-haspopup="dialog"], button[id*="modal" i], button[class*="modal" i]', type: 'modal', minSize: 16 },
                { q: 'details > summary, .accordion-button, [aria-expanded]:not([role="tab"]), [data-accordion]', type: 'accordion', minSize: 16 },
                { q: '[aria-haspopup="menu"], [aria-haspopup="true"], .dropdown-toggle, [class*="menu"] > button, [class*="dropdown"]', type: 'menu', minSize: 16 },
                { q: '[data-tooltip], [data-bs-toggle="tooltip"], [title]:not(a), [class*="tooltip-trigger"], canvas', type: 'tooltip', minSize: 16 },
                { q: '[class*="card"], article, [class*="service-item"], [class*="feature-item"]', type: 'hover_card', minSize: 16 },
                { q: '.carousel-control-next, [data-slide="next"], [aria-label*="next" i]', type: 'carousel', minSize: 16 },
                { q: 'select', type: 'select', minSize: 16 },
                { q: 'input[type="search"], input[placeholder*="search" i], input[placeholder*="buscar" i]', type: 'search', minSize: 16 },
                { q: 'input[type="text"], input[type="email"], input[type="tel"], input[type="number"], textarea', type: 'form_input', minSize: 16 }
            ];

            for (const spec of specs) {
                for (const el of document.querySelectorAll(spec.q)) {
                    if (isCaptchaOrIframe(el)) continue;
                    if (!isVis(el, spec.minSize)) continue;
                    if (isEmptyTableOrSearchContext(el, spec.type)) continue;
                    if (spec.type === 'hover_card') {
                        const r = el.getBoundingClientRect();
                        if (r.width > window.innerWidth * 0.85 || r.height > window.innerHeight * 0.85) continue;
                    }
                    const sel = uniqueSel(el);
                    if (!sel || seen.has(sel)) continue;
                    seen.add(sel);
                    const formEl = el.closest('form');
                    const formSel = formEl ? uniqueSel(formEl) : '';
                    found.push({
                        selector: sel,
                        type: spec.type,
                        label: resolveHumanLabel(el, spec.type),
                        sectionHeading: (spec.type === 'form_input' || spec.type === 'select') ? '' : nearestSectionHeading(el),
                        href: el.getAttribute('href') || '',
                        inputType: el.getAttribute('type') || '',
                        fieldName: el.getAttribute('name') || '',
                        fieldId: el.id || '',
                        placeholder: el.getAttribute('placeholder') || '',
                        tag: el.tagName.toLowerCase(),
                        insideForm: Boolean(formEl || el.getAttribute('form')),
                        formSelector: formSel,
                        groupKey: ''
                    });
                    if (found.filter(f => f.type === spec.type).length >= 4) break;
                }
            }
            return JSON.stringify(found.slice(0, 30));
        })();
        """

        struct Candidate: Codable {
            let selector: String
            let type: String
            let label: String
            let sectionHeading: String
            let href: String
            let inputType: String
            let fieldName: String
            let fieldId: String
            let placeholder: String
            let tag: String
            let insideForm: Bool
            let formSelector: String
            let groupKey: String
        }

        guard let str = try await evaluateJavaScriptWithTimeout(candidatesJS, timeoutSeconds: 20.0, context: "explore.candidates") as? String,
              let data = str.data(using: .utf8),
              let candidates = try? JSONDecoder().decode([Candidate].self, from: data) else {
            return []
        }

        var results: [ExploredInteraction] = []
        var seenTooltipsByGroup: Set<String> = []

        for cand in candidates {
            if VirtualClockScript.isBlockedInteractiveAction(
                text: cand.label,
                href: cand.href,
                inputType: cand.inputType,
                tagName: cand.tag,
                isInsideForm: cand.insideForm,
                allowSubmit: false
            ) {
                continue
            }

            var fieldKind: String? = nil
            if cand.type == "form_input" || cand.type == "search" {
                fieldKind = VirtualClockScript.inferFieldKind(
                    fieldName: cand.fieldName,
                    fieldId: cand.fieldId,
                    placeholder: cand.placeholder,
                    label: cand.label,
                    inputType: cand.inputType,
                    tagName: cand.tag
                )
                if fieldKind == nil {
                    continue
                }
            } else if cand.type == "select" {
                // Distinct semantic key for each select so it counts as a form field without duplicating
                let keyBase = !cand.fieldName.isEmpty ? cand.fieldName : (!cand.fieldId.isEmpty ? cand.fieldId : cand.label)
                fieldKind = "select:\(keyBase.lowercased())"
            }

            let sectionCtx: String
            if cand.type == "form_input" || cand.type == "select" {
                // Point #2: Never use page heading for form fields or selects!
                sectionCtx = ""
            } else {
                sectionCtx = !cand.sectionHeading.isEmpty ? cand.sectionHeading : pageContextLabel
            }
            let fallbackLabel = localizedFallbackLabel(for: cand.type, fieldKind: fieldKind, sectionContext: sectionCtx, language: language)
            let cleanLabel = VirtualClockScript.sanitizeHumanLabel(cand.label, fallback: fallbackLabel)

            if let probed = try await probeSingleCandidate(
                pageURL: pageURL,
                selector: cand.selector,
                type: cand.type,
                label: cleanLabel,
                fieldKind: fieldKind,
                formSelector: cand.formSelector.isEmpty ? nil : cand.formSelector,
                groupKey: cand.groupKey.isEmpty ? nil : cand.groupKey,
                sectionHeading: cand.sectionHeading.isEmpty ? nil : cand.sectionHeading,
                language: language
            ) {
                if probed.visualChangeSize > 0.001 {
                    if let tip = probed.tooltipText?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !tip.isEmpty {
                        let sig = "\(probed.groupKey ?? pageURL)|\(tip)"
                        if seenTooltipsByGroup.contains(sig) { continue }
                        seenTooltipsByGroup.insert(sig)
                    }
                    results.append(probed)
                }
            }
        }
        return results
    }

    private func localizedFallbackLabel(for type: String, fieldKind: String?, sectionContext: String, language: String) -> String {
        let es = language.lowercased().hasPrefix("es")
        if let fk = fieldKind {
            switch fk {
            case "bank": return es ? "Banco" : "Bank"
            case "account_number": return es ? "Número de crédito" : "Account number"
            case "state": return es ? "Estado" : "State"
            case "email": return es ? "Correo electrónico" : "Email address"
            case "phone": return es ? "Teléfono" : "Phone number"
            case "number": return es ? "Cantidad" : "Number"
            case "city": return es ? "Ciudad" : "City"
            case "message": return es ? "Mensaje" : "Message"
            case "name": return es ? "Nombre" : "Name"
            case "search": return es ? "Buscador" : "Search"
            default: break
            }
        }
        let cleanContext = VirtualClockScript.sanitizeHumanLabel(sectionContext, fallback: "")
        if !cleanContext.isEmpty {
            return cleanContext
        }
        switch type {
        case "chart_tooltip": return es ? "Estadísticas" : "Metrics"
        case "modal": return es ? "Información" : "Overview"
        case "tab": return es ? "Pestaña" : "View tab"
        case "accordion": return es ? "Preguntas frecuentes" : "Key information"
        case "menu": return es ? "Menú" : "Menu"
        case "tooltip": return es ? "Indicadores" : "Live metrics"
        case "hover_card": return es ? "Servicios" : "Featured item"
        case "select": return es ? "Opción" : "Option"
        case "search": return es ? "Buscador" : "Quick search"
        case "form_input": return es ? "Contacto" : "Contact form"
        default: return es ? "Contenido" : "Section"
        }
    }

    private func probeSingleCandidate(
        pageURL: String,
        selector: String,
        type: String,
        label: String,
        fieldKind: String?,
        formSelector: String?,
        groupKey: String?,
        sectionHeading: String?,
        language: String
    ) async throws -> ExploredInteraction? {
        // Point #5: Scroll off-screen elements (such as bar charts below the fold) into view before probing
        let scrollIntoViewJS = """
        (function() {
            const el = document.querySelector(\(jsString(selector)));
            if (!el) return false;
            const r = el.getBoundingClientRect();
            if (r.top < 0 || r.bottom > window.innerHeight) {
                el.scrollIntoView({ block: 'center', behavior: 'instant' });
            }
            return true;
        })();
        """
        _ = try await evaluateJavaScriptWithTimeout(scrollIntoViewJS, timeoutSeconds: 10.0, context: "explore.scrollProbe")

        let beforeJS = """
        (function() {
            const snap = new Map();
            let idx = 0;
            for (const el of document.querySelectorAll('*')) {
                const st = window.getComputedStyle(el);
                const r = el.getBoundingClientRect();
                const vis = st.display !== 'none' && st.visibility !== 'hidden' && parseFloat(st.opacity) > 0.01 && r.width > 4 && r.height > 4;
                el.__a123ProbeId = ++idx;
                snap.set(idx, {
                    vis: vis,
                    w: r.width,
                    h: r.height,
                    bg: st.backgroundColor,
                    color: st.color,
                    transform: st.transform,
                    shadow: st.boxShadow,
                    border: st.borderColor,
                    opacity: st.opacity,
                    text: el.children.length === 0 ? (el.textContent || '').slice(0, 40) : '',
                    val: (el.value || '').slice(0, 40)
                });
            }
            window.__a123BeforeSnap = snap;
            return true;
        })();
        """
        _ = try await evaluateJavaScriptWithTimeout(beforeJS, timeoutSeconds: 20.0, context: "explore.probeBefore")

        switch type {
        case "chart_tooltip", "tooltip", "menu", "hover_card":
            await setHover(selector: selector)
            if type == "chart_tooltip" {
                _ = try? await dispatchMouseEvents(selector: selector, isClick: false)
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
            if type == "menu" {
                _ = try? await dispatchMouseEvents(selector: selector, isClick: true)
                try? await Task.sleep(nanoseconds: 180_000_000)
            }
        case "form_input", "search":
            guard let dummy = VirtualClockScript.dummyFormValue(fieldKind: fieldKind, label: label, language: language) else {
                return nil
            }
            let lastChar = String(dummy.last ?? "a")
            await typeCharacter(selector: selector, currentValue: dummy, char: lastChar, masked: false)
            try? await Task.sleep(nanoseconds: 120_000_000)
        case "select":
            await selectOption(selector: selector, value: nil)
            try? await Task.sleep(nanoseconds: 120_000_000)
        default:
            _ = try? await dispatchMouseEvents(selector: selector, isClick: true)
            try? await Task.sleep(nanoseconds: 260_000_000)
        }

        let afterJS = """
        (function() {
            \(VirtualClockScript.uniqueSelectorHelperJS)

            const before = window.__a123BeforeSnap || new Map();
            const vpArea = Math.max(window.innerWidth * window.innerHeight, 1);
            let bestEl = null;
            let bestArea = 0;
            let changeKinds = new Set();

            for (const el of document.querySelectorAll('*')) {
                if (el.tagName === 'HTML' || el.tagName === 'BODY' || el.tagName === 'SCRIPT' || el.tagName === 'STYLE') continue;
                const st = window.getComputedStyle(el);
                const r = el.getBoundingClientRect();
                const vis = st.display !== 'none' && st.visibility !== 'hidden' && parseFloat(st.opacity) > 0.01 && r.width > 4 && r.height > 4;
                const prev = before.get(el.__a123ProbeId);
                let changed = false;
                if (!prev && vis) {
                    changed = true;
                    changeKinds.add('appeared');
                } else if (prev) {
                    if (!prev.vis && vis) {
                        changed = true;
                        changeKinds.add('revealed');
                    } else if (vis && (Math.abs(r.height - prev.h) > 12 || Math.abs(r.width - prev.w) > 12)) {
                        changed = true;
                        changeKinds.add('resized');
                    } else if (vis && (
                        st.backgroundColor !== prev.bg
                        || st.color !== prev.color
                        || st.transform !== prev.transform
                        || st.boxShadow !== prev.shadow
                        || st.borderColor !== prev.border
                    )) {
                        changed = true;
                        changeKinds.add('styled');
                    } else if (vis && (el.value || '').slice(0, 40) !== prev.val) {
                        changed = true;
                        changeKinds.add('value_updated');
                    } else if (vis && el.children.length === 0 && (el.textContent || '').slice(0, 40) !== prev.text) {
                        changed = true;
                        changeKinds.add('text_updated');
                    }
                }
                if (changed && vis) {
                    const area = Math.min(r.width * r.height, vpArea);
                    const areaRatio = area / vpArea;
                    if (areaRatio < 0.92 && area > bestArea) {
                        bestArea = area;
                        bestEl = el;
                    }
                }
            }

            let tooltipText = null;
            for (const visibleTooltip of document.querySelectorAll('.recharts-tooltip-wrapper')) {
                const tst = window.getComputedStyle(visibleTooltip);
                const tr = visibleTooltip.getBoundingClientRect();
                const txt = (visibleTooltip.innerText || '').trim().replace(/\\s+/g, ' ').slice(0, 120);
                if (tst.visibility !== 'hidden' && tst.display !== 'none' && tr.width > 10 && tr.height > 10 && txt.length > 0) {
                    const chartWrap = visibleTooltip.closest('.recharts-wrapper') || visibleTooltip;
                    bestEl = chartWrap;
                    bestArea = Math.max(bestArea, chartWrap.getBoundingClientRect().width * chartWrap.getBoundingClientRect().height);
                    changeKinds.add('tooltip');
                    tooltipText = txt;
                    break;
                }
            }

            let modalTitle = null;
            let closeSelector = null;
            if (\(jsString(type)) === 'modal') {
                const hiddenSels = window.__a123HiddenSelectors || [];
                function isHiddenRule(el) {
                    for (const s of hiddenSels) { try { if (el.matches(s) || el.closest(s)) return true; } catch (_) {} }
                    return false;
                }
                const openModals = Array.from(document.querySelectorAll('.modal.show, .modal.in, .modal[style*="display: block"], [role="dialog"][aria-modal="true"], [role="dialog"].open, [role="dialog"].show'))
                    .filter(m => {
                        if (isHiddenRule(m)) return false;
                        const st = window.getComputedStyle(m);
                        return st.display !== 'none' && st.visibility !== 'hidden' && parseFloat(st.opacity) > 0.05;
                    });
                const openModal = openModals[openModals.length - 1] || null;
                if (openModal) {
                    bestEl = openModal;
                    const mr = openModal.getBoundingClientRect();
                    bestArea = Math.max(bestArea, mr.width * mr.height);
                    const titleEl = openModal.querySelector('.modal-title, h1, h2, h3, h4, h5, .modal-header, p > strong, strong');
                    if (titleEl && titleEl.textContent) {
                        modalTitle = titleEl.textContent.trim().replace(/\\s+/g, ' ').slice(0, 60);
                    }
                    const closeBtn = openModal.querySelector('[data-bs-dismiss="modal"], [data-dismiss="modal"], .btn-close, .close, button[aria-label*="close" i], button[aria-label*="cerrar" i], .modal-close');
                    if (closeBtn) {
                        closeSelector = uniqueSel(closeBtn) || null;
                    }
                }
            } else if (\(jsString(type)) === 'form_input' || \(jsString(type)) === 'select' || \(jsString(type)) === 'search') {
                const targetEl = document.querySelector(\(jsString(selector)));
                if (targetEl) {
                    bestEl = targetEl;
                }
            }

            window.__a123BeforeSnap = null;
            return JSON.stringify({
                ratio: Math.min(bestArea / vpArea, 1.0),
                resultSelector: bestEl ? (uniqueSel(bestEl) || null) : null,
                changes: Array.from(changeKinds).join(', '),
                modalTitle: modalTitle,
                closeSelector: closeSelector,
                tooltipText: tooltipText
            });
        })();
        """

        struct ProbeDiff: Codable {
            let ratio: Double
            let resultSelector: String?
            let changes: String
            let modalTitle: String?
            let closeSelector: String?
            let tooltipText: String?
        }

        let diff: ProbeDiff?
        if let str = try await evaluateJavaScriptWithTimeout(afterJS, timeoutSeconds: 20.0, context: "explore.probeAfter") as? String,
           let data = str.data(using: .utf8) {
            diff = try? JSONDecoder().decode(ProbeDiff.self, from: data)
        } else {
            diff = nil
        }

        if type == "modal" {
            if let closeSel = diff?.closeSelector, !closeSel.isEmpty {
                _ = try? await dispatchMouseEvents(selector: closeSel, isClick: true)
                try? await Task.sleep(nanoseconds: 240_000_000)
            }
            let stillOpen1 = await visibleOpenModals()
            for om in stillOpen1 {
                if let dSel = om.dismissSelector, !dSel.isEmpty {
                    _ = try? await dispatchMouseEvents(selector: dSel, isClick: true)
                    try? await Task.sleep(nanoseconds: 240_000_000)
                }
            }
            let stillOpen2 = await visibleOpenModals()
            if !stillOpen2.isEmpty {
                await pressKey(key: "Escape", selector: stillOpen2.first?.selector)
                try? await Task.sleep(nanoseconds: 240_000_000)
            }
        } else if type == "chart_tooltip" || type == "tooltip" || type == "menu" || type == "hover_card" {
            await setHover(selector: nil)
        }

        guard let diff, diff.ratio > 0.001 else { return nil }

        let typeBonus: Double
        switch type {
        case "chart_tooltip": typeBonus = 44
        case "modal": typeBonus = 32
        case "tab": typeBonus = 28
        case "accordion": typeBonus = 24
        case "menu": typeBonus = 22
        case "hover_card": typeBonus = 21
        case "tooltip": typeBonus = 20
        case "form_input", "search": typeBonus = 18
        case "select": typeBonus = 16
        default: typeBonus = 14
        }
        let areaScore = min(55.0, sqrt(diff.ratio) * 90.0)
        let score = min(100.0, ((typeBonus + areaScore) * 10).rounded() / 10)

        let resolvedLabel: String
        if type == "modal", let mTitle = diff.modalTitle, !mTitle.isEmpty {
            resolvedLabel = VirtualClockScript.sanitizeHumanLabel(mTitle, fallback: label)
        } else {
            resolvedLabel = label
        }

        return ExploredInteraction(
            pageUrl: pageURL,
            selector: selector,
            interactionType: type,
            label: resolvedLabel,
            whatChanged: diff.changes.isEmpty ? "visual_change" : diff.changes,
            resultSelector: diff.resultSelector,
            visualChangeSize: (diff.ratio * 1000).rounded() / 1000,
            interestScore: score,
            fieldKind: fieldKind,
            formSelector: formSelector,
            closeSelector: diff.closeSelector,
            groupKey: groupKey,
            tooltipText: diff.tooltipText,
            sectionHeading: sectionHeading
        )
    }
}
