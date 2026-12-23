import Foundation
import Action123Core

/// Validates storyboards against Phase 3 cinematic rules before rendering.
public enum StoryboardValidator {
    private static let interactiveActions: Set<DemoStep.Action> = [
        .hover, .click, .typeText, .typeSecret, .selectOption, .pressKey, .drag
    ]

    public static func validate(_ storyboard: DemoStoryboard) -> [String] {
        var warnings: [String] = []
        let allSteps = storyboard.scenes.flatMap(\.steps)
        guard !allSteps.isEmpty else {
            return ["Storyboard has no steps."]
        }

        // 1. Check interactive percentage (>= 50%)
        let interactiveCount = allSteps.filter { interactiveActions.contains($0.action) }.count
        let interactiveRatio = Double(interactiveCount) / Double(allSteps.count)
        if allSteps.count >= 4 && interactiveRatio < 0.5 {
            warnings.append(String(format: "Only %.0f%% of steps are interactive (target >= 50%%).", interactiveRatio * 100))
        }

        // 2. Never two scroll_to steps in a row
        for i in 0..<(allSteps.count - 1) {
            if allSteps[i].action == .scrollTo && allSteps[i + 1].action == .scrollTo {
                warnings.append("Two consecutive scroll_to steps detected at index \(i) and \(i + 1).")
            }
        }

        // 3. No static wait > 1.5s without caption
        for (i, step) in allSteps.enumerated() {
            if step.action == .wait && step.duration > 1.5 && (step.caption ?? "").isEmpty {
                warnings.append("Static pause > 1.5s without caption at step \(i) (\(step.duration)s).")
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

        // Helper: Pick chart hovers round-robin across DISTINCT charts (preferring donut + bar variety first!)
        func chartGeometryKind(_ item: ExploredInteraction) -> String {
            let s = item.selector.lowercased()
            if s.contains("bar") || s.contains("rect") { return "bar" }
            if s.contains("sector") || s.contains("pie") || s.contains("path") { return "donut" }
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
            case "chart_tooltip", "hover", "tooltip", "menu", "hover_card":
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
            outroCard: outroCard
        )
        storyboard.validationWarnings = StoryboardValidator.validate(storyboard)
        return storyboard
    }

    /// Builds a fast, comprehensive `"portfolio"` showcase storyboard:
    /// - No captions (`captionsEnabled = false`, empty scene/step captions)
    /// - Visits ALL content pages (skipping empty-table pages)
    /// - Prioritizes hovers, charts (donut + bar), modals, and forms
    /// - Crisp portfolio pacing: cursor 0.5s; hold 0.65s (0.9s on charts for tooltip readability); modal close 0.55s
    /// - Outro card with a descriptive phrase summarizing the project
    public static func buildPortfolio(
        from exploration: WebExplorationReport,
        productDescription: String? = nil,
        zoomScale: Double = 1.45
    ) -> DemoStoryboard {
        let cursorMove = 0.5
        let standardHold = 0.65
        let chartHold = 0.9
        let modalCloseDuration = 0.55
        let zoomDelay = 0.10
        let zoomIn = 0.45
        let zoomOut = 0.40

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
        var formFieldsUsed = 0
        var usedFieldKindsInForm: Set<String> = []
        var usedFormFieldSignatures: Set<String> = []
        var modalsUsed = 0
        var chartHoversByGroup: [String: Int] = [:]
        var usedTooltipSignatures: Set<String> = []

        // Brief opening beat on the landing screen (0.65s, no caption)
        scenes.append(DemoScene(
            title: isSpanish ? "Inicio" : "Opening",
            caption: "",
            steps: [
                DemoStep(action: .wait, caption: nil, duration: standardHold)
            ]
        ))

        func portfolioInteractionRank(_ item: ExploredInteraction) -> Double {
            let bonus: Double
            switch item.interactionType {
            case "chart_tooltip": bonus = 60
            case "hover_card", "tooltip", "menu": bonus = 52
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
            if s.contains("sector") || s.contains("pie") || s.contains("path") { return "donut" }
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
            if item.interactionType == "modal" && modalsUsed >= 1 { return false }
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
                if usedFormFieldSignatures.contains(fSig) || usedFormFieldSignatures.contains(item.selector.lowercased()) {
                    return false
                }
                if let existing = usedFormKey {
                    if existing != fKey || formFieldsUsed >= 3 || usedFieldKindsInForm.contains(kind) {
                        return false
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
                usedFormKey = "\(pNorm)|\(item.formSelector ?? "page-form")"
                formFieldsUsed += 1
                usedFieldKindsInForm.insert(kind)
                usedFormFieldSignatures.insert("\(item.selector.lowercased())|\(VirtualClockScript.sanitizeHumanLabel(item.label, fallback: "").lowercased())")
                usedFormFieldSignatures.insert(item.selector.lowercased())
            }
        }

        func buildStep(for item: ExploredInteraction, page: ExploredPage) -> [DemoStep] {
            let isChart = item.interactionType == "chart_tooltip"
            let hold = isChart ? chartHold : standardHold
            let stepAction: DemoStep.Action
            var textArg: String? = nil
            var valueArg: String? = nil

            switch item.interactionType {
            case "chart_tooltip", "hover", "tooltip", "menu", "hover_card":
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

            let minDur = cursorMove + zoomDelay + zoomIn + hold + zoomOut
            var steps: [DemoStep] = [
                DemoStep(
                    action: stepAction,
                    selector: item.selector,
                    focusSelector: item.resultSelector,
                    text: textArg,
                    value: valueArg,
                    caption: nil,
                    cursorMoveDuration: cursorMove,
                    zoomDelay: zoomDelay,
                    zoomInDuration: zoomIn,
                    zoomOutDuration: zoomOut,
                    hold: hold,
                    zoomScale: zoomScale,
                    duration: (minDur * 20).rounded() / 20
                )
            ]

            if item.interactionType == "modal" {
                if let closeSel = item.closeSelector, !closeSel.isEmpty {
                    steps.append(DemoStep(
                        action: .click,
                        selector: closeSel,
                        caption: nil,
                        cursorMoveDuration: 0.35,
                        zoomDelay: 0.05,
                        zoomInDuration: 0.0,
                        zoomOutDuration: 0.0,
                        hold: 0.15,
                        zoomScale: 1.0,
                        duration: modalCloseDuration
                    ))
                } else {
                    steps.append(DemoStep(
                        action: .pressKey,
                        key: "Escape",
                        caption: nil,
                        duration: modalCloseDuration
                    ))
                }
            }
            return steps
        }

        // Order pages: root first, then ALL content pages (content-rich before form-only)
        let secondaryPages = eligiblePages
            .filter { normalizeURL($0.url) != rootNorm }
            .sorted { pageContentScore($0) > pageContentScore($1) }
        let orderedPages: [ExploredPage] = (rootPage.map { [$0] } ?? []) + secondaryPages

        for page in orderedPages {
            let pNorm = normalizeURL(page.url)
            let isRoot = (pNorm == rootNorm)
            if !isRoot && visitedPages.contains(pNorm) { continue }

            // Skip form-only secondary pages if we already showcased a form elsewhere
            if !isRoot && page.isFormOnlyPage == true && usedFormKey != nil {
                continue
            }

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

            // 1. Charts first (round-robin across donut + bar geometries, up to 4 chart hovers per page)
            let charts = ranked.filter { $0.interactionType == "chart_tooltip" }
            if !charts.isEmpty {
                var touchedGroups: Set<String> = []
                var touchedKinds: Set<String> = []
                for item in charts where selectedForPage.count < 4 {
                    let gKey = chartGroupKey(for: item)
                    let kind = chartGeometryKind(item)
                    if touchedGroups.contains(gKey) || touchedKinds.contains(kind) { continue }
                    if canUse(item) {
                        markUsed(item)
                        selectedForPage.append(item)
                        touchedGroups.insert(gKey)
                        touchedKinds.insert(kind)
                    }
                }
                for item in charts where selectedForPage.count < 4 {
                    let gKey = chartGroupKey(for: item)
                    if touchedGroups.contains(gKey) { continue }
                    if canUse(item) {
                        markUsed(item)
                        selectedForPage.append(item)
                        touchedGroups.insert(gKey)
                    }
                }
                for item in charts where selectedForPage.count < 4 {
                    if canUse(item) {
                        markUsed(item)
                        selectedForPage.append(item)
                    }
                }
            }

            // 2. Prioritized hovers, modal (max 1), form (max 3 fields), and tabs/accordions
            let pageLimit = isRoot ? 4 : 3
            for item in ranked {
                if selectedForPage.count >= pageLimit { break }
                if item.interactionType == "chart_tooltip" { continue }
                if canUse(item) {
                    markUsed(item)
                    selectedForPage.append(item)
                }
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

            // For content pages without dynamic interactions, hover their cards or smooth-scroll (fast)
            if selectedForPage.isEmpty {
                let cards = (page.contentCardSelectors ?? []).prefix(2)
                if !cards.isEmpty {
                    for cardSel in cards {
                        pageSteps.append(DemoStep(
                            action: .hover,
                            selector: cardSel,
                            caption: nil,
                            cursorMoveDuration: cursorMove,
                            zoomDelay: zoomDelay,
                            zoomInDuration: zoomIn,
                            zoomOutDuration: zoomOut,
                            hold: standardHold,
                            zoomScale: 1.35,
                            duration: 2.1
                        ))
                    }
                } else if !isRoot || (page.scrollHeight ?? 0) > 1000 {
                    let scrollTarget = min(max((page.scrollHeight ?? 1200) * 0.38, 320), 680)
                    pageSteps.append(DemoStep(
                        action: .scrollTo,
                        scrollY: scrollTarget,
                        caption: nil,
                        duration: 1.4
                    ))
                }
            }

            if !pageSteps.isEmpty {
                let pageLabel = realNavigationLabel(page, fallbackURL: page.url, isSpanish: isSpanish)
                scenes.append(DemoScene(title: pageLabel, caption: "", steps: pageSteps))
            }
        }

        let outroCard = TitleCardSpec(
            title: brandName,
            subtitle: projectPhrase,
            cta: domainName.isEmpty ? nil : domainName,
            duration: 2.4
        )

        var storyboard = DemoStoryboard(
            title: isSpanish ? "\(brandName) — Portafolio" : "\(brandName) — Portfolio",
            url: exploration.rootUrl,
            productType: rootPage?.pageType ?? "web_app",
            productSummary: projectPhrase,
            scenes: scenes,
            outroCard: outroCard,
            captionsEnabled: false
        )
        storyboard.validationWarnings = StoryboardValidator.validate(storyboard)
        return storyboard
    }

    /// Builds a concise, human-readable project description phrase for the portfolio outro card.
    public static func buildProjectPhrase(
        from exploration: WebExplorationReport,
        eligiblePages: [ExploredPage],
        brandName: String,
        productDescription: String?,
        isSpanish: Bool
    ) -> String {
        if let explicit = productDescription?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return VirtualClockScript.sentenceCasePreservingAcronyms(explicit)
        }
        let rootPage = eligiblePages.first ?? exploration.pages.first

        // 1. Prefer <meta name="description"> when present and meaningful
        if let meta = rootPage?.metaDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
           meta.count >= 18 {
            let firstSentence = meta.split(separator: ".").first.map(String.init) ?? meta
            let clean = VirtualClockScript.sentenceCasePreservingAcronyms(firstSentence)
            if clean.count >= 14 {
                return clean.count > 110 ? CaptionOverlay.sanitize(clean, maxWords: 14) : clean
            }
        }

        // 2. Prefer descriptive part of <title> (e.g. "Administradora y recuperadora de cartera... | Secorse")
        if let rawTitle = rootPage?.title {
            for sep in [" | ", " — ", " - ", " · "] {
                if rawTitle.contains(sep) {
                    let parts = rawTitle.components(separatedBy: sep)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { $0.caseInsensitiveCompare(brandName) != .orderedSame && $0.count >= 16 }
                    if let descPart = parts.max(by: { $0.count < $1.count }) {
                        let clean = VirtualClockScript.sentenceCasePreservingAcronyms(descPart)
                        return clean.count > 110 ? CaptionOverlay.sanitize(clean, maxWords: 14) : clean
                    }
                }
            }
        }

        // 3. Prefer visible hero heading if descriptive
        if let hero = rootPage?.heroHeading?.trimmingCharacters(in: .whitespacesAndNewlines),
           hero.count >= 14, !isNumericOnly(hero) {
            return VirtualClockScript.sentenceCasePreservingAcronyms(hero)
        }

        // 4. Synthesize from real content page titles (e.g. "Plataforma de estadísticas, noticias y gestión")
        let sectionNames = eligiblePages
            .dropFirst()
            .filter { $0.isFormOnlyPage != true }
            .map { realNavigationLabel($0, fallbackURL: $0.url, isSpanish: isSpanish).lowercased() }
            .filter { !$0.isEmpty && $0 != brandName.lowercased() }
            .prefix(3)
        if !sectionNames.isEmpty {
            let joined = sectionNames.joined(separator: ", ")
            return isSpanish
                ? "Plataforma web de \(joined)"
                : "Web platform for \(joined)"
        }

        return isSpanish ? "Plataforma digital \(brandName)" : "\(brandName) web platform"
    }

    /// Estimates the actual rendered video duration (matching WebDemoEngine's selector choreography phases).
    public static func estimatedRealDuration(scenes: [DemoScene], extraDuration: Double = 0.0) -> Double {
        var total = extraDuration
        for scene in scenes {
            for step in scene.steps {
                switch step.action {
                case .hover, .click, .typeText, .typeSecret, .selectOption, .drag:
                    let hasZoom = (step.zoomScale ?? 1.0) > 1.001 || (step.focusSelector != nil && !(step.focusSelector ?? "").isEmpty)
                    let minChoreo = hasZoom ? (0.8 + 0.15 + 0.7 + (step.hold ?? 0.8) + 0.6) : (0.8 + 0.15 + 0.4)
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
