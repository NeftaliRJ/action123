import Foundation
import Action123Core

/// Validates storyboards against Phase 3 cinematic rules before rendering.
public enum StoryboardValidator {
    private static let interactiveActions: Set<DemoStep.Action> = [
        .hover, .click, .typeText, .typeSecret, .selectOption, .pressKey, .drag
    ]

    public static func validate(_ storyboard: DemoStoryboard, allowConsecutiveScrolls: Bool = false) -> [String] {
        var warnings: [String] = []
        let allSteps = storyboard.scenes.flatMap(\.steps)
        guard !allSteps.isEmpty else {
            return ["Storyboard has no steps."]
        }

        let captionsDisabled = (storyboard.captionsEnabled == false)
        let isPortfolio = allowConsecutiveScrolls || storyboard.demoStyle == "portfolio"

        // 1. Check interactive percentage (>= 50%)
        let interactiveCount = allSteps.filter { interactiveActions.contains($0.action) }.count
        let interactiveRatio = Double(interactiveCount) / Double(allSteps.count)
        if !isPortfolio && allSteps.count >= 4 && interactiveRatio < 0.5 {
            warnings.append(String(format: "Only %.0f%% of steps are interactive (target >= 50%%).", interactiveRatio * 100))
        }

        // 2. Never two scroll_to steps in a row (allowed in portfolio mode or whenever captions are disabled)
        if !isPortfolio && !captionsDisabled {
            for i in 0..<(allSteps.count - 1) {
                if allSteps[i].action == .scrollTo && allSteps[i + 1].action == .scrollTo {
                    warnings.append("Two consecutive scroll_to steps detected at index \(i) and \(i + 1).")
                }
            }
        }

        // 3. No static wait > 1.5s without caption (only when captions are enabled)
        if !isPortfolio && !captionsDisabled {
            for (i, step) in allSteps.enumerated() {
                if step.action == .wait && step.duration > 1.5 && (step.caption ?? "").isEmpty {
                    warnings.append("Static pause > 1.5s without caption at step \(i) (\(step.duration)s).")
                }
            }
        }

        // 4. Duplicate pages or duplicate identical framing
        var visitedPages: Set<String> = [normalizeURL(storyboard.url)]
        var lastFrameKey: String?
        for (i, step) in allSteps.enumerated() {
            if step.action == .navigate, let u = step.url {
                let norm = normalizeURL(u)
                if visitedPages.contains(norm) {
                    warnings.append("Repeated page visit detected: \(u)")
                }
                visitedPages.insert(norm)
            }
            if let sel = step.selector {
                let frameKey = "\(step.action.rawValue)|\(sel)|\(step.focusSelector ?? "")"
                if frameKey == lastFrameKey {
                    warnings.append("Repeated identical framing at step \(i): \(sel)")
                }
                lastFrameKey = frameKey
            } else {
                lastFrameKey = nil
            }
        }

        // 5. Caption length (max 6 words)
        for scene in storyboard.scenes {
            let words = scene.caption.split(whereSeparator: { $0.isWhitespace })
            if words.count > 6 {
                warnings.append("Scene caption exceeds 6 words and will be shortened: '\(scene.caption)'")
            }
        }

        return warnings
    }

    private static func normalizeURL(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
    }
}

/// Builds a >=30s "product_story" storyboard from an exploration report.
/// Enforces:
/// - Language detected from visible text first (`<html lang>` only when inconclusive)
/// - Sentence-case normalization on ALL-CAPS texts while preserving acronyms (ISO, BBVA, etc.)
/// - Navigation uses link text (never numeric KPI headings); fields/selects use label/placeholder/option (never page headings); modals use modal title
/// - `select_option` counts as a form field: 1 form per video, max 3 fields, never the same field across 2 pages
/// - Prioritizes content pages (services, news, statistics) over form-only pages; uses scroll + card hover on content pages without dynamic controls
/// - Distributes chart hovers across distinct charts (donut & bar) with max 2 hovers per chart and no repeated tooltips
/// - Guarantees >= 30s real estimated duration by adding more content pages or interactions (never filler waits)
public enum ProductStoryDirector {
    public static func buildStory(
        from exploration: WebExplorationReport,
        productDescription: String? = nil,
        targetDuration: Double = 36.0,
        zoomScale: Double = 1.5
    ) -> DemoStoryboard {
        let minRealDuration = 30.0
        let clampedDuration = min(max(targetDuration, minRealDuration), 45.0)
        let rootNorm = normalizeURL(exploration.rootUrl)
        let eligiblePages = exploration.pages.filter { page in
            let norm = normalizeURL(page.url)
            if norm == rootNorm { return true }
            return page.hasEmptyMainTable != true
        }
        let eligiblePageNorms = Set(eligiblePages.map { normalizeURL($0.url) })
        let rootPage = eligiblePages.first ?? exploration.pages.first

        let lang = detectLanguage(from: exploration)
        let isSpanish = lang.hasPrefix("es")

        let rawTitle = rootPage?.title ?? (isSpanish ? "Demo de producto" : "Product Demo")
        let brandName = extractBrandName(from: rawTitle, urlString: exploration.rootUrl)
        let domainName = cleanDomain(from: exploration.rootUrl)
        let defaultHook = isSpanish ? "Descubre \(brandName) en acción" : "See \(brandName) in action"
        // Point #1: For cover/hook, use visible above-the-fold heroHeading if present;
        // ignore hidden or below-the-fold headings (heroHeading == "" means no above-fold heading).
        let visibleHeroHeading: String?
        if let hh = rootPage?.heroHeading {
            let trimmed = hh.trimmingCharacters(in: .whitespacesAndNewlines)
            visibleHeroHeading = (!trimmed.isEmpty && !isNumericOnly(trimmed)) ? trimmed : nil
        } else {
            visibleHeroHeading = rootPage?.headings.first(where: { !isNumericOnly($0) })
        }
        let rawHook = productDescription ?? visibleHeroHeading ?? defaultHook
        let hookText = CaptionOverlay.sanitize(
            VirtualClockScript.sentenceCasePreservingAcronyms(rawHook),
            maxWords: 6
        )

        var pagesByURL: [String: ExploredPage] = [:]
        for p in eligiblePages {
            pagesByURL[normalizeURL(p.url)] = p
        }

        var scenes: [DemoScene] = []
        var visitedPages: Set<String> = [rootNorm]
        var usedSelectors: Set<String> = []
        var currentPageURL = rootNorm

        // 1. Hook (0-2.2s)
        scenes.append(DemoScene(
            title: isSpanish ? "Inicio" : "Hook",
            caption: hookText.isEmpty ? defaultHook : hookText,
            steps: [
                DemoStep(
                    action: .wait,
                    caption: hookText.isEmpty ? defaultHook : hookText,
                    duration: 2.2
                )
            ]
        ))

        // Gather all eligible interactions from non-empty pages + topInteractions
        var candidatePool: [ExploredInteraction] = []
        var seenPoolKeys: Set<String> = []
        for item in exploration.topInteractions + eligiblePages.flatMap(\.interactions) {
            let pNorm = normalizeURL(item.pageUrl)
            guard eligiblePageNorms.isEmpty || eligiblePageNorms.contains(pNorm) else { continue }
            guard !shouldSkipInteraction(item, language: lang) else { continue }
            let key = "\(pNorm)|\(item.selector)"
            if seenPoolKeys.insert(key).inserted {
                candidatePool.append(item)
            }
        }
        let sorted = candidatePool.sorted { effectivePriority($0) > effectivePriority($1) }

        var picked: [ExploredInteraction] = []
        var usedTypes: Set<String> = []
        var usedFormKey: String? = nil
        var formFieldsUsed = 0
        var usedFieldKindsInForm: Set<String> = []
        var usedFormFieldSignatures: Set<String> = []
        var modalsUsed = 0
        var chartHoversByGroup: [String: Int] = [:]
        var usedTooltipSignatures: Set<String> = []
        var pickedPages: Set<String> = [rootNorm]

        func isFormControl(_ item: ExploredInteraction) -> Bool {
            item.interactionType == "form_input" || item.interactionType == "select"
        }

        func chartGroupKey(for item: ExploredInteraction) -> String {
            let pNorm = normalizeURL(item.pageUrl)
            let rawGroup = (item.groupKey?.isEmpty == false ? item.groupKey! : (item.resultSelector ?? "chart"))
            return "\(pNorm)|\(rawGroup)"
        }

        func formFieldSignature(for item: ExploredInteraction) -> String {
            let cleanSel = item.selector.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let cleanLbl = VirtualClockScript.sanitizeHumanLabel(item.label, fallback: "").lowercased()
            return "\(cleanSel)|\(cleanLbl)"
        }

        func tooltipSignature(_ item: ExploredInteraction) -> String? {
            guard item.interactionType == "chart_tooltip" || item.interactionType == "tooltip" else { return nil }
            let raw = (item.tooltipText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return raw.isEmpty ? nil : raw
        }

        func canPick(_ item: ExploredInteraction) -> Bool {
            let pNorm = normalizeURL(item.pageUrl)
            let key = "\(pNorm)|\(item.selector)"
            if usedSelectors.contains(key) { return false }

            // Max 1 modal per video
            if item.interactionType == "modal" && modalsUsed >= 1 {
                return false
            }

            // Max 2 hovers per chart & never repeat the same tooltip data
            if item.interactionType == "chart_tooltip" || item.interactionType == "tooltip" {
                let cKey = chartGroupKey(for: item)
                if (chartHoversByGroup[cKey] ?? 0) >= 2 {
                    return false
                }
                if let sig = tooltipSignature(item), usedTooltipSignatures.contains(sig) {
                    return false
                }
            }

            // Point #3: Both `form_input` AND `select` count as form fields:
            // max 1 form per video, max 3 fields total, no duplicate field kind, never the same field across 2 pages.
            if isFormControl(item) {
                guard let resolvedKind = resolvedRecognizedFieldKind(for: item) else { return false }
                let fKey = "\(pNorm)|\(item.formSelector ?? "page-form")"
                let fSig = formFieldSignature(for: item)
                if usedFormFieldSignatures.contains(fSig) || usedFormFieldSignatures.contains(item.selector.lowercased()) {
                    return false
                }
                if let existing = usedFormKey {
                    if existing != fKey || formFieldsUsed >= 3 || usedFieldKindsInForm.contains(resolvedKind) {
                        return false
                    }
                }
            }

            return true
        }

        func recordPicked(_ item: ExploredInteraction) {
            let pNorm = normalizeURL(item.pageUrl)
            picked.append(item)
            pickedPages.insert(pNorm)
            usedTypes.insert(item.interactionType)
            usedSelectors.insert("\(pNorm)|\(item.selector)")

            if item.interactionType == "modal" {
                modalsUsed += 1
            }
            if item.interactionType == "chart_tooltip" || item.interactionType == "tooltip" {
                let cKey = chartGroupKey(for: item)
                chartHoversByGroup[cKey] = (chartHoversByGroup[cKey] ?? 0) + 1
                if let sig = tooltipSignature(item) {
                    usedTooltipSignatures.insert(sig)
                }
            }
            if isFormControl(item), let resolvedKind = resolvedRecognizedFieldKind(for: item) {
                let fKey = "\(pNorm)|\(item.formSelector ?? "page-form")"
                usedFormKey = fKey
                formFieldsUsed += 1
                usedFieldKindsInForm.insert(resolvedKind)
                usedFormFieldSignatures.insert(formFieldSignature(for: item))
                usedFormFieldSignatures.insert(item.selector.lowercased())
            }
        }

        // Helper: Pick chart hovers round-robin across DISTINCT charts (preferring donut + bar + line variety first!)
        func chartGeometryKind(_ item: ExploredInteraction) -> String {
            let s = item.selector.lowercased()
            if s.contains("bar") || s.contains("rect") { return "bar" }
            if s.contains("sector") || s.contains("pie") { return "donut" }
            if s.contains("line") || s.contains("dot") { return "line" }
            if s.contains("path") { return "donut" }
            return "other"
        }

        func pickChartsRoundRobin(from items: [ExploredInteraction], limit: Int) {
            let charts = items.filter { $0.interactionType == "chart_tooltip" }
            guard !charts.isEmpty else { return }
            var added = 0
            var touchedGroups: Set<String> = []
            var touchedKinds: Set<String> = []

            // Round 0: Prioritize one chart of EACH distinct geometry (e.g. 1 donut + 1 bar) first
            for item in charts {
                if added >= limit { break }
                let gKey = chartGroupKey(for: item)
                let kind = chartGeometryKind(item)
                if touchedGroups.contains(gKey) || touchedKinds.contains(kind) { continue }
                if canPick(item) {
                    recordPicked(item)
                    touchedGroups.insert(gKey)
                    touchedKinds.insert(kind)
                    added += 1
                }
            }
            // Round 1: 1 hover per remaining distinct chart group
            for item in charts {
                if added >= limit { break }
                let gKey = chartGroupKey(for: item)
                if touchedGroups.contains(gKey) { continue }
                if canPick(item) {
                    recordPicked(item)
                    touchedGroups.insert(gKey)
                    added += 1
                }
            }
            // Round 2: up to a 2nd hover per distinct chart group if still under limit
            for item in charts {
                if added >= limit { break }
                if canPick(item) {
                    recordPicked(item)
                    added += 1
                }
            }
        }

        let rootCandidates = sorted.filter { normalizeURL($0.pageUrl) == rootNorm }
        let otherCandidates = sorted.filter { normalizeURL($0.pageUrl) != rootNorm }

        // Pass 1: Root page — up to 2 diverse interactions (charts round-robin first if present)
        pickChartsRoundRobin(from: rootCandidates, limit: 2)
        for item in rootCandidates {
            if picked.count >= 2 { break }
            if !canPick(item) { continue }
            if !usedTypes.contains(item.interactionType) || picked.isEmpty {
                recordPicked(item)
            }
        }

        // Point #4: Prioritize content-rich secondary pages (statistics, news, services/business lines) over form-only pages!
        let secondaryPagesSorted = eligiblePages
            .filter { normalizeURL($0.url) != rootNorm }
            .sorted { pageContentScore($0) > pageContentScore($1) }

        // Pass 2: Pick best interactions from prioritized content pages (distributing across distinct charts!)
        for page in secondaryPagesSorted {
            if picked.count >= 6 { break }
            let pNorm = normalizeURL(page.url)
            if pickedPages.contains(pNorm) { continue }
            let pageCands = otherCandidates.filter { normalizeURL($0.pageUrl) == pNorm }
            let pageCharts = pageCands.filter { $0.interactionType == "chart_tooltip" }
            if !pageCharts.isEmpty {
                // Distribute hovers across distinct charts on this page (e.g. donut + bar)
                let distinctChartGroups = Set(pageCharts.map { chartGroupKey(for: $0) }).count
                let chartBudget = min(max(distinctChartGroups, 2), 3, 6 - picked.count)
                pickChartsRoundRobin(from: pageCharts, limit: chartBudget)
            } else if let best = pageCands.first(where: { canPick($0) }) {
                recordPicked(best)
            }
        }

        // Pass 3: Fill additional diverse interactions (including up to 3 fields in the single chosen form, or extra chart hover)
        for item in otherCandidates + rootCandidates {
            if picked.count >= 6 { break }
            if !canPick(item) { continue }
            // Don't jump to a form-only page if we already have rich content pages unless needed
            let pNorm = normalizeURL(item.pageUrl)
            if pagesByURL[pNorm]?.isFormOnlyPage == true && !pickedPages.contains(pNorm) && secondaryPagesSorted.contains(where: { $0.isFormOnlyPage != true && !pickedPages.contains(normalizeURL($0.url)) }) {
                continue
            }
            recordPicked(item)
        }

        // Group picked interactions contiguously by page (root first, then prioritized content pages)
        var pageOrder: [String] = [rootNorm]
        for page in secondaryPagesSorted {
            let pNorm = normalizeURL(page.url)
            if picked.contains(where: { normalizeURL($0.pageUrl) == pNorm }) && !pageOrder.contains(pNorm) {
                pageOrder.append(pNorm)
            }
        }
        for item in picked {
            let pNorm = normalizeURL(item.pageUrl)
            if !pageOrder.contains(pNorm) { pageOrder.append(pNorm) }
        }
        picked.sort { lhs, rhs in
            let li = pageOrder.firstIndex(of: normalizeURL(lhs.pageUrl)) ?? 99
            let ri = pageOrder.firstIndex(of: normalizeURL(rhs.pageUrl)) ?? 99
            if li != ri { return li < ri }
            return effectivePriority(lhs) > effectivePriority(rhs)
        }

        // Collect content-rich pages without dynamic interactions (e.g. "Líneas de negocio", "Noticias")
        // so we visit at least 3 distinct content pages using scroll + card hover (never bare wait!)
        var extraContentPageVisits: [ExploredPage] = []
        for page in secondaryPagesSorted {
            if pageOrder.count >= 3 { break }
            let pNorm = normalizeURL(page.url)
            if pageOrder.contains(pNorm) { continue }
            if page.isFormOnlyPage == true { continue }
            if (page.navLinkSelector ?? "").isEmpty { continue }
            extraContentPageVisits.append(page)
            pageOrder.append(pNorm)
        }

        // Helper to emit steps for a picked interaction
        func buildScene(for item: ExploredInteraction, isStar: Bool) -> DemoScene? {
            var steps: [DemoStep] = []
            let targetNorm = normalizeURL(item.pageUrl)

            if targetNorm != currentPageURL && !visitedPages.contains(targetNorm) {
                let targetPage = pagesByURL[targetNorm]
                let navLabel = realNavigationLabel(targetPage, fallbackURL: item.pageUrl, isSpanish: isSpanish)
                let navCaption = CaptionOverlay.sanitize(
                    isSpanish ? "Explora \(navLabel)" : "Open \(navLabel)",
                    maxWords: 6
                )
                if let linkSel = targetPage?.navLinkSelector, !linkSel.isEmpty {
                    steps.append(DemoStep(
                        action: .click,
                        selector: linkSel,
                        caption: navCaption,
                        zoomScale: 1.0,
                        duration: 1.8
                    ))
                } else {
                    steps.append(DemoStep(
                        action: .navigate,
                        url: item.pageUrl,
                        caption: navCaption,
                        duration: 1.2
                    ))
                }
                visitedPages.insert(targetNorm)
                currentPageURL = targetNorm
            } else if targetNorm != currentPageURL {
                return nil
            }

            let pageRef = pagesByURL[targetNorm]
            let sectionFallback = realInteractionFallbackLabel(item: item, page: pageRef, isSpanish: isSpanish)
            let cleanLabel = VirtualClockScript.sanitizeHumanLabel(item.label, fallback: sectionFallback)

            // Point #3: For chart hovers, use the tooltip data directly (e.g. "2014: 884 contratos")
            // instead of repeating "Métricas: ..."
            let rawCaption: String
            if (item.interactionType == "chart_tooltip" || item.interactionType == "tooltip"),
               let tip = item.tooltipText?.trimmingCharacters(in: .whitespacesAndNewlines),
               !tip.isEmpty {
                rawCaption = VirtualClockScript.formatChartTooltipCaption(
                    tooltipText: tip,
                    fallbackLabel: cleanLabel,
                    isSpanish: isSpanish
                )
            } else if isStar {
                rawCaption = isSpanish ? "Destacado: \(cleanLabel)" : "Highlight: \(cleanLabel)"
            } else {
                rawCaption = benefitCaption(for: item, cleanLabel: cleanLabel, isSpanish: isSpanish)
            }
            let caption = CaptionOverlay.sanitize(rawCaption, maxWords: 6)

            let stepAction: DemoStep.Action
            var textArg: String? = nil
            var valueArg: String? = nil

            switch item.interactionType {
            case "chart_tooltip", "hover", "tooltip", "menu", "hover_card", "hover_button":
                stepAction = .hover
            case "form_input", "search":
                stepAction = .typeText
                textArg = VirtualClockScript.dummyFormValue(
                    fieldKind: item.fieldKind,
                    label: cleanLabel,
                    language: lang
                )
            case "select", "filter":
                stepAction = .selectOption
                valueArg = nil
            default:
                stepAction = .click
            }

            steps.append(DemoStep(
                action: stepAction,
                selector: item.selector,
                focusSelector: item.resultSelector,
                text: textArg,
                value: valueArg,
                caption: caption,
                hold: isStar ? 1.4 : 1.0,
                zoomScale: zoomScale,
                duration: isStar ? 3.8 : 3.2
            ))

            if item.interactionType == "modal" {
                if let closeSel = item.closeSelector, !closeSel.isEmpty {
                    steps.append(DemoStep(
                        action: .click,
                        selector: closeSel,
                        zoomScale: 1.0,
                        duration: 1.0
                    ))
                } else {
                    steps.append(DemoStep(
                        action: .pressKey,
                        key: "Escape",
                        duration: 0.8
                    ))
                }
            }

            let sceneTitle = isStar
                ? (isSpanish ? "Momento clave: \(cleanLabel)" : "Key moment: \(cleanLabel)")
                : cleanLabel

            return DemoScene(title: sceneTitle, caption: caption, steps: steps)
        }

        // Helper to emit a content-page visit using scroll + card hover (NEVER just a bare wait!)
        func buildContentPageVisitScene(for page: ExploredPage) -> DemoScene? {
            let pNorm = normalizeURL(page.url)
            guard !visitedPages.contains(pNorm),
                  let linkSel = page.navLinkSelector, !linkSel.isEmpty else {
                return nil
            }
            let sectionName = realNavigationLabel(page, fallbackURL: page.url, isSpanish: isSpanish)
            let navCap = CaptionOverlay.sanitize(
                isSpanish ? "Explora \(sectionName)" : "Explore \(sectionName)",
                maxWords: 6
            )
            var steps: [DemoStep] = [
                DemoStep(action: .click, selector: linkSel, caption: navCap, zoomScale: 1.0, duration: 1.8)
            ]
            let cards = (page.contentCardSelectors ?? []).prefix(2)
            if !cards.isEmpty {
                for (idx, cardSel) in cards.enumerated() {
                    let hoverCap = CaptionOverlay.sanitize(
                        isSpanish ? "\(sectionName) en detalle" : "Highlights in \(sectionName)",
                        maxWords: 6
                    )
                    steps.append(DemoStep(
                        action: .hover,
                        selector: cardSel,
                        caption: idx == 0 ? navCap : hoverCap,
                        hold: 1.0,
                        zoomScale: 1.35,
                        duration: 3.2
                    ))
                }
            } else {
                let scrollTarget = min(max((page.scrollHeight ?? 1200) * 0.35, 320), 680)
                steps.append(DemoStep(
                    action: .scrollTo,
                    scrollY: scrollTarget,
                    caption: navCap,
                    duration: 2.2
                ))
            }
            visitedPages.insert(pNorm)
            currentPageURL = pNorm
            return DemoScene(title: sectionName, caption: navCap, steps: steps)
        }

        let starSelectorKey: String? = picked.max(by: { effectivePriority($0) < effectivePriority($1) }).map {
            "\(normalizeURL($0.pageUrl))|\($0.selector)"
        }

        for item in picked {
            let itemKey = "\(normalizeURL(item.pageUrl))|\(item.selector)"
            if let scene = buildScene(for: item, isStar: itemKey == starSelectorKey) {
                scenes.append(scene)
            }
        }

        for page in extraContentPageVisits {
            if let scene = buildContentPageVisitScene(for: page) {
                scenes.append(scene)
            }
        }

        // Point #6: Real minimum duration of 30s — if under 30s, add another content page or eligible interaction (NEVER waits!)
        let outroDuration = 2.2
        let closingWaitDuration = 1.5
        while estimatedRealDuration(scenes: scenes, extraDuration: outroDuration + closingWaitDuration) < minRealDuration {
            var addedSomething = false

            // 1. Try adding another unvisited content page (preferring non-form-only pages first)
            if let nextPage = secondaryPagesSorted.first(where: { !visitedPages.contains(normalizeURL($0.url)) && $0.isFormOnlyPage != true && !($0.navLinkSelector ?? "").isEmpty }) {
                let pNorm = normalizeURL(nextPage.url)
                let pageCands = otherCandidates.filter { normalizeURL($0.pageUrl) == pNorm && canPick($0) }
                if let best = pageCands.first {
                    recordPicked(best)
                    if let scene = buildScene(for: best, isStar: false) {
                        scenes.append(scene)
                        addedSomething = true
                    }
                } else if let scene = buildContentPageVisitScene(for: nextPage) {
                    scenes.append(scene)
                    addedSomething = true
                }
            }

            // 2. Otherwise add another eligible interaction on the current page (or any unvisited page)
            if !addedSomething {
                if let moreItem = (sorted.first { normalizeURL($0.pageUrl) == currentPageURL && canPick($0) })
                    ?? (sorted.first { !visitedPages.contains(normalizeURL($0.pageUrl)) && canPick($0) }) {
                    recordPicked(moreItem)
                    if let scene = buildScene(for: moreItem, isStar: false) {
                        scenes.append(scene)
                        addedSomething = true
                    }
                }
            }

            // 3. Otherwise hover an unused content card on the current page (never a bare wait)
            if !addedSomething, let curPage = pagesByURL[currentPageURL], let cards = curPage.contentCardSelectors {
                if let unusedCard = cards.first(where: { !usedSelectors.contains("\(currentPageURL)|\($0)") }) {
                    usedSelectors.insert("\(currentPageURL)|\(unusedCard)")
                    let lbl = realNavigationLabel(curPage, fallbackURL: curPage.url, isSpanish: isSpanish)
                    let cap = CaptionOverlay.sanitize(isSpanish ? "Explora \(lbl)" : "Explore \(lbl)", maxWords: 6)
                    scenes.append(DemoScene(
                        title: lbl,
                        caption: cap,
                        steps: [DemoStep(action: .hover, selector: unusedCard, caption: cap, hold: 1.0, zoomScale: 1.35, duration: 3.2)]
                    ))
                    addedSomething = true
                }
            }

            if !addedSomething { break }
        }

        // Closing CTA scene (real action or clean domain, never "NOSOTROS")
        let siteCTA = buildClosingCTA(
            brandName: brandName,
            domainName: domainName,
            primaryCta: rootPage?.primaryCtaText,
            isSpanish: isSpanish
        )
        let closeCaption = CaptionOverlay.sanitize(siteCTA.caption, maxWords: 6)
        scenes.append(DemoScene(
            title: isSpanish ? "Cierre" : "Closing",
            caption: closeCaption,
            steps: [
                DemoStep(action: .wait, caption: closeCaption, duration: closingWaitDuration)
            ]
        ))

        // Gently scale non-wait durations up toward targetDuration if still below clampedDuration
        let estNow = estimatedRealDuration(scenes: scenes, extraDuration: outroDuration)
        if estNow > 0 && estNow < clampedDuration {
            let factor = min(1.35, clampedDuration / estNow)
            for i in scenes.indices {
                for j in scenes[i].steps.indices {
                    if scenes[i].steps[j].action != .wait {
                        scenes[i].steps[j].duration = (scenes[i].steps[j].duration * factor * 10).rounded() / 10
                    }
                }
            }
        }

        // Ensure the last page stays visible on-screen for at least 2.0s before the outro card
        // (applies to portfolio mode only; removed accidental match in buildStory)
        let outroCard = TitleCardSpec(
            title: brandName,
            subtitle: hookText.isEmpty ? nil : hookText,
            cta: siteCTA.cta,
            duration: outroDuration
        )

        var storyboard = DemoStoryboard(
            title: isSpanish ? "\(brandName) — Historia de producto" : "\(brandName) — Product Story",
            url: exploration.rootUrl,
            productType: rootPage?.pageType ?? "web_app",
            productSummary: hookText,
            scenes: scenes,
            outroCard: outroCard,
            demoStyle: "product_story"
        )
        storyboard.validationWarnings = StoryboardValidator.validate(storyboard)
        return storyboard
    }

    /// Builds a fast, comprehensive `"portfolio"` showcase storyboard (orientative 30–50s):
    /// - No captions (`captionsEnabled = false`, empty scene/step captions)
    /// - Visits ALL pages with content (including `isFormOnlyPage`; skipping only empty-table pages)
    /// - Portada includes color-changing primary button hovers (`hover_button`)
    /// - Shows up to 5 `hover_card` elements per group without zoom (`hold: 0.65`)
    /// - Allows up to 2 modals per video with `hold: 0.55` on close
    /// - Charts (donut + bar) use `hold: 0.9` for tooltip readability
    /// - Long pages scroll to the end with consecutive `scroll_to` steps (~1700px each, 1.1s, max 4 per page)
    /// - Outro card carries a clean <=80-char descriptive phrase (never repeating brand or menu names)
    public static func buildPortfolio(
        from exploration: WebExplorationReport,
        productDescription: String? = nil,
        zoomScale: Double = 1.45
    ) -> DemoStoryboard {
        let openingWait = 1.2
        let cursorMove = 0.5
        let standardHold = 0.65
        let chartHold = 0.9
        let modalCloseHold = 0.55
        let zoomDelay = 0.10
        let zoomIn = 0.45
        let zoomOut = 0.40
        let minPortfolioDuration = 30.0
        let maxPortfolioDuration = 50.0
        let outroDuration = 2.4

        let rootNorm = normalizeURL(exploration.rootUrl)
        let eligiblePages = exploration.pages.filter { page in
            let norm = normalizeURL(page.url)
            if norm == rootNorm { return true }
            return page.hasEmptyMainTable != true
        }
        let rootPage = eligiblePages.first ?? exploration.pages.first
        let lang = detectLanguage(from: exploration)
        let isSpanish = lang.hasPrefix("es")

        let rawTitle = rootPage?.title ?? (isSpanish ? "Proyecto web" : "Web Project")
        let brandName = extractBrandName(from: rawTitle, urlString: exploration.rootUrl)
        let domainName = cleanDomain(from: exploration.rootUrl)
        let projectPhrase = buildProjectPhrase(
            from: exploration,
            eligiblePages: eligiblePages,
            brandName: brandName,
            productDescription: productDescription,
            isSpanish: isSpanish
        )

        var scenes: [DemoScene] = []
        var visitedPages: Set<String> = [rootNorm]
        var usedSelectors: Set<String> = []
        var usedFormKey: String? = nil
        var primaryFormFieldsUsed = 0
        var secondaryFormFieldsByPage: [String: Int] = [:]
        var usedFieldKindsGlobal: Set<String> = []
        var usedFormFieldSignatures: Set<String> = []
        var modalsUsed = 0
        var chartHoversByGroup: [String: Int] = [:]
        var usedTooltipSignatures: Set<String> = []

        // Opening beat on the landing screen (1.2s before first movement, no caption)
        scenes.append(DemoScene(
            title: isSpanish ? "Inicio" : "Opening",
            caption: "",
            steps: [
                DemoStep(action: .wait, caption: nil, duration: openingWait)
            ]
        ))

        func portfolioInteractionRank(_ item: ExploredInteraction) -> Double {
            let bonus: Double
            switch item.interactionType {
            case "chart_tooltip": bonus = 60
            case "hover_button": bonus = 56
            case "hover_card": bonus = (item.groupKey?.hasPrefix("hover_css:") == true) ? 58 : 50
            case "tooltip", "menu": bonus = 48
            case "modal": bonus = 46
            case "form_input", "select": bonus = 40
            case "tab", "accordion": bonus = 30
            default: bonus = 15
            }
            return item.interestScore + bonus
        }

        func chartGroupKey(for item: ExploredInteraction) -> String {
            let pNorm = normalizeURL(item.pageUrl)
            let rawGroup = (item.groupKey?.isEmpty == false ? item.groupKey! : (item.resultSelector ?? "chart"))
            return "\(pNorm)|\(rawGroup)"
        }

        func chartGeometryKind(_ item: ExploredInteraction) -> String {
            let s = item.selector.lowercased()
            if s.contains("bar") || s.contains("rect") { return "bar" }
            if s.contains("sector") || s.contains("pie") { return "donut" }
            if s.contains("line") || s.contains("dot") { return "line" }
            if s.contains("path") { return "donut" }
            return "other"
        }

        func isFormControl(_ item: ExploredInteraction) -> Bool {
            item.interactionType == "form_input" || item.interactionType == "select"
        }

        func canUse(_ item: ExploredInteraction) -> Bool {
            let pNorm = normalizeURL(item.pageUrl)
            let key = "\(pNorm)|\(item.selector)"
            if usedSelectors.contains(key) { return false }
            if shouldSkipInteraction(item, language: lang) { return false }
            // Req 3: Allow up to 2 modals per video in portfolio mode
            if item.interactionType == "modal" && modalsUsed >= 2 { return false }
            if item.interactionType == "chart_tooltip" || item.interactionType == "tooltip" {
                let cKey = chartGroupKey(for: item)
                if (chartHoversByGroup[cKey] ?? 0) >= 2 { return false }
                if let tip = item.tooltipText?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                   !tip.isEmpty, usedTooltipSignatures.contains(tip) {
                    return false
                }
            }
            if isFormControl(item) {
                guard let kind = resolvedRecognizedFieldKind(for: item) else { return false }
                let fKey = "\(pNorm)|\(item.formSelector ?? "page-form")"
                let fSig = "\(item.selector.lowercased())|\(VirtualClockScript.sanitizeHumanLabel(item.label, fallback: "").lowercased())"
                if usedFieldKindsGlobal.contains(kind)
                    || usedFormFieldSignatures.contains(fSig)
                    || usedFormFieldSignatures.contains(item.selector.lowercased()) {
                    return false
                }
                if let existing = usedFormKey {
                    if existing == fKey {
                        if primaryFormFieldsUsed >= 3 { return false }
                    } else {
                        // Req 2: If a form was already used elsewhere, allow at most 1 distinct field on this page
                        if (secondaryFormFieldsByPage[pNorm] ?? 0) >= 1 { return false }
                    }
                }
            }
            return true
        }

        func markUsed(_ item: ExploredInteraction) {
            let pNorm = normalizeURL(item.pageUrl)
            usedSelectors.insert("\(pNorm)|\(item.selector)")
            if item.interactionType == "modal" { modalsUsed += 1 }
            if item.interactionType == "chart_tooltip" || item.interactionType == "tooltip" {
                let cKey = chartGroupKey(for: item)
                chartHoversByGroup[cKey] = (chartHoversByGroup[cKey] ?? 0) + 1
                if let tip = item.tooltipText?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !tip.isEmpty {
                    usedTooltipSignatures.insert(tip)
                }
            }
            if isFormControl(item), let kind = resolvedRecognizedFieldKind(for: item) {
                let fKey = "\(pNorm)|\(item.formSelector ?? "page-form")"
                if usedFormKey == nil || usedFormKey == fKey {
                    usedFormKey = fKey
                    primaryFormFieldsUsed += 1
                } else {
                    secondaryFormFieldsByPage[pNorm] = (secondaryFormFieldsByPage[pNorm] ?? 0) + 1
                }
                usedFieldKindsGlobal.insert(kind)
                usedFormFieldSignatures.insert("\(item.selector.lowercased())|\(VirtualClockScript.sanitizeHumanLabel(item.label, fallback: "").lowercased())")
                usedFormFieldSignatures.insert(item.selector.lowercased())
            }
        }

        func buildStep(for item: ExploredInteraction, page: ExploredPage) -> [DemoStep] {
            let isChart = item.interactionType == "chart_tooltip"
            let isNoZoomHover = (item.interactionType == "hover_card" || item.interactionType == "hover_button")
            let hold = isChart ? chartHold : standardHold
            let stepAction: DemoStep.Action
            var textArg: String? = nil
            var valueArg: String? = nil

            switch item.interactionType {
            case "chart_tooltip", "hover", "tooltip", "menu", "hover_card", "hover_button":
                stepAction = .hover
            case "form_input", "search":
                stepAction = .typeText
                let fallback = realInteractionFallbackLabel(item: item, page: page, isSpanish: isSpanish)
                let cleanLbl = VirtualClockScript.sanitizeHumanLabel(item.label, fallback: fallback)
                textArg = VirtualClockScript.dummyFormValue(fieldKind: item.fieldKind, label: cleanLbl, language: lang)
            case "select", "filter":
                stepAction = .selectOption
                valueArg = nil
            default:
                stepAction = .click
            }

            // Req 5 & 6: hover_card & hover_button run WITHOUT zoom and with hold 0.65
            let stepZoomScale = isNoZoomHover ? 1.0 : zoomScale
            let stepZoomIn = isNoZoomHover ? 0.0 : zoomIn
            let stepZoomOut = isNoZoomHover ? 0.0 : zoomOut
            let stepFocusSelector: String? = isNoZoomHover ? nil : item.resultSelector
            let minDur = cursorMove + zoomDelay + stepZoomIn + hold + stepZoomOut

            var steps: [DemoStep] = [
                DemoStep(
                    action: stepAction,
                    selector: item.selector,
                    focusSelector: stepFocusSelector,
                    text: textArg,
                    value: valueArg,
                    caption: nil,
                    cursorMoveDuration: cursorMove,
                    zoomDelay: zoomDelay,
                    zoomInDuration: stepZoomIn,
                    zoomOutDuration: stepZoomOut,
                    hold: hold,
                    zoomScale: stepZoomScale,
                    duration: (minDur * 20).rounded() / 20
                )
            ]

            // Req 1: Modal close uses hold 0.55 so modal + backdrop finish fading out
            if item.interactionType == "modal" {
                if let closeSel = item.closeSelector, !closeSel.isEmpty {
                    let closeMove = 0.35
                    let closeDelay = 0.05
                    let closeTotal = ((closeMove + closeDelay + modalCloseHold) * 20).rounded() / 20
                    steps.append(DemoStep(
                        action: .click,
                        selector: closeSel,
                        caption: nil,
                        cursorMoveDuration: closeMove,
                        zoomDelay: closeDelay,
                        zoomInDuration: 0.0,
                        zoomOutDuration: 0.0,
                        hold: modalCloseHold,
                        zoomScale: 1.0,
                        duration: closeTotal
                    ))
                } else {
                    steps.append(DemoStep(
                        action: .pressKey,
                        key: "Escape",
                        caption: nil,
                        hold: modalCloseHold,
                        duration: modalCloseHold
                    ))
                }
            }
            return steps
        }

        // Order pages: root first, then ALL content pages (content-rich first, then form pages — NEVER discarded!)
        let secondaryPages = eligiblePages
            .filter { normalizeURL($0.url) != rootNorm }
            .sorted { pageContentScore($0) > pageContentScore($1) }
        let orderedPages: [ExploredPage] = (rootPage.map { [$0] } ?? []) + secondaryPages

        // Keep track of each page's unused pool for optional 30s floor enrichment
        var remainingByPage: [(sceneIdx: Int, page: ExploredPage, pool: [ExploredInteraction])] = []

        for page in orderedPages {
            let pNorm = normalizeURL(page.url)
            let isRoot = (pNorm == rootNorm)
            if !isRoot && visitedPages.contains(pNorm) { continue }

            // Collect interactions for this page from both page.interactions and exploration.topInteractions
            var pagePool: [ExploredInteraction] = []
            var seenLocal: Set<String> = []
            for item in page.interactions + exploration.topInteractions where normalizeURL(item.pageUrl) == pNorm {
                if seenLocal.insert(item.selector).inserted {
                    pagePool.append(item)
                }
            }
            let ranked = pagePool.sorted { portfolioInteractionRank($0) > portfolioInteractionRank($1) }

            var selectedForPage: [ExploredInteraction] = []

            // 1. Portada primary buttons changing color on :hover (Req 6)
            if isRoot {
                let heroBtns = ranked.filter { $0.interactionType == "hover_button" }
                for item in heroBtns.prefix(2) {
                    if canUse(item) {
                        markUsed(item)
                        selectedForPage.append(item)
                    }
                }
            }

            // 2. Charts (cover distinct donut + bar + line geometries, up to 6 chart hovers per page,
            // later sorted strictly top-to-bottom finishing each chart before moving to the next)
            let charts = ranked.filter { $0.interactionType == "chart_tooltip" }
            if !charts.isEmpty {
                var chartAdded = 0
                var touchedGroups: Set<String> = []
                var touchedKinds: Set<String> = []
                for item in charts where chartAdded < 6 {
                    let gKey = chartGroupKey(for: item)
                    let kind = chartGeometryKind(item)
                    if touchedGroups.contains(gKey) || touchedKinds.contains(kind) { continue }
                    if canUse(item) {
                        markUsed(item)
                        selectedForPage.append(item)
                        touchedGroups.insert(gKey)
                        touchedKinds.insert(kind)
                        chartAdded += 1
                    }
                }
                for item in charts where chartAdded < 6 {
                    let gKey = chartGroupKey(for: item)
                    if touchedGroups.contains(gKey) { continue }
                    if canUse(item) {
                        markUsed(item)
                        selectedForPage.append(item)
                        touchedGroups.insert(gKey)
                        chartAdded += 1
                    }
                }
                for item in charts where chartAdded < 6 {
                    if canUse(item) {
                        markUsed(item)
                        selectedForPage.append(item)
                        chartAdded += 1
                    }
                }
            }

            // 3. Modals (Req 3: up to 2 per video)
            let modals = ranked.filter { $0.interactionType == "modal" }
            for item in modals {
                if modalsUsed >= 2 { break }
                if canUse(item) {
                    markUsed(item)
                    selectedForPage.append(item)
                }
            }

            // 4. Hover cards: select best group and show up to 5 per group without zoom (Req 5)
            let hoverCards = pagePool.filter { $0.interactionType == "hover_card" && canUse($0) }
            if !hoverCards.isEmpty {
                var grouped: [String: [ExploredInteraction]] = [:]
                var groupOrder: [String] = []
                for hc in hoverCards {
                    let gKey = (hc.groupKey?.isEmpty == false) ? hc.groupKey! : "default_hover_cards"
                    if grouped[gKey] == nil { groupOrder.append(gKey) }
                    grouped[gKey, default: []].append(hc)
                }
                let bestGroupKey = groupOrder.max { lhs, rhs in
                    let lItems = grouped[lhs] ?? []
                    let rItems = grouped[rhs] ?? []
                    let lCssBonus = lhs.hasPrefix("hover_css:") ? 500.0 : 0.0
                    let rCssBonus = rhs.hasPrefix("hover_css:") ? 500.0 : 0.0
                    let lScore = lCssBonus + Double(min(lItems.count, 5)) * 40.0 + (lItems.first?.interestScore ?? 0)
                    let rScore = rCssBonus + Double(min(rItems.count, 5)) * 40.0 + (rItems.first?.interestScore ?? 0)
                    return lScore < rScore
                }
                if let bestGroupKey, let groupItems = grouped[bestGroupKey] {
                    for item in groupItems.prefix(5) {
                        if canUse(item) {
                            markUsed(item)
                            selectedForPage.append(item)
                        }
                    }
                }
            }

            // 5. Forms (up to 3 distinct fields on first form; max 1 distinct field on subsequent form pages — Req 2)
            let formLimit = (usedFormKey == nil) ? 3 : 1
            var formAddedHere = 0
            for item in ranked where isFormControl(item) {
                if formAddedHere >= formLimit { break }
                if canUse(item) {
                    markUsed(item)
                    selectedForPage.append(item)
                    formAddedHere += 1
                }
            }

            // 6. Other dynamic controls (tabs, accordions, menus, tooltips) up to 2 per page
            var otherAdded = 0
            for item in ranked {
                if otherAdded >= 2 { break }
                if ["chart_tooltip", "hover_button", "hover_card", "modal", "form_input", "select"].contains(item.interactionType) {
                    continue
                }
                if canUse(item) {
                    markUsed(item)
                    selectedForPage.append(item)
                    otherAdded += 1
                }
            }

            // Sort selected interactions on this page in natural top-to-bottom flow:
            // - Hero buttons first
            // - Keep chart groups AND hover_card groups strictly contiguous (finish one chart before moving to the next!)
            // - Order charts and other items strictly top-to-bottom by vertical position
            if selectedForPage.count > 1 {
                func itemGroupID(_ item: ExploredInteraction) -> String? {
                    if item.interactionType == "chart_tooltip" {
                        return "chart:" + chartGroupKey(for: item)
                    }
                    if item.interactionType == "hover_card", let gk = item.groupKey, !gk.isEmpty {
                        return "card:" + gk
                    }
                    return nil
                }

                var groupMinY: [String: Double] = [:]
                var groupFirstOrder: [String: Int] = [:]
                for (idx, item) in selectedForPage.enumerated() {
                    if let gid = itemGroupID(item) {
                        if groupFirstOrder[gid] == nil { groupFirstOrder[gid] = idx }
                        if let y = item.elementY {
                            groupMinY[gid] = min(groupMinY[gid] ?? y, y)
                        }
                    }
                }
                let indexed = selectedForPage.enumerated().map { ($0.offset, $0.element) }
                selectedForPage = indexed.sorted { a, b in
                    let aHero = a.1.interactionType == "hover_button"
                    let bHero = b.1.interactionType == "hover_button"
                    if aHero != bHero { return aHero }

                    let aGid = itemGroupID(a.1)
                    let bGid = itemGroupID(b.1)
                    let ay = (aGid.flatMap { groupMinY[$0] }) ?? a.1.elementY
                    let by = (bGid.flatMap { groupMinY[$0] }) ?? b.1.elementY

                    // Same group stays together in original order
                    if let aGid, let bGid, aGid == bGid {
                        return a.0 < b.0
                    }
                    // Distinct items/groups with known vertical coordinates go strictly top-to-bottom
                    if let ay, let by, abs(ay - by) > 10 {
                        return ay < by
                    }
                    // Tie-break distinct groups by first-seen group index so charts NEVER interleave
                    let aOrder = aGid.flatMap { groupFirstOrder[$0] } ?? a.0
                    let bOrder = bGid.flatMap { groupFirstOrder[$0] } ?? b.0
                    if aOrder != bOrder {
                        return aOrder < bOrder
                    }
                    return a.0 < b.0
                }.map(\.1)
            }

            var pageSteps: [DemoStep] = []
            if !isRoot {
                if let linkSel = page.navLinkSelector, !linkSel.isEmpty {
                    pageSteps.append(DemoStep(
                        action: .click,
                        selector: linkSel,
                        caption: nil,
                        cursorMoveDuration: cursorMove,
                        zoomDelay: 0.05,
                        hold: standardHold,
                        zoomScale: 1.0,
                        duration: 1.3
                    ))
                } else {
                    pageSteps.append(DemoStep(
                        action: .navigate,
                        url: page.url,
                        caption: nil,
                        duration: 0.9
                    ))
                }
                visitedPages.insert(pNorm)
            }

            for item in selectedForPage {
                pageSteps.append(contentsOf: buildStep(for: item, page: page))
            }

            // Req 2 & 4: Hover content cards if no dynamic hovers were found, and scroll long pages to the end
            let scrollHeight = page.scrollHeight ?? 900.0
            let maxScrollY = max(0.0, scrollHeight - 900.0)
            let hasHoverInteraction = selectedForPage.contains { $0.interactionType == "hover_card" || $0.interactionType == "chart_tooltip" }

            if selectedForPage.isEmpty {
                let cards = (page.contentCardSelectors ?? []).prefix(2)
                for cardSel in cards {
                    usedSelectors.insert("\(pNorm)|\(cardSel)")
                    pageSteps.append(DemoStep(
                        action: .hover,
                        selector: cardSel,
                        caption: nil,
                        cursorMoveDuration: cursorMove,
                        zoomDelay: zoomDelay,
                        zoomInDuration: 0.0,
                        zoomOutDuration: 0.0,
                        hold: standardHold,
                        zoomScale: 1.0,
                        duration: 1.25
                    ))
                }
                let scrollSteps = buildLongPageScrollSteps(scrollHeight: scrollHeight, startingY: 0, maxSteps: 4)
                pageSteps.append(contentsOf: scrollSteps)
            } else {
                // On secondary/form pages with no hovers yet, hover up to 1 content card if present
                if !isRoot && !hasHoverInteraction, let firstCard = page.contentCardSelectors?.first, !usedSelectors.contains("\(pNorm)|\(firstCard)") {
                    usedSelectors.insert("\(pNorm)|\(firstCard)")
                    pageSteps.append(DemoStep(
                        action: .hover,
                        selector: firstCard,
                        caption: nil,
                        cursorMoveDuration: cursorMove,
                        zoomDelay: zoomDelay,
                        zoomInDuration: 0.0,
                        zoomOutDuration: 0.0,
                        hold: standardHold,
                        zoomScale: 1.0,
                        duration: 1.25
                    ))
                }
                // Req 4: If page is long and interactions did not already cover the bottom, scroll to the end (max 4 steps)
                let maxSelectedY = selectedForPage.compactMap(\.elementY).max() ?? 0.0
                let shouldScrollRemaining = (page.isFormOnlyPage == true && maxScrollY >= 320)
                    || (maxScrollY >= 1200 && maxSelectedY < maxScrollY - 500)
                if shouldScrollRemaining {
                    let startY = maxSelectedY > 400 ? min(maxSelectedY, maxScrollY * 0.6) : 0.0
                    let scrollSteps = buildLongPageScrollSteps(scrollHeight: scrollHeight, startingY: startY, maxSteps: 4)
                    pageSteps.append(contentsOf: scrollSteps)
                }
            }

            if !pageSteps.isEmpty {
                let pageLabel = realNavigationLabel(page, fallbackURL: page.url, isSpanish: isSpanish)
                let sceneIdx = scenes.count
                scenes.append(DemoScene(title: pageLabel, caption: "", steps: pageSteps))
                remainingByPage.append((sceneIdx, page, ranked))
            }
        }

        // Req 8: Orientative duration 30–50s
        // If under 30s, enrich with remaining real interactions or scrolls (never bare waits)
        if estimatedRealDuration(scenes: scenes, extraDuration: outroDuration) < minPortfolioDuration {
            for entry in remainingByPage {
                if estimatedRealDuration(scenes: scenes, extraDuration: outroDuration) >= minPortfolioDuration { break }
                let pNorm = normalizeURL(entry.page.url)
                for item in entry.pool where canUse(item) {
                    if estimatedRealDuration(scenes: scenes, extraDuration: outroDuration) >= minPortfolioDuration { break }
                    markUsed(item)
                    scenes[entry.sceneIdx].steps.append(contentsOf: buildStep(for: item, page: entry.page))
                }
                if estimatedRealDuration(scenes: scenes, extraDuration: outroDuration) < minPortfolioDuration,
                   let cards = entry.page.contentCardSelectors {
                    for cardSel in cards where !usedSelectors.contains("\(pNorm)|\(cardSel)") {
                        if estimatedRealDuration(scenes: scenes, extraDuration: outroDuration) >= minPortfolioDuration { break }
                        usedSelectors.insert("\(pNorm)|\(cardSel)")
                        scenes[entry.sceneIdx].steps.append(DemoStep(
                            action: .hover,
                            selector: cardSel,
                            caption: nil,
                            cursorMoveDuration: cursorMove,
                            zoomDelay: zoomDelay,
                            zoomInDuration: 0.0,
                            zoomOutDuration: 0.0,
                            hold: standardHold,
                            zoomScale: 1.0,
                            duration: 1.25
                        ))
                    }
                }
            }
        }

        // If over 50s, gently trim excess steps while keeping ALL pages, modals, and the primary hover_card group
        if estimatedRealDuration(scenes: scenes, extraDuration: outroDuration) > maxPortfolioDuration {
            // Pass A: Trim extra scroll_to steps beyond 2 per scene (keeping final end-of-page scroll)
            for idx in scenes.indices.reversed() {
                if estimatedRealDuration(scenes: scenes, extraDuration: outroDuration) <= maxPortfolioDuration { break }
                let scrollIndices = scenes[idx].steps.indices.filter { scenes[idx].steps[$0].action == .scrollTo }
                if scrollIndices.count > 2 {
                    let middleIndices = Array(scrollIndices.dropFirst().dropLast()).reversed()
                    for sIdx in middleIndices {
                        if estimatedRealDuration(scenes: scenes, extraDuration: outroDuration) <= maxPortfolioDuration { break }
                        scenes[idx].steps.remove(at: sIdx)
                    }
                }
            }
            // Pass B: Trim extra non-navigation, non-modal steps on secondary scenes (keeping >= 2 steps per visited scene)
            for idx in scenes.indices.reversed() where idx > 1 {
                if estimatedRealDuration(scenes: scenes, extraDuration: outroDuration) <= maxPortfolioDuration { break }
                while scenes[idx].steps.count > 2
                    && estimatedRealDuration(scenes: scenes, extraDuration: outroDuration) > maxPortfolioDuration {
                    if let removableIdx = scenes[idx].steps.indices.reversed().first(where: { i in
                        let st = scenes[idx].steps[i]
                        return i > 0 && st.action != .navigate && st.action != .pressKey && st.focusSelector == nil
                    }) {
                        scenes[idx].steps.remove(at: removableIdx)
                    } else {
                        break
                    }
                }
            }
        }

        // Ensure the last page stays visible on-screen for at least 2.0s before the outro card
        if let lastIdx = scenes.indices.last, lastIdx > 0 {
            let lastSteps = scenes[lastIdx].steps
            let onPageSteps = lastSteps.enumerated().compactMap { (i, s) -> DemoStep? in
                if i == 0 && (s.action == .navigate || s.action == .click) { return nil }
                return s
            }
            let onPageDuration = estimatedRealDuration(scenes: [DemoScene(title: "", caption: "", steps: onPageSteps)])
            if onPageDuration < 2.0 {
                let needed = ((2.0 - onPageDuration) * 20.0).rounded(.up) / 20.0
                scenes[lastIdx].steps.append(DemoStep(
                    action: .wait,
                    caption: nil,
                    duration: max(needed, 0.5)
                ))
            }
        }

        let outroCard = TitleCardSpec(
            title: brandName,
            subtitle: projectPhrase,
            cta: domainName.isEmpty ? nil : domainName,
            duration: outroDuration
        )

        var storyboard = DemoStoryboard(
            title: isSpanish ? "\(brandName) — Portafolio" : "\(brandName) — Portfolio",
            url: exploration.rootUrl,
            productType: rootPage?.pageType ?? "web_app",
            productSummary: projectPhrase,
            scenes: scenes,
            outroCard: outroCard,
            captionsEnabled: false,
            demoStyle: "portfolio"
        )
        storyboard.validationWarnings = StoryboardValidator.validate(storyboard, allowConsecutiveScrolls: true)
        return storyboard
    }

    /// Generates consecutive `scroll_to` steps (~1700px each, 1.1s, max `maxSteps`) to reach the end of a long page.
    public static func buildLongPageScrollSteps(
        scrollHeight: Double,
        startingY: Double = 0.0,
        viewportHeight: Double = 900.0,
        stepPixels: Double = 1700.0,
        stepDuration: Double = 1.1,
        maxSteps: Int = 4
    ) -> [DemoStep] {
        let maxScrollY = max(0.0, scrollHeight - viewportHeight)
        let clampedStart = min(max(startingY, 0.0), maxScrollY)
        let remaining = maxScrollY - clampedStart
        guard remaining >= 320.0, maxSteps > 0 else { return [] }

        let count = min(maxSteps, max(1, Int(ceil(remaining / max(stepPixels, 400.0)))))
        let increment = remaining / Double(count)
        return (1...count).map { i in
            let targetY = (i == count) ? maxScrollY.rounded() : (clampedStart + increment * Double(i)).rounded()
            return DemoStep(
                action: .scrollTo,
                scrollY: targetY,
                caption: nil,
                duration: stepDuration
            )
        }
    }

    /// Builds a concise, human-readable project description phrase (<= 80 chars) for the portfolio outro card:
    /// - If `productDescription` is passed, returns it verbatim (trimmed).
    /// - Never cuts mid-sentence/mid-phrase, never repeats `brandName`, never uses menu names.
    /// - Falls back to a capability-based description matching what was detected on the site.
    public static func buildProjectPhrase(
        from exploration: WebExplorationReport,
        eligiblePages: [ExploredPage],
        brandName: String,
        productDescription: String?,
        isSpanish: Bool
    ) -> String {
        if let explicit = productDescription?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        let rootPage = eligiblePages.first ?? exploration.pages.first

        // Collect all menu/navigation names so we never emit a menu label as the project description
        var menuNames: Set<String> = [
            "inicio", "home", "nosotros", "about", "about us", "quiénes somos", "quienes somos",
            "servicios", "services", "noticias", "news", "blog", "contacto", "contact", "menú", "menu",
            "estadísticas", "estadisticas", "líneas de negocio", "lineas de negocio", "resuelve tu crédito",
            "resuelve tu credito", "productos", "products", "empresa", "portafolio", "portfolio"
        ]
        for p in exploration.pages {
            if let nav = p.navLinkLabel?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !nav.isEmpty {
                menuNames.insert(nav)
            }
        }

        let danglingEndings: Set<String> = [
            "de", "del", "la", "el", "los", "las", "un", "una", "unos", "unas", "y", "e", "o", "u",
            "en", "con", "sin", "para", "por", "a", "al", "que", "como", "sobre", "entre", "hacia",
            "the", "a", "an", "and", "or", "of", "for", "with", "in", "on", "to", "at", "by", "from"
        ]

        func containsBrand(_ text: String) -> Bool {
            let cleanBrand = brandName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard cleanBrand.count >= 2 else { return false }
            let escaped = NSRegularExpression.escapedPattern(for: cleanBrand)
            return text.range(of: "\\b\(escaped)\\b", options: [.regularExpression, .caseInsensitive]) != nil
        }

        func isMenuLike(_ text: String) -> Bool {
            let low = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if menuNames.contains(low) { return true }
            // Reject multi-item menu lists joined by | or • or commas of menu names
            let pipeCount = text.filter { $0 == "|" || $0 == "•" || $0 == "·" }.count
            if pipeCount >= 2 { return true }
            let commaParts = low.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if commaParts.count >= 2 && commaParts.allSatisfy({ menuNames.contains($0) }) {
                return true
            }
            return false
        }

        func endsWithDanglingWord(_ text: String) -> Bool {
            let words = text
                .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
                .split(whereSeparator: { $0.isWhitespace })
                .map { $0.lowercased() }
            guard let last = words.last else { return true }
            return danglingEndings.contains(last)
        }

        func stripBrandSegment(_ raw: String) -> String {
            for sep in [" | ", " — ", " - ", " · "] {
                if raw.contains(sep) {
                    let parts = raw.components(separatedBy: sep)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty && !containsBrand($0) }
                    if let best = parts.max(by: { $0.count < $1.count }) {
                        return best
                    }
                }
            }
            return raw
        }

        let boilerplateDescriptions: [String] = [
            "astro description",
            "vite app",
            "create next app",
            "generated by create next app",
            "web site created using create-react-app",
            "website created using create-react-app",
            "my site",
            "welcome to astro",
            "react app",
            "vue app",
            "nuxt app"
        ]

        func isTemplateBoilerplate(_ text: String) -> Bool {
            let low = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return boilerplateDescriptions.contains { bp in
                low == bp || low.contains(bp)
            }
        }

        func wordCount(_ text: String) -> Int {
            text.split(whereSeparator: { $0.isWhitespace }).count
        }

        func acceptCompleteCandidate(_ raw: String?) -> String? {
            guard let raw else { return nil }
            let collapsed = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            guard collapsed.count >= 14 else { return nil }

            let withoutBrandSeg = stripBrandSegment(collapsed)
            let normalized = VirtualClockScript.sentenceCasePreservingAcronyms(withoutBrandSeg)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            // Try whole string first, then first complete sentence (never cut mid-sentence!)
            var attempts: [String] = [normalized]
            let sentences = normalized
                .components(separatedBy: CharacterSet(charactersIn: ".!?;"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.count >= 14 }
            if let firstSent = sentences.first, firstSent != normalized {
                attempts.append(firstSent)
            }

            for cand in attempts {
                let trimmedCand = cand.hasSuffix(".") ? String(cand.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines) : cand
                guard trimmedCand.count >= 14 && trimmedCand.count <= 80 else { continue }
                guard wordCount(trimmedCand) >= 4 else { continue }
                guard !isTemplateBoilerplate(trimmedCand) else { continue }
                guard !isNumericOnly(trimmedCand) else { continue }
                guard !containsBrand(trimmedCand) else { continue }
                guard !isMenuLike(trimmedCand) else { continue }
                guard !endsWithDanglingWord(trimmedCand) else { continue }
                return trimmedCand
            }
            return nil
        }

        // 1. <meta name="description"> (only if <= 80 chars complete sentence without repeating brand)
        if let meta = acceptCompleteCandidate(rootPage?.metaDescription) {
            return meta
        }

        // 2. Descriptive part of <title> (e.g. "Administradora y recuperadora de cartera de créditos líder en México")
        if let rawTitle = rootPage?.title {
            for sep in [" | ", " — ", " - ", " · "] {
                if rawTitle.contains(sep) {
                    let parts = rawTitle.components(separatedBy: sep)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty && !containsBrand($0) }
                        .sorted { $0.count > $1.count }
                    for part in parts {
                        if let accepted = acceptCompleteCandidate(part) {
                            return accepted
                        }
                    }
                }
            }
        }

        // 3. Visible hero heading if descriptive, <= 80 chars, and not brand/menu
        if let hero = acceptCompleteCandidate(rootPage?.heroHeading) {
            return hero
        }

        // 4. Fallback derived strictly from detected site capabilities (NEVER menu names or brand repetition)
        let allInteractions = exploration.topInteractions + eligiblePages.flatMap(\.interactions)
        let hasCharts = allInteractions.contains { $0.interactionType == "chart_tooltip" }
        let hasForms = allInteractions.contains { $0.interactionType == "form_input" || $0.interactionType == "select" }
            || eligiblePages.contains { $0.isFormOnlyPage == true }

        if isSpanish {
            if hasCharts {
                return "Plataforma web con gráficas interactivas"
            }
            if hasForms {
                return "Sitio corporativo con servicios y formularios en línea"
            }
            return "Sitio corporativo con servicios y soluciones en línea"
        } else {
            if hasCharts {
                return "Web platform with interactive charts"
            }
            if hasForms {
                return "Corporate website with services and online forms"
            }
            return "Corporate website with services and solutions"
        }
    }

    /// Estimates the actual rendered video duration (matching WebDemoEngine's selector choreography phases).
    public static func estimatedRealDuration(scenes: [DemoScene], extraDuration: Double = 0.0) -> Double {
        var total = extraDuration
        for scene in scenes {
            for step in scene.steps {
                switch step.action {
                case .hover, .click, .typeText, .typeSecret, .selectOption, .drag:
                    let move = step.cursorMoveDuration ?? 0.8
                    let delay = step.zoomDelay ?? 0.15
                    let hold = step.hold ?? 0.8
                    let hasZoom = (step.zoomScale ?? 1.0) > 1.001 || (step.focusSelector != nil && !(step.focusSelector ?? "").isEmpty)
                    let zIn = hasZoom ? (step.zoomInDuration ?? 0.7) : 0.0
                    let zOut = hasZoom ? (step.zoomOutDuration ?? 0.6) : 0.0
                    let minChoreo = hasZoom ? (move + delay + zIn + hold + zOut) : (move + delay + min(hold, step.hold ?? 0.4))
                    total += max(step.duration, minChoreo)
                default:
                    total += max(step.duration, 0.3)
                }
            }
        }
        return total
    }

    private static func pageContentScore(_ page: ExploredPage) -> Int {
        if page.isFormOnlyPage == true { return 10 }
        var score = 40
        let low = "\(page.url) \(page.navLinkLabel ?? "") \(page.title)".lowercased()
        if page.interactions.contains(where: { $0.interactionType == "chart_tooltip" }) { score += 50 }
        if ["estadistic", "stadistic", "noticia", "news", "blog", "linea", "línea", "servicio", "service", "producto", "inmueble"].contains(where: { low.contains($0) }) {
            score += 35
        }
        if !(page.contentCardSelectors ?? []).isEmpty { score += 20 }
        if page.interactions.contains(where: { $0.interactionType != "form_input" && $0.interactionType != "select" }) {
            score += 20
        }
        if ["contacto", "contact", "resuelve", "cotiza", "solicita"].contains(where: { low.contains($0) }) {
            score -= 30
        }
        return score
    }

    private static func isNumericOnly(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || t.range(of: #"^[\d\s.,$%+-]+$"#, options: .regularExpression) != nil
    }

    private static func resolvedRecognizedFieldKind(for item: ExploredInteraction) -> String? {
        if item.interactionType == "select" {
            if let fk = item.fieldKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !fk.isEmpty {
                return fk
            }
            return "select:\(item.selector.lowercased())"
        }
        if let fk = item.fieldKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !fk.isEmpty, fk != "text",
           VirtualClockScript.dummyFormValue(fieldKind: fk) != nil {
            return fk
        }
        return VirtualClockScript.inferFieldKind(label: item.label)
    }

    private static func shouldSkipInteraction(_ item: ExploredInteraction, language: String) -> Bool {
        let selLow = item.selector.lowercased()
        let lblLow = item.label.lowercased()
        let resLow = (item.resultSelector ?? "").lowercased()
        let combined = "\(selLow) \(lblLow) \(resLow)"

        if combined.contains("iframe")
            || combined.contains("recaptcha")
            || combined.contains("g-recaptcha")
            || combined.contains("hcaptcha")
            || combined.contains("turnstile")
            || combined.contains("captcha") {
            return true
        }
        if lblLow.contains("(0)")
            || lblLow.range(of: #"\(\s*0\s*\)"#, options: .regularExpression) != nil
            || lblLow.contains("sin datos")
            || lblLow.contains("no data")
            || lblLow.contains("0 resultados")
            || lblLow.contains("0 results") {
            return true
        }
        if item.interactionType == "search" && (item.whatChanged.contains("empty") || item.visualChangeSize < 0.01) {
            return true
        }
        if item.interactionType == "form_input" {
            if resolvedRecognizedFieldKind(for: item) == nil {
                return true
            }
            if VirtualClockScript.dummyFormValue(fieldKind: item.fieldKind, label: item.label, language: language) == nil {
                return true
            }
        }
        return false
    }

    private static func effectivePriority(_ item: ExploredInteraction) -> Double {
        let selLow = item.selector.lowercased()
        let isChartTooltip = item.interactionType == "chart_tooltip"
            || selLow.contains("recharts-sector")
            || selLow.contains("recharts-bar-rectangle")
            || item.whatChanged.lowercased().contains("tooltip")
        return item.interestScore + (isChartTooltip ? 25.0 : 0.0)
    }

    private static func detectLanguage(from exploration: WebExplorationReport) -> String {
        let visibleParts = exploration.pages.flatMap { page in
            [page.title, page.primaryCtaText ?? "", page.navLinkLabel ?? ""] + page.headings
        } + exploration.topInteractions.map(\.label)
        let visibleText = visibleParts.joined(separator: " ")
        let htmlLang = exploration.language ?? exploration.pages.first?.language
        return VirtualClockScript.detectLanguage(visibleText: visibleText, htmlLang: htmlLang)
    }

    public static func extractBrandName(from rawTitle: String, urlString: String) -> String {
        let separators = [" | ", " — ", " - ", " · ", " : "]
        for sep in separators {
            if rawTitle.contains(sep) {
                let parts = rawTitle
                    .components(separatedBy: sep)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { $0.count >= 2 && $0.count <= 28 }
                if let best = parts.min(by: { $0.count < $1.count }) {
                    return VirtualClockScript.sentenceCasePreservingAcronyms(best)
                }
            }
        }
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed.count <= 28 {
            return VirtualClockScript.sentenceCasePreservingAcronyms(trimmed)
        }
        let domain = cleanDomain(from: urlString)
        if let firstLabel = domain.split(separator: ".").first, !firstLabel.isEmpty {
            let s = String(firstLabel)
            return s.prefix(1).uppercased() + s.dropFirst()
        }
        return CaptionOverlay.sanitize(VirtualClockScript.sentenceCasePreservingAcronyms(trimmed), maxWords: 4)
    }

    private static func cleanDomain(from urlString: String) -> String {
        guard let host = URL(string: urlString)?.host?.lowercased(), !host.isEmpty else {
            return ""
        }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Point #2: Navigation ALWAYS prefers the clicked link text (`navLinkLabel`) in sentence case,
    /// NEVER a numeric KPI heading like "4355".
    private static func realNavigationLabel(_ page: ExploredPage?, fallbackURL: String, isSpanish: Bool) -> String {
        if let linkLbl = page?.navLinkLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
           !linkLbl.isEmpty, !isNumericOnly(linkLbl) {
            let clean = VirtualClockScript.sanitizeHumanLabel(linkLbl, fallback: "")
            if !clean.isEmpty { return CaptionOverlay.sanitize(clean, maxWords: 4) }
        }
        if let heading = page?.headings.first(where: { !isNumericOnly($0) })?.trimmingCharacters(in: .whitespacesAndNewlines),
           !heading.isEmpty {
            let clean = VirtualClockScript.sanitizeHumanLabel(heading, fallback: "")
            if !clean.isEmpty { return CaptionOverlay.sanitize(clean, maxWords: 4) }
        }
        if let url = URL(string: fallbackURL) {
            let seg = url.pathComponents.last(where: { $0 != "/" && !$0.isEmpty }) ?? ""
            let readable = seg
                .replacingOccurrences(of: ".html", with: "")
                .replacingOccurrences(of: ".php", with: "")
                .replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(of: "_", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !readable.isEmpty && !isNumericOnly(readable) {
                return readable.prefix(1).uppercased() + readable.dropFirst()
            }
        }
        if let title = page?.title, !title.isEmpty {
            let short = extractBrandName(from: title, urlString: fallbackURL)
            if !short.isEmpty { return short }
        }
        let domain = cleanDomain(from: fallbackURL)
        return domain.isEmpty ? (isSpanish ? "Inicio" : "Home") : domain
    }

    /// Point #2: Form inputs/selects NEVER fall back to the page heading.
    private static func realInteractionFallbackLabel(item: ExploredInteraction, page: ExploredPage?, isSpanish: Bool) -> String {
        if item.interactionType == "form_input" || item.interactionType == "select" {
            if let fk = item.fieldKind {
                switch fk {
                case "bank": return isSpanish ? "Banco" : "Bank"
                case "account_number": return isSpanish ? "Número de crédito" : "Account number"
                case "state": return isSpanish ? "Estado" : "State"
                case "email": return isSpanish ? "Correo" : "Email"
                case "phone": return isSpanish ? "Teléfono" : "Phone"
                case "number": return isSpanish ? "Cantidad" : "Number"
                case "city": return isSpanish ? "Ciudad" : "City"
                case "message": return isSpanish ? "Mensaje" : "Message"
                case "name": return isSpanish ? "Nombre" : "Name"
                case "search": return isSpanish ? "Buscador" : "Search"
                default: break
                }
            }
            return item.interactionType == "select"
                ? (isSpanish ? "Opción" : "Option")
                : (isSpanish ? "Campo" : "Field")
        }
        if let sec = item.sectionHeading, !sec.isEmpty, !isNumericOnly(sec) {
            let clean = VirtualClockScript.sanitizeHumanLabel(sec, fallback: "")
            if !clean.isEmpty { return CaptionOverlay.sanitize(clean, maxWords: 4) }
        }
        let pageTitle = realNavigationLabel(page, fallbackURL: item.pageUrl, isSpanish: isSpanish)
        if !pageTitle.isEmpty { return pageTitle }
        switch item.interactionType {
        case "chart_tooltip": return isSpanish ? "Estadísticas" : "Metrics"
        case "modal": return isSpanish ? "Información" : "Overview"
        default: return isSpanish ? "Contenido" : "Overview"
        }
    }

    public static func isValidActionCTA(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 && trimmed.count <= 40 else { return false }
        let low = trimmed.lowercased()
        let navBanned: Set<String> = [
            "nosotros", "inicio", "home", "about", "about us", "quiénes somos", "quienes somos",
            "servicios", "services", "noticias", "news", "blog", "estadísticas", "estadisticas",
            "productos", "products", "empresa", "menú", "menu", "contacto", "contact", "faq"
        ]
        if navBanned.contains(low) { return false }
        let actionKeywords = [
            "solicitar", "cotizar", "cotización", "cotizacion", "contáctanos", "contactanos",
            "contactar", "comenzar", "empezar", "probar", "agendar", "regístrate", "registrate",
            "descubrir", "explorar", "conoce", "ver", "iniciar",
            "start", "try", "book", "request", "contact us", "get started", "schedule",
            "demo", "sign up", "free trial", "learn more", "explore", "discover"
        ]
        return actionKeywords.contains(where: { low.contains($0) })
    }

    private static func buildClosingCTA(
        brandName: String,
        domainName: String,
        primaryCta: String?,
        isSpanish: Bool
    ) -> (caption: String, cta: String) {
        if let rawCta = primaryCta?.trimmingCharacters(in: .whitespacesAndNewlines),
           isValidActionCTA(rawCta) {
            let formatted = VirtualClockScript.sentenceCasePreservingAcronyms(rawCta)
            let caption = isSpanish ? "\(formatted) en \(brandName)" : "\(formatted) with \(brandName)"
            return (caption, formatted)
        }
        if !domainName.isEmpty {
            return isSpanish ? ("Visita \(domainName)", domainName) : ("Visit \(domainName)", domainName)
        }
        return isSpanish
            ? ("Conoce más en \(brandName)", "Conoce \(brandName)")
            : ("Explore \(brandName) today", "Explore \(brandName)")
    }

    private static func benefitCaption(for item: ExploredInteraction, cleanLabel: String, isSpanish: Bool) -> String {
        if isSpanish {
            switch item.interactionType {
            case "chart_tooltip": return "Métricas: \(cleanLabel)"
            case "tab": return "Cambia a \(cleanLabel)"
            case "modal": return "Consulta \(cleanLabel)"
            case "accordion": return "Despliega \(cleanLabel)"
            case "menu": return "Abre \(cleanLabel)"
            case "hover_card": return "Destaca \(cleanLabel)"
            case "tooltip": return "Datos de \(cleanLabel)"
            case "form_input", "search": return "Completa \(cleanLabel)"
            case "select", "filter": return "Elige \(cleanLabel)"
            default: return "Explora \(cleanLabel)"
            }
        } else {
            switch item.interactionType {
            case "chart_tooltip": return "Metrics: \(cleanLabel)"
            case "tab": return "Switch to \(cleanLabel)"
            case "modal": return "View \(cleanLabel)"
            case "accordion": return "Expand \(cleanLabel)"
            case "menu": return "Open \(cleanLabel)"
            case "hover_card": return "Highlight \(cleanLabel)"
            case "tooltip": return "Insights: \(cleanLabel)"
            case "form_input", "search": return "Enter \(cleanLabel)"
            case "select", "filter": return "Select \(cleanLabel)"
            default: return "Explore \(cleanLabel)"
            }
        }
    }

    private static func normalizeURL(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
    }
}
