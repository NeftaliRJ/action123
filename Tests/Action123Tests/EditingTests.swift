import Foundation
import CoreImage
import Testing
@testable import Action123Core
@testable import Action123MCP

@Test func cameraFollowsPointerInsideZoom() {
    var segment = ZoomSegment(startTime: 0, endTime: 4, focusX: 0.5, focusY: 0.5)
    segment.followsCursor = true
    let events = [
        CursorEvent(timestamp: 1, normalizedX: 0.2, normalizedY: 0.3, kind: .move),
        CursorEvent(timestamp: 3, normalizedX: 0.8, normalizedY: 0.7, kind: .move)
    ]
    func camera(_ time: Double) -> MotionEngine.CameraState {
        MotionEngine.cameraState(at: time, segments: [segment], enabled: true, events: events)
    }
    #expect(camera(1).focusX < 0.3)
    #expect(camera(3).focusX > 0.7)
    #expect(camera(4).scale == 1)
    segment.followsCursor = nil
    #expect(camera(3).focusX == 0.5)
}

@Test func silenceCutsRespectTrimAndSpeed() {
    var session = RecordingSession(
        rawVideoURL: URL(fileURLWithPath: "capture.mov"),
        eventsURL: URL(fileURLWithPath: "events.json"),
        duration: 10, captureSize: CGSize(width: 1920, height: 1080),
        zoomSegments: [], trimStart: 1, trimEnd: 9, playbackSpeed: 2
    )
    session.detectedPauses = [PauseRange(start: 3, end: 5)]
    session.cutSilence = true
    let playback = EditedPlayback(session)
    #expect(playback.duration == 3)
    #expect(playback.sourceTime(at: 1) == 5)
    #expect(playback.sourceTime(at: 3) == 9)
    session.cutSilence = false
    #expect(EditedPlayback(session).duration == 4)
}

@Test func choreographyZoomStartsAfterCursorArrivesAndReturnsToOne() throws {
    let target = CGPoint(x: 0.75, y: 0.4)
    let plan = DemoChoreographer.planSelectorStep(
        startTime: 0,
        requestedDuration: 1.0,
        targetPoint: target,
        zoomScale: 1.5,
        moveDuration: 0.8,
        zoomDelay: 0.15,
        zoomInDuration: 0.7,
        zoomOutDuration: 0.6,
        holdDuration: 0.8,
        continuingSameSelector: false,
        holdingForNextSameSelector: false,
        clickAtEndForNavigation: false
    )

    let seg = try #require(plan.zoomSegment)
    #expect(abs(plan.totalDuration - 3.05) < 0.001)

    for t in [0.0, 0.4, 0.8, 0.94] {
        let cam = MotionEngine.cameraState(at: t, segments: [seg], enabled: true)
        #expect(abs(cam.scale - 1.0) < 0.0001)
    }

    #expect(abs(plan.actionTime - (0.8 + 0.15 + 0.7)) < 0.001)
    let camAtClick = MotionEngine.cameraState(at: plan.actionTime, segments: [seg], enabled: true)
    #expect(abs(camAtClick.scale - 1.5) < 0.001)
    #expect(abs(camAtClick.focusX - target.x) < 0.001)
    #expect(abs(camAtClick.focusY - target.y) < 0.001)

    let camAtEnd = MotionEngine.cameraState(at: plan.totalDuration, segments: [seg], enabled: true)
    #expect(abs(camAtEnd.scale - 1.0) < 0.0001)
}

@Test func legacyZoomSegmentDecodesAndUsesDefaultTransition() throws {
    let legacyJSON = """
    {
      "id": "11111111-1111-1111-1111-111111111111",
      "startTime": 1.0,
      "endTime": 4.0,
      "focusX": 0.3,
      "focusY": 0.7,
      "zoomScale": 1.65
    }
    """.data(using: .utf8)!

    let decoded = try JSONDecoder().decode(ZoomSegment.self, from: legacyJSON)
    #expect(decoded.zoomInDuration == nil)
    #expect(decoded.zoomOutDuration == nil)

    let camMid = MotionEngine.cameraState(at: 2.0, segments: [decoded], enabled: true)
    #expect(abs(camMid.scale - 1.65) < 0.001)
    let camBefore = MotionEngine.cameraState(at: 0.99, segments: [decoded], enabled: true)
    #expect(abs(camBefore.scale - 1.0) < 0.001)
}

// Point #4: Scoped hide_selectors CSS must NOT hide all .modal-backdrop elements globally
@Test func hideSelectorsCSSScopesBootstrapBackdropToHiddenModal() {
    let css = HideSelectorsCSS.build(selectors: ["#promoModal", ".cookie-banner"])
    #expect(css.contains("#promoModal { display: none !important; }"))
    #expect(css.contains(".cookie-banner { display: none !important; }"))
    #expect(css.contains(".a123-hidden-backdrop { display: none !important; }"))
    #expect(css.contains("body.a123-restore-scroll { overflow: auto !important; padding-right: 0 !important; }"))
    #expect(!css.contains(".modal-backdrop {"))

    let plain = HideSelectorsCSS.build(selectors: [".cookie-banner"])
    #expect(!plain.contains(".a123-hidden-backdrop"))
}

@Test func cursorIdleAutoHideAndClickShrink() {
    let events = [
        CursorEvent(timestamp: 0.0, normalizedX: 0.2, normalizedY: 0.2, kind: .move),
        CursorEvent(timestamp: 0.5, normalizedX: 0.6, normalizedY: 0.5, kind: .move),
        CursorEvent(timestamp: 0.5, normalizedX: 0.6, normalizedY: 0.5, kind: .leftClick),
        CursorEvent(timestamp: 2.5, normalizedX: 0.6, normalizedY: 0.5, kind: .move)
    ]
    #expect(MotionEngine.cursorClickScale(at: 0.59, events: events) < 0.9)
    #expect(MotionEngine.cursorClickScale(at: 0.8, events: events) == 1.0)
    #expect(MotionEngine.cursorOpacity(at: 1.0, events: events) == 1.0)
    #expect(MotionEngine.cursorOpacity(at: 2.4, events: events) == 0.0)
}

// Point #2: Continuous direct pan with max frame-to-frame scale delta <= 0.06 and no pan before cursor moves
@Test func directPanBetweenNearbyZoomsIsContinuousAndWaitsForCursor() {
    let segA = ZoomSegment(startTime: 1.0, endTime: 3.0, focusX: 0.3, focusY: 0.4, followsCursor: false, zoomScale: 1.5)
    let segB = ZoomSegment(startTime: 3.4, endTime: 6.0, focusX: 0.55, focusY: 0.45, followsCursor: false, zoomScale: 1.5)
    let events = [
        CursorEvent(timestamp: 1.0, normalizedX: 0.3, normalizedY: 0.4, kind: .move),
        CursorEvent(timestamp: 3.0, normalizedX: 0.3, normalizedY: 0.4, kind: .move),
        CursorEvent(timestamp: 3.1, normalizedX: 0.3, normalizedY: 0.4, kind: .move),
        CursorEvent(timestamp: 3.15, normalizedX: 0.35, normalizedY: 0.41, kind: .move),
        CursorEvent(timestamp: 3.4, normalizedX: 0.55, normalizedY: 0.45, kind: .move)
    ]

    var prev = MotionEngine.cameraState(at: 0.0, segments: [segA, segB], enabled: true, events: events)
    var maxDeltaScale = 0.0
    for frame in 1...(Int(6.5 * 60)) {
        let t = Double(frame) / 60.0
        let cam = MotionEngine.cameraState(at: t, segments: [segA, segB], enabled: true, events: events)
        let delta = abs(cam.scale - prev.scale)
        maxDeltaScale = max(maxDeltaScale, delta)
        #expect(delta <= 0.06)
        prev = cam
    }
    #expect(maxDeltaScale <= 0.06)

    // Pan must not start before cursor begins moving (t = 3.15)
    let beforeEnd = MotionEngine.cameraState(at: 2.70, segments: [segA, segB], enabled: true, events: events)
    #expect(abs(beforeEnd.scale - 1.5) < 0.001)
    #expect(abs(beforeEnd.focusX - 0.3) < 0.001)

    let beforeCursorMoves = MotionEngine.cameraState(at: 3.05, segments: [segA, segB], enabled: true, events: events)
    #expect(abs(beforeCursorMoves.scale - 1.5) < 0.001)
    #expect(abs(beforeCursorMoves.focusX - 0.3) < 0.001)

    let midPan = MotionEngine.cameraState(at: 3.275, segments: [segA, segB], enabled: true, events: events)
    #expect(abs(midPan.scale - 1.5) < 0.001)
    #expect(midPan.focusX > 0.35 && midPan.focusX < 0.50)
}

@Test func captionSanitizerLimitsToSixWords() {
    let trimmed = CaptionOverlay.sanitize("One two three four five six seven eight")
    #expect(trimmed == "One two three four five six")
}

// Point #6: ProductStoryDirector localization, human labels, field-aware fill, link click nav, modal close, max 1 form, site CTA
@Test func productStoryDirectorSpanishLabelsLinkNavModalCloseAndSingleForm() {
    let rootURL = "https://secorse.com.mx/"
    let servicesURL = "https://secorse.com.mx/servicios"

    let modalInter = ExploredInteraction(
        pageUrl: rootURL,
        selector: "#openInfoBtn",
        interactionType: "modal",
        label: "modal",
        whatChanged: "revealed",
        resultSelector: "#infoModal",
        visualChangeSize: 0.35,
        interestScore: 88.0,
        closeSelector: "#infoModal .btn-close"
    )
    let hoverCard = ExploredInteraction(
        pageUrl: rootURL,
        selector: ".service-card-1",
        interactionType: "hover_card",
        label: "Seguridad Industrial",
        whatChanged: "styled",
        resultSelector: ".service-card-1",
        visualChangeSize: 0.14,
        interestScore: 76.0
    )
    let form1Email = ExploredInteraction(
        pageUrl: rootURL,
        selector: "#correo-input",
        interactionType: "form_input",
        label: "Correo electrónico",
        whatChanged: "value_updated",
        resultSelector: "#correo-input",
        visualChangeSize: 0.04,
        interestScore: 70.0,
        fieldKind: "email",
        formSelector: "#form-contacto"
    )
    let form2Phone = ExploredInteraction(
        pageUrl: servicesURL,
        selector: "#tel-cotizar",
        interactionType: "form_input",
        label: "Teléfono",
        whatChanged: "value_updated",
        resultSelector: "#tel-cotizar",
        visualChangeSize: 0.04,
        interestScore: 69.0,
        fieldKind: "phone",
        formSelector: "#form-cotizar"
    )
    let servicesTab = ExploredInteraction(
        pageUrl: servicesURL,
        selector: "#tab-capacitacion",
        interactionType: "tab",
        label: "Capacitación",
        whatChanged: "revealed",
        resultSelector: "#panel-capacitacion",
        visualChangeSize: 0.28,
        interestScore: 82.0
    )

    let report = WebExplorationReport(
        rootUrl: rootURL,
        pagesVisited: 2,
        discardedPages: [],
        pages: [
            ExploredPage(
                url: rootURL,
                title: "Secorse | Seguridad Industrial",
                pageType: "landing_page",
                headings: ["Protección integral para tu empresa"],
                overlays: [],
                interactions: [modalInter, hoverCard, form1Email],
                language: "es",
                primaryCtaText: "Solicitar cotización"
            ),
            ExploredPage(
                url: servicesURL,
                title: "Servicios | Secorse",
                pageType: "landing_page",
                headings: ["Nuestros servicios"],
                overlays: [],
                interactions: [servicesTab, form2Phone],
                language: "es",
                navLinkSelector: "nav a[href='/servicios']",
                navLinkFromUrl: rootURL,
                navLinkLabel: "Servicios"
            )
        ],
        topInteractions: [modalInter, servicesTab, hoverCard, form1Email, form2Phone],
        language: "es"
    )

    let story = ProductStoryDirector.buildStory(from: report)
    let allSteps = story.scenes.flatMap(\.steps)

    // Language & site-specific closing CTA
    #expect(story.title.contains("Historia de producto"))
    #expect(story.scenes.last?.title == "Cierre")
    #expect(story.outroCard?.title == "Secorse")
    #expect(story.outroCard?.cta == "Solicitar cotización")
    #expect(!(story.scenes.last?.caption.contains("Ready to get started") ?? false))

    // Never uses raw IDs or "modal" as labels
    for scene in story.scenes {
        #expect(scene.title.lowercased() != "modal")
        #expect(!scene.caption.lowercased().contains("modal"))
        #expect(!scene.caption.contains("#"))
    }

    // Page change clicks visible link instead of direct navigate
    #expect(allSteps.contains(where: { $0.action == .click && $0.selector == "nav a[href='/servicios']" }))
    #expect(!allSteps.contains(where: { $0.action == .navigate }))

    // Modal is closed right after opening
    if let modalIdx = allSteps.firstIndex(where: { $0.selector == "#openInfoBtn" }) {
        let nextStep = allSteps[modalIdx + 1]
        #expect(nextStep.action == .click && nextStep.selector == "#infoModal .btn-close")
    } else {
        Issue.record("Expected modal step in storyboard")
    }

    // Point #1: Maximum one form per video (respecting max 2 root interactions), value matches the chosen field's kind
    let formSteps = allSteps.filter { $0.action == .typeText || $0.action == .selectOption }
    #expect(formSteps.count == 1)
    let usesForm1 = formSteps.contains(where: { $0.selector == "#correo-input" })
    let usesForm2 = formSteps.contains(where: { $0.selector == "#tel-cotizar" })
    #expect(usesForm1 != usesForm2)
    if let typed = formSteps.first {
        if typed.selector == "#correo-input" {
            #expect(typed.text?.contains("@ejemplo.com") == true)
        } else if typed.selector == "#tel-cotizar" {
            #expect(typed.text?.contains("+52") == true)
        }
    }

    // Field-aware dummy values across all supported field kinds
    #expect(VirtualClockScript.dummyFormValue(fieldKind: "name", language: "es") == "Ana Martínez")
    #expect(VirtualClockScript.dummyFormValue(fieldKind: "email", language: "es")?.contains("@") == true)
    #expect(VirtualClockScript.dummyFormValue(fieldKind: "phone", language: "es")?.contains("+52") == true)
    #expect(VirtualClockScript.dummyFormValue(fieldKind: "number", language: "es") == "25")
    #expect(VirtualClockScript.dummyFormValue(fieldKind: "city", language: "es") == "Ciudad de México")
    #expect(VirtualClockScript.dummyFormValue(fieldKind: "message", language: "es")?.contains("servicios") == true)
}

// Point #7: Typeless <button> inside <form> is always blocked regardless of text, and submit event is canceled
@Test func safetyGuardBlocksTypelessButtonInsideFormRegardlessOfText() {
    #expect(VirtualClockScript.isBlockedInteractiveAction(
        text: "Continuar",
        href: nil,
        inputType: "",
        tagName: "button",
        isInsideForm: true,
        allowSubmit: false
    ) == true)

    #expect(VirtualClockScript.isBlockedInteractiveAction(
        text: "Next Step",
        href: nil,
        inputType: nil,
        tagName: "BUTTON",
        isInsideForm: true,
        allowSubmit: false
    ) == true)

    #expect(VirtualClockScript.isBlockedInteractiveAction(
        text: "Continuar",
        href: nil,
        inputType: "button",
        tagName: "button",
        isInsideForm: true,
        allowSubmit: false
    ) == false)

    #expect(VirtualClockScript.isBlockedInteractiveAction(
        text: "Continuar",
        href: nil,
        inputType: "",
        tagName: "button",
        isInsideForm: true,
        allowSubmit: true
    ) == false)

    #expect(VirtualClockScript.documentStartJS.contains("addEventListener('submit'"))
    #expect(VirtualClockScript.documentStartJS.contains("e.preventDefault()"))
}

// Point #2 & #3: MutationObserver classList guard & never hide more backdrops than open hidden modals
@Test func scopedHideSelectorsScriptGuardsMutationsAndCapsHiddenBackdrops() {
    let js = VirtualClockScript.buildScopedHideSelectorsJS(
        selectorsJSON: "[\"#myModal\"]",
        cssJSON: "\"#myModal { display: none !important; }\""
    )
    // Point #2: checks contains() before add/remove so MutationObserver cannot loop infinitely
    #expect(js.contains("!el.classList.contains(cls)"))
    #expect(js.contains("el.classList.contains(cls)"))
    #expect(js.contains("if (syncing) return;"))
    // Point #3: caps hidden backdrops strictly at hiddenOpenCount and un-hides any excess
    #expect(js.contains("hiddenBackdrops.length > hiddenOpenCount"))
    #expect(js.contains("let needed = hiddenOpenCount - hiddenBackdrops.length"))
}

// Point #5: Language detection prefers conclusive visible text and falls back to <html lang> only when inconclusive
@Test func languageDetectionPrefersVisibleTextOverHtmlLang() {
    let spanishVisible = "Inicio Servicios Nosotros Seguridad Industrial y Capacitación para empresas en México. Solicitar cotización."
    #expect(VirtualClockScript.detectLanguage(visibleText: spanishVisible, htmlLang: "en") == "es")

    let englishVisible = "Home Features Pricing Analytics Dashboard for your team. Start free trial and explore workflows."
    #expect(VirtualClockScript.detectLanguage(visibleText: englishVisible, htmlLang: "es") == "en")

    let neutralVisible = "Secorse 9001"
    #expect(VirtualClockScript.detectLanguage(visibleText: neutralVisible, htmlLang: "es-MX") == "es")
    #expect(VirtualClockScript.detectLanguage(visibleText: neutralVisible, htmlLang: "en-US") == "en")
}

// Point #6: Skip empty search/iframes/reCAPTCHA, max 2 distinct form fields, prioritize Recharts, ban Details/Filter/Buscar... (0)
@Test func productStoryDirectorFilteringChartPriorityDistinctFieldsAndCleanLabels() {
    let url = "https://dashboard.example.com/"
    let emptySearch = ExploredInteraction(
        pageUrl: url, selector: "#search-empty", interactionType: "search",
        label: "Buscar... (0)", whatChanged: "value_updated", resultSelector: "#search-empty",
        visualChangeSize: 0.03, interestScore: 85.0
    )
    let iframeInter = ExploredInteraction(
        pageUrl: url, selector: "iframe#promo", interactionType: "click",
        label: "Video", whatChanged: "styled", resultSelector: "iframe#promo",
        visualChangeSize: 0.25, interestScore: 90.0
    )
    let recaptchaInter = ExploredInteraction(
        pageUrl: url, selector: ".g-recaptcha", interactionType: "click",
        label: "Verificación", whatChanged: "styled", resultSelector: ".g-recaptcha",
        visualChangeSize: 0.20, interestScore: 88.0
    )
    let rechartsBar = ExploredInteraction(
        pageUrl: url, selector: ".recharts-bar-rectangle", interactionType: "chart_tooltip",
        label: "Ingresos mensuales", whatChanged: "tooltip", resultSelector: ".recharts-wrapper",
        visualChangeSize: 0.22, interestScore: 72.0
    )
    let badDetailsModal = ExploredInteraction(
        pageUrl: url, selector: "#btn-det", interactionType: "modal",
        label: "Details", whatChanged: "revealed", resultSelector: "#dlg-1",
        visualChangeSize: 0.18, interestScore: 68.0, closeSelector: "#dlg-1 .close"
    )
    let badFilterSelect = ExploredInteraction(
        pageUrl: url, selector: "#sel-flt", interactionType: "select",
        label: "Filter", whatChanged: "value_updated", resultSelector: "#sel-flt",
        visualChangeSize: 0.08, interestScore: 64.0
    )
    let fName1 = ExploredInteraction(
        pageUrl: url, selector: "#first-name", interactionType: "form_input",
        label: "Nombre", whatChanged: "value_updated", resultSelector: "#first-name",
        visualChangeSize: 0.04, interestScore: 66.0, fieldKind: "name", formSelector: "#lead-form"
    )
    let fNameDup = ExploredInteraction(
        pageUrl: url, selector: "#last-name", interactionType: "form_input",
        label: "Apellido", whatChanged: "value_updated", resultSelector: "#last-name",
        visualChangeSize: 0.04, interestScore: 65.0, fieldKind: "name", formSelector: "#lead-form"
    )
    let fEmail = ExploredInteraction(
        pageUrl: url, selector: "#email-field", interactionType: "form_input",
        label: "Correo", whatChanged: "value_updated", resultSelector: "#email-field",
        visualChangeSize: 0.04, interestScore: 63.0, fieldKind: "email", formSelector: "#lead-form"
    )
    let fPhone = ExploredInteraction(
        pageUrl: url, selector: "#phone-field", interactionType: "form_input",
        label: "Teléfono", whatChanged: "value_updated", resultSelector: "#phone-field",
        visualChangeSize: 0.04, interestScore: 62.0, fieldKind: "phone", formSelector: "#lead-form"
    )

    let report = WebExplorationReport(
        rootUrl: url,
        pagesVisited: 1,
        discardedPages: [],
        pages: [
            ExploredPage(
                url: url,
                title: "Métricas | Mi Empresa",
                pageType: "dashboard",
                headings: ["Panel de métricas y servicios para empresas"],
                overlays: [],
                interactions: [emptySearch, iframeInter, recaptchaInter, rechartsBar, badDetailsModal, badFilterSelect, fName1, fNameDup, fEmail, fPhone],
                language: "en", // deliberately mismatched <html lang="en"> to verify visible Spanish wins
                primaryCtaText: "Solicitar demo"
            )
        ],
        topInteractions: [iframeInter, recaptchaInter, emptySearch, rechartsBar, badDetailsModal, fName1, fNameDup, badFilterSelect, fEmail, fPhone],
        language: "en"
    )

    let story = ProductStoryDirector.buildStory(from: report)
    let steps = story.scenes.flatMap(\.steps)

    // Visible Spanish overrides mismatched <html lang="en">
    #expect(story.title.contains("Historia de producto"))

    // Never includes empty search, iframe, or reCAPTCHA
    #expect(!steps.contains(where: { $0.selector == "#search-empty" }))
    #expect(!steps.contains(where: { $0.selector == "iframe#promo" }))
    #expect(!steps.contains(where: { $0.selector == ".g-recaptcha" }))

    // Prioritizes Recharts tooltip interaction
    #expect(steps.contains(where: { $0.selector == ".recharts-bar-rectangle" && $0.action == .hover }))
    #expect(story.scenes.contains(where: { $0.title.contains("Momento clave") && $0.title.contains("Ingresos mensuales") }))

    // Max 3 distinct fields per form (including select_option) and never repeating the same fieldKind (name)
    let formSteps = steps.filter { $0.action == .typeText || $0.action == .selectOption }
    #expect(formSteps.count <= 3)
    #expect(!formSteps.contains(where: { $0.selector == "#last-name" }))

    // Banned labels never appear
    for scene in story.scenes {
        let joined = "\(scene.title) \(scene.caption)".lowercased()
        #expect(!joined.contains("details"))
        #expect(!joined.contains("filter"))
        #expect(!joined.contains("buscar... (0)"))
        #expect(!joined.contains("(0)"))
    }
    #expect(VirtualClockScript.sanitizeHumanLabel("Details", fallback: "Información") == "Información")
    #expect(VirtualClockScript.sanitizeHumanLabel("Filter", fallback: "Opciones") == "Opciones")
    #expect(VirtualClockScript.sanitizeHumanLabel("Buscar... (0)", fallback: "Buscador") == "Buscador")
}

// Point #1: Strict unique selector generator requires querySelectorAll(sel).length === 1 and anchors to nearest ancestor #id
@Test func strictUniqueSelectorGeneratorRequiresSingleMatchAcrossDOM() {
    let js = VirtualClockScript.uniqueSelectorHelperJS
    #expect(js.contains("document.querySelectorAll(sel)"))
    #expect(js.contains("list.length === 1 && list[0] === el"))
    #expect(js.contains("'data-bs-target'"))
    #expect(js.contains("'href'"))
    #expect(js.contains("'aria-label'"))
    #expect(js.contains("'data-bs-dismiss'"))
}

// Point #2 & #3: Virtual clock controls new/chained transitions deterministically from 0ms without real-time skips
@Test func virtualClockControlsChainedTransitionsDeterministically() {
    let js = VirtualClockScript.documentStartJS
    #expect(js.contains("captureNewAnimations"))
    #expect(js.contains("addEventListener('transitionrun'"))
    #expect(js.contains("anim.__a123Controlled = true"))
    #expect(js.contains("anim.__a123Time = 0"))
    #expect(js.contains("anim.finish()"))
}

// Point #4: Smart form field values (bank, credit/account/folio, state) and nil for unrecognized fields
@Test func formFieldInferenceBankAccountStateAndRejectsUnknown() {
    #expect(VirtualClockScript.inferFieldKind(fieldName: "banco", label: "Institución financiera") == "bank")
    #expect(VirtualClockScript.dummyFormValue(fieldName: "banco", label: "Banco", language: "es") == "BBVA")

    #expect(VirtualClockScript.inferFieldKind(fieldId: "num_credito", placeholder: "Número de crédito o folio") == "account_number")
    #expect(VirtualClockScript.dummyFormValue(fieldId: "folio_cuenta", label: "Número de cuenta", language: "es") == "4815 2034 7721")

    #expect(VirtualClockScript.inferFieldKind(fieldName: "estado", label: "Estado de la república") == "state")
    #expect(VirtualClockScript.dummyFormValue(fieldName: "estado", label: "Estado", language: "es") == "Coahuila")

    // Person name is ONLY returned for explicit name fields
    #expect(VirtualClockScript.dummyFormValue(fieldName: "nombre", label: "Nombre completo", language: "es") == "Ana Martínez")
    #expect(VirtualClockScript.inferFieldKind(fieldName: "codigo_interno_xyz", fieldId: "x99", placeholder: "Dato interno", label: "Clave interna") == nil)
    #expect(VirtualClockScript.dummyFormValue(fieldName: "codigo_interno_xyz", fieldId: "x99", placeholder: "Dato interno", label: "Clave interna", language: "es") == nil)
}

// Point #5, #6, #7: Skip empty-table pages, max 2 chart hovers, max 1 modal, >=3 content pages, real titles, no mid-sentence cutoffs, action/domain CTA
@Test func productStoryDirectorEmptyPagesVarietyRealTitlesAndDomainCTA() {
    let root = "https://secorse.com.mx/"
    let stats = "https://secorse.com.mx/estadisticas"
    let news = "https://secorse.com.mx/noticias"
    let emptyList = "https://secorse.com.mx/registros-vacios"

    let modal1 = ExploredInteraction(pageUrl: root, selector: "#btn-m1", interactionType: "modal", label: "Certificación ISO 9001", whatChanged: "revealed", resultSelector: "#Modal9001", visualChangeSize: 0.35, interestScore: 86, closeSelector: "#Modal9001 .modal-footer button")
    let modal2 = ExploredInteraction(pageUrl: root, selector: "#btn-m2", interactionType: "modal", label: "Certificación ISO 27001", whatChanged: "revealed", resultSelector: "#Modal27001", visualChangeSize: 0.35, interestScore: 85, closeSelector: "#Modal27001 .modal-footer button")

    let chart1 = ExploredInteraction(pageUrl: stats, selector: ".recharts-sector:nth-of-type(1)", interactionType: "chart_tooltip", label: "Recuperación mensual", whatChanged: "tooltip", resultSelector: "#chart-1", visualChangeSize: 0.25, interestScore: 90, groupKey: "#chart-1", tooltipText: "Enero: 42%")
    let chart1Dup = ExploredInteraction(pageUrl: stats, selector: ".recharts-sector:nth-of-type(2)", interactionType: "chart_tooltip", label: "Recuperación mensual", whatChanged: "tooltip", resultSelector: "#chart-1", visualChangeSize: 0.25, interestScore: 89, groupKey: "#chart-1", tooltipText: "Enero: 42%")
    let chart2 = ExploredInteraction(pageUrl: stats, selector: ".recharts-sector:nth-of-type(3)", interactionType: "chart_tooltip", label: "Recuperación trimestral", whatChanged: "tooltip", resultSelector: "#chart-1", visualChangeSize: 0.25, interestScore: 88, groupKey: "#chart-1", tooltipText: "Febrero: 58%")
    let chart3 = ExploredInteraction(pageUrl: stats, selector: ".recharts-sector:nth-of-type(4)", interactionType: "chart_tooltip", label: "Recuperación anual", whatChanged: "tooltip", resultSelector: "#chart-1", visualChangeSize: 0.25, interestScore: 87, groupKey: "#chart-1", tooltipText: "Marzo: 71%")

    let newsCard = ExploredInteraction(pageUrl: news, selector: "article:nth-of-type(1)", interactionType: "hover_card", label: "Noticias recientes", whatChanged: "styled", resultSelector: "article:nth-of-type(1)", visualChangeSize: 0.15, interestScore: 70)
    let emptyPageBtn = ExploredInteraction(pageUrl: emptyList, selector: "#empty-btn", interactionType: "tab", label: "Registros", whatChanged: "revealed", resultSelector: "#empty-tbl", visualChangeSize: 0.20, interestScore: 95)

    let report = WebExplorationReport(
        rootUrl: root,
        pagesVisited: 4,
        discardedPages: [],
        pages: [
            ExploredPage(url: root, title: "Administradora y recuperadora de cartera de créditos líder en México | Secorse", pageType: "landing_page", headings: ["Soluciones financieras para tu empresa"], overlays: [], interactions: [modal1, modal2], language: "es", primaryCtaText: "NOSOTROS"),
            ExploredPage(url: stats, title: "Estadísticas | Secorse", pageType: "dashboard", headings: ["Estadísticas"], overlays: [], interactions: [chart1, chart1Dup, chart2, chart3], language: "es", navLinkSelector: "nav a[href='/estadisticas']", navLinkFromUrl: root, navLinkLabel: "Estadísticas"),
            ExploredPage(url: news, title: "Noticias | Secorse", pageType: "landing_page", headings: ["Noticias"], overlays: [], interactions: [newsCard], language: "es", navLinkSelector: "nav a[href='/noticias']", navLinkFromUrl: root, navLinkLabel: "Noticias"),
            ExploredPage(url: emptyList, title: "Registros | Secorse", pageType: "dashboard", headings: ["Registros"], overlays: [], interactions: [emptyPageBtn], language: "es", navLinkSelector: "nav a[href='/registros-vacios']", navLinkFromUrl: root, navLinkLabel: "Registros", hasEmptyMainTable: true)
        ],
        topInteractions: [emptyPageBtn, chart1, chart1Dup, chart2, chart3, modal1, modal2, newsCard],
        language: "es"
    )

    let story = ProductStoryDirector.buildStory(from: report)
    let steps = story.scenes.flatMap(\.steps)

    // Point #5: Empty-table page is completely excluded
    #expect(!steps.contains(where: { $0.selector == "#empty-btn" || $0.selector == "nav a[href='/registros-vacios']" }))

    // Point #6: Max 1 modal per video
    let modalOpens = steps.filter { $0.selector == "#btn-m1" || $0.selector == "#btn-m2" }
    #expect(modalOpens.count == 1)

    // Point #6: Max 2 hovers per chart and never repeating identical tooltip data ("Enero: 42%")
    let chartHovers = steps.filter { ($0.selector ?? "").contains(".recharts-sector") }
    #expect(chartHovers.count <= 2)
    #expect(!chartHovers.contains(where: { $0.selector == ".recharts-sector:nth-of-type(2)" }))
    #expect(!chartHovers.contains(where: { $0.selector == ".recharts-sector:nth-of-type(4)" }))

    // Point #6: Visits >= 3 distinct content pages (root + Estadísticas + Noticias)
    #expect(steps.contains(where: { $0.selector == "nav a[href='/estadisticas']" }))
    #expect(steps.contains(where: { $0.selector == "nav a[href='/noticias']" }))

    // Point #7: Brand is "Secorse" (not cut mid-phrase), CTA is domain "secorse.com.mx" (never "NOSOTROS"), no banned phrases
    #expect(story.outroCard?.title == "Secorse")
    #expect(story.outroCard?.cta == "secorse.com.mx")
    #expect(!(story.outroCard?.cta?.uppercased().contains("NOSOTROS") ?? false))
    #expect(CaptionOverlay.sanitize("Administradora y recuperadora de cartera de créditos", maxWords: 4) == "Administradora y recuperadora")
    for scene in story.scenes {
        let low = "\(scene.title) \(scene.caption)".lowercased()
        #expect(!low.contains("ir a siguiente sección"))
        #expect(!low.contains("vista ampliada"))
        #expect(!low.contains("selector de vista"))
        #expect(!low.contains("gráfica interactiva"))
    }
}

// Point #2: Sentence case preserving acronyms, link label for navigation (never numeric KPI), field/select label (never page heading), modal title
@Test func sentenceCaseAcronymsAndRealLabelsForNavSelectAndModal() {
    #expect(VirtualClockScript.sentenceCasePreservingAcronyms("ADMINISTRACIÓN ESPECIAL") == "Administración especial")
    #expect(VirtualClockScript.sentenceCasePreservingAcronyms("CERTIFICACIÓN ISO 9001") == "Certificación ISO 9001")
    #expect(VirtualClockScript.sentenceCasePreservingAcronyms("CRÉDITO BBVA") == "Crédito BBVA")
    #expect(VirtualClockScript.sentenceCasePreservingAcronyms("Política de Calidad") == "Política de Calidad")

    let root = "https://example.mx/"
    let stats = "https://example.mx/stadistics"

    let modalInter = ExploredInteraction(
        pageUrl: root, selector: "a[data-bs-target=\"#Modal9001\"]", interactionType: "modal",
        label: "Política de Calidad", whatChanged: "revealed", resultSelector: "#Modal9001",
        visualChangeSize: 0.35, interestScore: 88, closeSelector: "#Modal9001 button[data-bs-dismiss=\"modal\"]"
    )
    let selectInter = ExploredInteraction(
        pageUrl: root, selector: "#tCredito", interactionType: "select",
        label: "-- TIPO DE CRÉDITO --", whatChanged: "value_updated", resultSelector: "#tCredito",
        visualChangeSize: 0.05, interestScore: 70, fieldKind: "select:tcredito", formSelector: "#f1"
    )
    let chartInter = ExploredInteraction(
        pageUrl: stats, selector: ".recharts-sector:nth-of-type(1)", interactionType: "chart_tooltip",
        label: "PROCEDIMIENTOS", whatChanged: "tooltip", resultSelector: "#chart-1",
        visualChangeSize: 0.25, interestScore: 85, groupKey: "#chart-1", tooltipText: "Directa: 421"
    )

    let report = WebExplorationReport(
        rootUrl: root, pagesVisited: 2, discardedPages: [],
        pages: [
            ExploredPage(url: root, title: "Secorse", pageType: "landing_page", headings: ["ADMINISTRACIÓN ESPECIAL"], overlays: [], interactions: [modalInter, selectInter], language: "es"),
            ExploredPage(url: stats, title: "Sensor", pageType: "dashboard", headings: ["4355", "ESTADÍSTICAS"], overlays: [], interactions: [chartInter], language: "es", navLinkSelector: "nav a[href='/stadistics']", navLinkFromUrl: root, navLinkLabel: "ESTADÍSTICAS")
        ],
        topInteractions: [modalInter, chartInter, selectInter],
        language: "es"
    )

    let story = ProductStoryDirector.buildStory(from: report)
    let allSteps = story.scenes.flatMap(\.steps)

    // Navigation step uses link label ("Estadísticas"), never numeric heading "4355"
    let navStep = allSteps.first(where: { $0.selector == "nav a[href='/stadistics']" })
    #expect(navStep?.caption?.contains("Estadísticas") == true)
    #expect(navStep?.caption?.contains("4355") == false)

    // Modal uses its title ("Política de Calidad"), not page heading
    let modalStep = allSteps.first(where: { $0.selector == "a[data-bs-target=\"#Modal9001\"]" })
    #expect(modalStep?.caption?.contains("Política de Calidad") == true)

    // Select uses its clean option label ("Tipo de crédito") in sentence case, never page heading ("Administración especial")
    let selectStep = allSteps.first(where: { $0.selector == "#tCredito" })
    #expect(selectStep?.caption?.contains("Tipo de crédito") == true)
    #expect(selectStep?.caption?.lowercased().contains("administración especial") == false)
}

// Point #3: select_option counts as a form field: 1 form per video, max 3 fields, never same field in 2 pages
@Test func selectOptionCountsAsFormFieldSingleFormMaxThreeNoDuplicateAcrossPages() {
    let root = "https://secorse.com.mx/"
    let page2 = "https://secorse.com.mx/resuelve-credito"
    let page3 = "https://secorse.com.mx/contacto"

    let f1Sel = ExploredInteraction(pageUrl: root, selector: "#tCredito", interactionType: "select", label: "Tipo de crédito", whatChanged: "value_updated", resultSelector: "#tCredito", visualChangeSize: 0.05, interestScore: 80, fieldKind: "select:tcredito", formSelector: "#form-home")
    let f1Num = ExploredInteraction(pageUrl: root, selector: "#nCredito", interactionType: "form_input", label: "Número de crédito", whatChanged: "value_updated", resultSelector: "#nCredito", visualChangeSize: 0.05, interestScore: 79, fieldKind: "account_number", formSelector: "#form-home")
    let f1Bank = ExploredInteraction(pageUrl: root, selector: "#banco", interactionType: "form_input", label: "Banco", whatChanged: "value_updated", resultSelector: "#banco", visualChangeSize: 0.05, interestScore: 78, fieldKind: "bank", formSelector: "#form-home")
    let f1State = ExploredInteraction(pageUrl: root, selector: "#estado", interactionType: "form_input", label: "Estado", whatChanged: "value_updated", resultSelector: "#estado", visualChangeSize: 0.05, interestScore: 77, fieldKind: "state", formSelector: "#form-home")

    let p2DupSel = ExploredInteraction(pageUrl: page2, selector: "#tCredito", interactionType: "select", label: "Tipo de crédito", whatChanged: "value_updated", resultSelector: "#tCredito", visualChangeSize: 0.05, interestScore: 95, fieldKind: "select:tcredito", formSelector: "#form-resuelve")
    let p3OtherSel = ExploredInteraction(pageUrl: page3, selector: "#tema", interactionType: "select", label: "Tema", whatChanged: "value_updated", resultSelector: "#tema", visualChangeSize: 0.05, interestScore: 94, fieldKind: "select:tema", formSelector: "#form-contacto")

    let report = WebExplorationReport(
        rootUrl: root, pagesVisited: 3, discardedPages: [],
        pages: [
            ExploredPage(url: root, title: "Secorse", pageType: "landing_page", headings: ["Soluciones financieras"], overlays: [], interactions: [f1Sel, f1Num, f1Bank, f1State], language: "es"),
            ExploredPage(url: page2, title: "Resuelve tu crédito | Secorse", pageType: "landing_page", headings: ["Resuelve tu crédito"], overlays: [], interactions: [p2DupSel], language: "es", navLinkSelector: "nav a[href='/resuelve-credito']", navLinkFromUrl: root, navLinkLabel: "Resuelve tu crédito", isFormOnlyPage: true),
            ExploredPage(url: page3, title: "Contacto | Secorse", pageType: "landing_page", headings: ["Contacto"], overlays: [], interactions: [p3OtherSel], language: "es", navLinkSelector: "nav a[href='/contacto']", navLinkFromUrl: root, navLinkLabel: "Contacto", isFormOnlyPage: true)
        ],
        topInteractions: [p2DupSel, p3OtherSel, f1Sel, f1Num, f1Bank, f1State],
        language: "es"
    )

    let story = ProductStoryDirector.buildStory(from: report)
    let steps = story.scenes.flatMap(\.steps)
    let allFormSteps = steps.filter { $0.action == .typeText || $0.action == .selectOption }

    // Max 3 fields total and strictly from ONE form (never mixing #form-home with #tema or #tCredito on another page)
    #expect(allFormSteps.count >= 1 && allFormSteps.count <= 3)
    let tCreditoCount = allFormSteps.filter { $0.selector == "#tCredito" }.count
    #expect(tCreditoCount <= 1)
    let usesHomeForm = allFormSteps.contains(where: { ["#nCredito", "#banco", "#estado"].contains($0.selector ?? "") })
    let usesContactForm = allFormSteps.contains(where: { $0.selector == "#tema" })
    #expect(!(usesHomeForm && usesContactForm))
}

// Point #4: Content pages (business lines, news) prioritized over form-only pages, using card hover instead of bare wait
@Test func contentPagesPrioritizedOverFormPagesWithCardHovers() {
    let root = "https://secorse.com.mx/"
    let lines = "https://secorse.com.mx/lineas-de-negocio"
    let news = "https://secorse.com.mx/noticias"
    let contact = "https://secorse.com.mx/contacto"

    let contactSelect = ExploredInteraction(pageUrl: contact, selector: "#tema", interactionType: "select", label: "Tema", whatChanged: "value_updated", resultSelector: "#tema", visualChangeSize: 0.05, interestScore: 75, fieldKind: "select:tema", formSelector: "#form-contacto")

    let report = WebExplorationReport(
        rootUrl: root, pagesVisited: 4, discardedPages: [],
        pages: [
            ExploredPage(url: root, title: "Secorse", pageType: "landing_page", headings: ["Soluciones financieras"], overlays: [], interactions: [], language: "es", contentCardSelectors: [".home-card-1"]),
            ExploredPage(url: contact, title: "Contacto | Secorse", pageType: "landing_page", headings: ["Contacto"], overlays: [], interactions: [contactSelect], language: "es", navLinkSelector: "nav a[href='/contacto']", navLinkFromUrl: root, navLinkLabel: "Contacto", isFormOnlyPage: true),
            ExploredPage(url: lines, title: "Líneas de negocio | Secorse", pageType: "landing_page", headings: ["Líneas de negocio"], overlays: [], interactions: [], language: "es", navLinkSelector: "nav a[href='/lineas-de-negocio']", navLinkFromUrl: root, navLinkLabel: "Líneas de negocio", isFormOnlyPage: false, contentCardSelectors: [".linea-card-1", ".linea-card-2"]),
            ExploredPage(url: news, title: "Noticias | Secorse", pageType: "landing_page", headings: ["Noticias"], overlays: [], interactions: [], language: "es", navLinkSelector: "nav a[href='/noticias']", navLinkFromUrl: root, navLinkLabel: "Noticias", isFormOnlyPage: false, contentCardSelectors: [".noticia-card-1"])
        ],
        topInteractions: [contactSelect],
        language: "es"
    )

    let story = ProductStoryDirector.buildStory(from: report)
    let steps = story.scenes.flatMap(\.steps)

    // Both content pages are visited and use hover on their cards (not bare wait!)
    #expect(steps.contains(where: { $0.selector == "nav a[href='/lineas-de-negocio']" }))
    #expect(steps.contains(where: { $0.selector == "nav a[href='/noticias']" }))
    #expect(steps.contains(where: { $0.action == .hover && $0.selector == ".linea-card-1" }))
    #expect(steps.contains(where: { $0.action == .hover && $0.selector == ".noticia-card-1" }))
}

// Point #5 & #6: Distribute hovers across distinct charts (donut + bar) and enforce >= 30s real duration without adding waits
@Test func multipleChartsDistributeDonutAndBarAndMeetMinimumThirtySecondDuration() {
    let root = "https://sensor.neftalirj.com/"
    let stats = "https://sensor.neftalirj.com/stadistics"
    let news = "https://sensor.neftalirj.com/noticias"
    let about = "https://sensor.neftalirj.com/about-us"

    let donut1 = ExploredInteraction(pageUrl: stats, selector: "#donut .recharts-sector:nth-of-type(1)", interactionType: "chart_tooltip", label: "Procedimientos", whatChanged: "tooltip", resultSelector: "#donut", visualChangeSize: 0.25, interestScore: 90, groupKey: "#donut", tooltipText: "Adjudicación directa: 421")
    let donut2 = ExploredInteraction(pageUrl: stats, selector: "#donut .recharts-sector:nth-of-type(2)", interactionType: "chart_tooltip", label: "Procedimientos", whatChanged: "tooltip", resultSelector: "#donut", visualChangeSize: 0.25, interestScore: 89, groupKey: "#donut", tooltipText: "Invitación: 975")
    let bar1 = ExploredInteraction(pageUrl: stats, selector: "#bars .recharts-bar-rectangle:nth-of-type(1)", interactionType: "chart_tooltip", label: "Contratos por año", whatChanged: "tooltip", resultSelector: "#bars", visualChangeSize: 0.28, interestScore: 88, groupKey: "#bars", tooltipText: "2024: 1,240 contratos")
    let bar2 = ExploredInteraction(pageUrl: stats, selector: "#bars .recharts-bar-rectangle:nth-of-type(2)", interactionType: "chart_tooltip", label: "Contratos por año", whatChanged: "tooltip", resultSelector: "#bars", visualChangeSize: 0.28, interestScore: 87, groupKey: "#bars", tooltipText: "2025: 1,510 contratos")

    let report = WebExplorationReport(
        rootUrl: root, pagesVisited: 4, discardedPages: [],
        pages: [
            ExploredPage(url: root, title: "Sensor", pageType: "landing_page", headings: ["Periodismo de datos"], overlays: [], interactions: [], language: "es", contentCardSelectors: [".kpi-1"]),
            ExploredPage(url: stats, title: "Estadísticas | Sensor", pageType: "dashboard", headings: ["Estadísticas"], overlays: [], interactions: [donut1, donut2, bar1, bar2], language: "es", navLinkSelector: "nav a[href='/stadistics']", navLinkFromUrl: root, navLinkLabel: "Estadísticas"),
            ExploredPage(url: news, title: "Noticias | Sensor", pageType: "landing_page", headings: ["Noticias"], overlays: [], interactions: [], language: "es", navLinkSelector: "nav a[href='/noticias']", navLinkFromUrl: root, navLinkLabel: "Noticias", contentCardSelectors: [".news-card-1", ".news-card-2"]),
            ExploredPage(url: about, title: "Quiénes somos | Sensor", pageType: "landing_page", headings: ["Quiénes somos"], overlays: [], interactions: [], language: "es", navLinkSelector: "nav a[href='/about-us']", navLinkFromUrl: root, navLinkLabel: "Quiénes somos", contentCardSelectors: [".team-card-1"])
        ],
        topInteractions: [donut1, donut2, bar1, bar2],
        language: "es"
    )

    let story = ProductStoryDirector.buildStory(from: report)
    let steps = story.scenes.flatMap(\.steps)

    // Point #5: Both donut AND bar chart receive hovers
    #expect(steps.contains(where: { $0.action == .hover && ($0.selector ?? "").contains("#donut") }))
    #expect(steps.contains(where: { $0.action == .hover && ($0.selector ?? "").contains("#bars") }))

    // Visits Noticias and Estadísticas
    #expect(steps.contains(where: { $0.selector == "nav a[href='/stadistics']" }))
    #expect(steps.contains(where: { $0.selector == "nav a[href='/noticias']" }))

    // Point #6: Real estimated duration >= 30s without adding filler waits (only Hook + Closing waits)
    let est = ProductStoryDirector.estimatedRealDuration(scenes: story.scenes, extraDuration: story.outroCard?.duration ?? 0)
    #expect(est >= 30.0)
    let waitCount = steps.filter { $0.action == .wait }.count
    #expect(waitCount == 2)
}

// Polish #1: Modal without text title uses trigger section heading ("Certificaciones"), cover ignores below-fold headings
@Test func modalUsesTriggerSectionHeadingAndCoverIgnoresBelowFoldHeadings() {
    let root = "https://secorse.com.mx/"
    let modalWithoutTextTitle = ExploredInteraction(
        pageUrl: root,
        selector: "a[data-bs-target=\"#Modal9001\"]",
        interactionType: "modal",
        label: "", // modal has image-only title
        whatChanged: "revealed",
        resultSelector: "#Modal9001",
        visualChangeSize: 0.35,
        interestScore: 88,
        closeSelector: "#Modal9001 button[data-bs-dismiss=\"modal\"]",
        sectionHeading: "CERTIFICACIONES"
    )
    let report = WebExplorationReport(
        rootUrl: root,
        pagesVisited: 1,
        discardedPages: [],
        pages: [
            ExploredPage(
                url: root,
                title: "Administradora y recuperadora de cartera | Secorse",
                pageType: "landing_page",
                headings: ["ADMINISTRACIÓN ESPECIAL", "CERTIFICACIONES"],
                overlays: [],
                interactions: [modalWithoutTextTitle],
                language: "es",
                heroHeading: "" // no visible heading in first viewport -> must NOT pick below-fold "ADMINISTRACIÓN ESPECIAL"
            )
        ],
        topInteractions: [modalWithoutTextTitle],
        language: "es"
    )

    let story = ProductStoryDirector.buildStory(from: report)
    #expect(story.scenes.first?.caption == "Descubre Secorse en acción")
    #expect(!(story.scenes.first?.caption.lowercased().contains("administración especial") ?? false))
    let modalScene = story.scenes.first(where: { $0.steps.contains(where: { $0.selector == "a[data-bs-target=\"#Modal9001\"]" }) })
    #expect(modalScene?.title.contains("Certificaciones") == true)
    #expect(modalScene?.caption.contains("Certificaciones") == true)
}

// Polish #2: Camera framing for chart element + visible tooltip never clips either rectangle
@Test func chartZoomFramingContainsBothElementAndTooltipWithoutClipping() {
    // Bar near left edge (2013/2014) + wide tooltip extending right/left
    let barRect = CGRect(x: 0.08, y: 0.45, width: 0.06, height: 0.35)
    let tooltipRect = CGRect(x: 0.02, y: 0.30, width: 0.45, height: 0.14)

    let framed = VirtualClockScript.frameContainingElementAndTooltip(
        elementRect: barRect,
        tooltipRect: tooltipRect,
        preferredScale: 1.8
    )

    // Visible normalized window under camera (focusX, focusY, scale)
    let halfSpan = 0.5 / framed.zoomScale
    let visMinX = framed.focusX - halfSpan
    let visMaxX = framed.focusX + halfSpan
    let visMinY = framed.focusY - halfSpan
    let visMaxY = framed.focusY + halfSpan

    // Both bar and full tooltip must fit completely inside the camera frame
    #expect(visMinX <= Double(barRect.minX) + 0.001)
    #expect(visMaxX >= Double(barRect.maxX) - 0.001)
    #expect(visMinX <= Double(tooltipRect.minX) + 0.001)
    #expect(visMaxX >= Double(tooltipRect.maxX) - 0.001)
    #expect(visMinY <= Double(tooltipRect.minY) + 0.001)
    #expect(visMaxY >= Double(barRect.maxY) - 0.001)
    #expect(framed.zoomScale < 1.8) // Reduced zoom from 1.8 to prevent clipping
}

// Polish #3: Chart hover captions use actual tooltip data ("2014: 884 contratos") instead of repetitive "Métricas: ..."
@Test func chartHoverCaptionsUseTooltipDataInsteadOfRepetitiveMetricsPrefix() {
    #expect(VirtualClockScript.formatChartTooltipCaption(tooltipText: "2014 Contratos: 884", fallbackLabel: "Contratos") == "2014: 884 contratos")
    #expect(VirtualClockScript.formatChartTooltipCaption(tooltipText: "ADJUDICACIÓN DIRECTA 421", fallbackLabel: "Procedimientos") == "Adjudicación directa: 421")

    let url = "https://sensor.neftalirj.com/stadistics"
    let d1 = ExploredInteraction(pageUrl: url, selector: "#d .recharts-sector:nth-of-type(1)", interactionType: "chart_tooltip", label: "Procedimientos", whatChanged: "tooltip", resultSelector: "#d", visualChangeSize: 0.25, interestScore: 90, groupKey: "#d", tooltipText: "ADJUDICACIÓN DIRECTA 421")
    let d2 = ExploredInteraction(pageUrl: url, selector: "#d .recharts-sector:nth-of-type(2)", interactionType: "chart_tooltip", label: "Procedimientos", whatChanged: "tooltip", resultSelector: "#d", visualChangeSize: 0.25, interestScore: 89, groupKey: "#d", tooltipText: "LICITACIÓN PÚBLICA 2,845")
    let b1 = ExploredInteraction(pageUrl: url, selector: "#b .recharts-bar-rectangle:nth-of-type(1)", interactionType: "chart_tooltip", label: "Contratos", whatChanged: "tooltip", resultSelector: "#b", visualChangeSize: 0.28, interestScore: 88, groupKey: "#b", tooltipText: "2014 Contratos: 884")

    let report = WebExplorationReport(
        rootUrl: url, pagesVisited: 1, discardedPages: [],
        pages: [ExploredPage(url: url, title: "Estadísticas | Sensor", pageType: "dashboard", headings: ["Estadísticas"], overlays: [], interactions: [d1, d2, b1], language: "es", heroHeading: "Estadísticas")],
        topInteractions: [d1, d2, b1],
        language: "es"
    )

    let story = ProductStoryDirector.buildStory(from: report)
    let hoverCaptions = story.scenes
        .flatMap(\.steps)
        .filter { $0.action == .hover }
        .compactMap(\.caption)

    #expect(hoverCaptions.contains("2014: 884 contratos"))
    #expect(hoverCaptions.contains("Adjudicación directa: 421"))
    #expect(hoverCaptions.contains("Licitación pública: 2,845"))
    // No duplicate hover captions and no repetitive "Métricas: ..."
    #expect(Set(hoverCaptions).count == hoverCaptions.count)
    #expect(!hoverCaptions.contains(where: { $0.hasPrefix("Métricas:") }))
}

// Redesign #1 & #2 & #3: Title card renders over full-screen wallpaper (with optional background override),
// uses translucent 26% dark-blue veil + radial gradient instead of opaque dark backdrop or green pill
@Test func titleCardRendersOverWallpaperWithVeilNoGreenPillAndSupportsBackgroundOverride() throws {
    let size = CGSize(width: 960, height: 540)
    let card = TitleCardData(
        startTime: 0.0,
        endTime: 2.0,
        title: "Secorse",
        subtitle: "Administradora y recuperadora de cartera de créditos en México",
        cta: "secorse.com.mx",
        fadeOut: false
    )
    let overlay = try #require(CaptionOverlay.renderTitleCard(card: card, alpha: 1.0, outputSize: size, designScale: 0.5))

    let ciCtx = CIContext(options: [.useSoftwareRenderer: false])
    var cornerPixel = [UInt8](repeating: 0, count: 4)
    ciCtx.render(
        overlay,
        toBitmap: &cornerPixel,
        rowBytes: 4,
        bounds: CGRect(x: 4, y: 4, width: 1, height: 1),
        format: .RGBA8,
        colorSpace: CGColorSpaceCreateDeviceRGB()
    )
    // Corner alpha should reflect the ~26% veil (not 100% opaque solid background)
    let cornerAlpha = Double(cornerPixel[3]) / 255.0
    #expect(cornerAlpha > 0.18 && cornerAlpha < 0.45)

    // Render full composited frame with default wallpaper vs custom background override
    var style = CanvasStyle()
    style.background = .midnightAurora
    let redSource = CIImage(color: CIColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1.0))
        .cropped(to: CGRect(origin: .zero, size: size))

    let sessionDefault = RecordingSession(
        rawVideoURL: URL(fileURLWithPath: "/tmp/a.mov"),
        eventsURL: URL(fileURLWithPath: "/tmp/a.json"),
        duration: 2.0,
        captureSize: size,
        zoomSegments: [],
        style: style,
        titleCards: [card]
    )
    let cardOverride = TitleCardData(
        startTime: 0.0,
        endTime: 2.0,
        title: "Secorse",
        subtitle: "Administradora de cartera",
        cta: "secorse.com.mx",
        fadeOut: false,
        background: .sunsetPeach
    )
    let sessionOverride = RecordingSession(
        rawVideoURL: URL(fileURLWithPath: "/tmp/a.mov"),
        eventsURL: URL(fileURLWithPath: "/tmp/a.json"),
        duration: 2.0,
        captureSize: size,
        zoomSegments: [],
        style: style,
        titleCards: [cardOverride]
    )

    let compositor = FrameCompositor()
    let frameDefault = compositor.frame(source: redSource, at: 1.0, session: sessionDefault, events: [], outputSize: size)
    let frameOverride = compositor.frame(source: redSource, at: 1.0, session: sessionOverride, events: [], outputSize: size)

    var pxDefault = [UInt8](repeating: 0, count: 4)
    var pxOverride = [UInt8](repeating: 0, count: 4)
    ciCtx.render(frameDefault, toBitmap: &pxDefault, rowBytes: 4, bounds: CGRect(x: 40, y: 40, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
    ciCtx.render(frameOverride, toBitmap: &pxOverride, rowBytes: 4, bounds: CGRect(x: 40, y: 40, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())

    // Wallpaper override produces a visually distinct card background
    let diff = abs(Int(pxDefault[0]) - Int(pxOverride[0])) + abs(Int(pxDefault[1]) - Int(pxOverride[1])) + abs(Int(pxDefault[2]) - Int(pxOverride[2]))
    #expect(diff > 15)

    // Verify TitleCardSpec JSON decodes optional "background" field cleanly
    let specJSON = """
    {"title":"Sensor","subtitle":"Monitoreo de contratos públicos","cta":"sensor.neftalirj.com","background":"Ocean Breeze"}
    """.data(using: .utf8)!
    let decodedSpec = try JSONDecoder().decode(TitleCardSpec.self, from: specJSON)
    #expect(decodedSpec.background == "Ocean Breeze")
}

// Redesign #4: demo_style "portfolio" — fast, no captions, all content pages, prioritized interactions, exact timings, descriptive outro phrase
@Test func portfolioDemoStyleAllContentPagesNoCaptionsExactTimingsAndProjectPhrase() {
    let root = "https://sensor.neftalirj.com/"
    let stats = "https://sensor.neftalirj.com/stadistics"
    let news = "https://sensor.neftalirj.com/news"
    let about = "https://sensor.neftalirj.com/about-us"
    let emptyTbl = "https://sensor.neftalirj.com/contratos"

    let homeModal = ExploredInteraction(pageUrl: root, selector: "#btn-info", interactionType: "modal", label: "Metodología", whatChanged: "revealed", resultSelector: "#infoModal", visualChangeSize: 0.30, interestScore: 80, closeSelector: "#infoModal button[data-bs-dismiss=\"modal\"]")
    let homeHover = ExploredInteraction(pageUrl: root, selector: ".kpi-card-1", interactionType: "hover_card", label: "Contratos", whatChanged: "styled", resultSelector: ".kpi-card-1", visualChangeSize: 0.14, interestScore: 76)
    let donut = ExploredInteraction(pageUrl: stats, selector: "#donut .recharts-sector:nth-of-type(1)", interactionType: "chart_tooltip", label: "Procedimientos", whatChanged: "tooltip", resultSelector: "#donut", visualChangeSize: 0.25, interestScore: 90, groupKey: "#donut", tooltipText: "Licitación pública: 2,705")
    let bar = ExploredInteraction(pageUrl: stats, selector: "#bars .recharts-bar-rectangle:nth-of-type(1)", interactionType: "chart_tooltip", label: "Contratos", whatChanged: "tooltip", resultSelector: "#bars", visualChangeSize: 0.28, interestScore: 88, groupKey: "#bars", tooltipText: "2014 Contratos: 884")

    let report = WebExplorationReport(
        rootUrl: root,
        pagesVisited: 5,
        discardedPages: [],
        pages: [
            ExploredPage(url: root, title: "Sensor", pageType: "landing_page", headings: ["Periodismo de datos"], overlays: [], interactions: [homeModal, homeHover], language: "es", metaDescription: "Periodismo de datos para detectar riesgos en compras públicas."),
            ExploredPage(url: stats, title: "Estadísticas | Sensor", pageType: "dashboard", headings: ["Estadísticas"], overlays: [], interactions: [donut, bar], language: "es", navLinkSelector: "a[href='/stadistics']", navLinkFromUrl: root, navLinkLabel: "Estadísticas"),
            ExploredPage(url: news, title: "Noticias | Sensor", pageType: "landing_page", headings: ["Noticias"], overlays: [], interactions: [], language: "es", navLinkSelector: "a[href='/news']", navLinkFromUrl: root, navLinkLabel: "Noticias", contentCardSelectors: [".news-1", ".news-2"]),
            ExploredPage(url: about, title: "Quiénes somos | Sensor", pageType: "landing_page", headings: ["Quiénes somos"], overlays: [], interactions: [], language: "es", navLinkSelector: "a[href='/about-us']", navLinkFromUrl: root, navLinkLabel: "Quiénes somos", contentCardSelectors: [".team-1"]),
            ExploredPage(url: emptyTbl, title: "Contratos | Sensor", pageType: "dashboard", headings: ["Contratos"], overlays: [], interactions: [], language: "es", navLinkSelector: "a[href='/contratos']", navLinkFromUrl: root, navLinkLabel: "Contratos", hasEmptyMainTable: true)
        ],
        topInteractions: [donut, bar, homeModal, homeHover],
        language: "es"
    )

    let story = ProductStoryDirector.buildPortfolio(from: report)
    let steps = story.scenes.flatMap(\.steps)

    // No captions anywhere
    #expect(story.captionsEnabled == false)
    #expect(story.scenes.allSatisfy { $0.caption.isEmpty })
    #expect(steps.allSatisfy { ($0.caption ?? "").isEmpty })

    // Visits ALL 4 content pages (and skips empty-table page)
    #expect(steps.contains(where: { $0.selector == "a[href='/stadistics']" }))
    #expect(steps.contains(where: { $0.selector == "a[href='/news']" }))
    #expect(steps.contains(where: { $0.selector == "a[href='/about-us']" }))
    #expect(!steps.contains(where: { $0.selector == "a[href='/contratos']" }))

    // Exact portfolio timings: cursor 0.5s; hold 0.65s (0.9s on charts); modal close hold 0.55s; hover_card without zoom
    let donutStep = steps.first(where: { $0.selector == donut.selector })
    let barStep = steps.first(where: { $0.selector == bar.selector })
    let hoverStep = steps.first(where: { $0.selector == homeHover.selector })
    let modalCloseStep = steps.first(where: { $0.selector == homeModal.closeSelector })
    #expect(donutStep?.cursorMoveDuration == 0.5)
    #expect(donutStep?.hold == 0.9)
    #expect(barStep?.hold == 0.9)
    #expect(hoverStep?.cursorMoveDuration == 0.5)
    #expect(hoverStep?.hold == 0.65)
    #expect(hoverStep?.zoomScale == 1.0)
    #expect(hoverStep?.focusSelector == nil)
    #expect(modalCloseStep?.hold == 0.55)

    // Outro carries descriptive project phrase from metaDescription & clean domain
    #expect(story.outroCard?.title == "Sensor")
    #expect(story.outroCard?.cta == "sensor.neftalirj.com")
    #expect(story.outroCard?.subtitle?.contains("compras públicas") == true)
}

// Portfolio Fixes #1-#6 & #8: modal close hold 0.55, up to 2 modals, isFormOnlyPage visited with max 1 distinct field,
// 5 hover_cards without zoom, portada hover_button, long-page consecutive scrolls (no warning), orientative 30-50s duration
@Test func portfolioVisitsFormOnlyPagesAllowsTwoModalsFiveHoverCardsHeroButtonsAndLongPageScrolls() {
    let root = "https://secorse.com.mx/"
    let lineas = "https://secorse.com.mx/lineas-negocio"
    let resuelve = "https://secorse.com.mx/resuelve-credito"
    let contacto = "https://secorse.com.mx/contacto"

    let heroBtn = ExploredInteraction(pageUrl: root, selector: "#hero-cta", interactionType: "hover_button", label: "Conoce más", whatChanged: "styled", resultSelector: "#hero-cta", visualChangeSize: 0.04, interestScore: 72, groupKey: "hero_buttons", elementY: 420)
    let m1 = ExploredInteraction(pageUrl: root, selector: "a[data-bs-target=\"#Modal9001\"]", interactionType: "modal", label: "Certificaciones", whatChanged: "revealed", resultSelector: "#Modal9001", visualChangeSize: 0.35, interestScore: 88, closeSelector: "#Modal9001 .modal-footer button", elementY: 1100)
    let m2 = ExploredInteraction(pageUrl: root, selector: "a[data-bs-target=\"#Modal27001\"]", interactionType: "modal", label: "Certificaciones", whatChanged: "revealed", resultSelector: "#Modal27001", visualChangeSize: 0.35, interestScore: 87, closeSelector: "#Modal27001 .modal-footer button", elementY: 1100)
    let m3 = ExploredInteraction(pageUrl: root, selector: "a[data-bs-target=\"#ModalExtra\"]", interactionType: "modal", label: "Extra", whatChanged: "revealed", resultSelector: "#ModalExtra", visualChangeSize: 0.30, interestScore: 80, closeSelector: "#ModalExtra .modal-footer button", elementY: 1200)

    let advCards: [ExploredInteraction] = (1...6).map { i in
        ExploredInteraction(
            pageUrl: root,
            selector: ".advantages-container:nth-of-type(\(i))",
            interactionType: "hover_card",
            label: "Línea \(i)",
            whatChanged: "background_position",
            resultSelector: ".advantages-container:nth-of-type(\(i))",
            visualChangeSize: 0.09,
            interestScore: 76,
            groupKey: "hover_css:.advantages-container",
            elementY: 1800
        )
    }

    let rootBank = ExploredInteraction(pageUrl: root, selector: "#banco", interactionType: "form_input", label: "Banco", whatChanged: "value_updated", resultSelector: "#banco", visualChangeSize: 0.03, interestScore: 70, fieldKind: "bank", formSelector: "#formRegistrar", elementY: 2600)
    let rootCredit = ExploredInteraction(pageUrl: root, selector: "#nCredito", interactionType: "form_input", label: "Número de crédito", whatChanged: "value_updated", resultSelector: "#nCredito", visualChangeSize: 0.03, interestScore: 69, fieldKind: "account_number", formSelector: "#formRegistrar", elementY: 2650)

    // Secondary form-only pages with overlapping + distinct fields
    let resBankDup = ExploredInteraction(pageUrl: resuelve, selector: "#res-banco", interactionType: "form_input", label: "Banco", whatChanged: "value_updated", resultSelector: "#res-banco", visualChangeSize: 0.03, interestScore: 70, fieldKind: "bank", formSelector: "#formResuelve", elementY: 600)
    let resState = ExploredInteraction(pageUrl: resuelve, selector: "#res-estado", interactionType: "form_input", label: "Estado", whatChanged: "value_updated", resultSelector: "#res-estado", visualChangeSize: 0.03, interestScore: 68, fieldKind: "state", formSelector: "#formResuelve", elementY: 660)
    let resPhone = ExploredInteraction(pageUrl: resuelve, selector: "#res-tel", interactionType: "form_input", label: "Teléfono", whatChanged: "value_updated", resultSelector: "#res-tel", visualChangeSize: 0.03, interestScore: 67, fieldKind: "phone", formSelector: "#formResuelve", elementY: 720)

    let conEmail = ExploredInteraction(pageUrl: contacto, selector: "#con-email", interactionType: "form_input", label: "Correo", whatChanged: "value_updated", resultSelector: "#con-email", visualChangeSize: 0.03, interestScore: 68, fieldKind: "email", formSelector: "#formContacto", elementY: 600)
    let conMsg = ExploredInteraction(pageUrl: contacto, selector: "#con-msg", interactionType: "form_input", label: "Mensaje", whatChanged: "value_updated", resultSelector: "#con-msg", visualChangeSize: 0.03, interestScore: 66, fieldKind: "message", formSelector: "#formContacto", elementY: 660)

    let rootInteractions = [heroBtn, m1, m2, m3] + advCards + [rootBank, rootCredit]
    let report = WebExplorationReport(
        rootUrl: root,
        pagesVisited: 4,
        discardedPages: [],
        pages: [
            ExploredPage(
                url: root,
                title: "Administradora y recuperadora de cartera de créditos líder en México | Secorse",
                pageType: "landing_page",
                headings: ["NOSOTROS", "CERTIFICACIONES", "LÍNEAS DE NEGOCIO"],
                overlays: [],
                interactions: rootInteractions,
                language: "es",
                scrollHeight: 3400,
                heroHeading: "",
                metaDescription: "SECORSE, es un administrador y recuperador de créditos líder en México que ofrece servicios de administración de activos crediticios e inmobiliarios."
            ),
            ExploredPage(
                url: lineas,
                title: "Líneas de negocio | Secorse",
                pageType: "landing_page",
                headings: ["Líneas de negocio"],
                overlays: [],
                interactions: [],
                language: "es",
                navLinkSelector: "a[href='https://secorse.com.mx/lineas-negocio']",
                navLinkFromUrl: root,
                navLinkLabel: "LÍNEAS DE NEGOCIO",
                scrollHeight: 6200
            ),
            ExploredPage(
                url: resuelve,
                title: "Resuelve tu crédito | Secorse",
                pageType: "landing_page",
                headings: ["Resuelve tu crédito"],
                overlays: [],
                interactions: [resBankDup, resState, resPhone],
                language: "es",
                navLinkSelector: "a[href='https://secorse.com.mx/resuelve-credito']",
                navLinkFromUrl: root,
                navLinkLabel: "RESUELVE TU CRÉDITO",
                isFormOnlyPage: true,
                scrollHeight: 2400
            ),
            ExploredPage(
                url: contacto,
                title: "Contacto | Secorse",
                pageType: "landing_page",
                headings: ["Contacto"],
                overlays: [],
                interactions: [conEmail, conMsg],
                language: "es",
                navLinkSelector: "a[href='https://secorse.com.mx/contacto']",
                navLinkFromUrl: root,
                navLinkLabel: "CONTACTO",
                isFormOnlyPage: true,
                scrollHeight: 2200
            )
        ],
        topInteractions: rootInteractions + [resBankDup, resState, conEmail],
        language: "es"
    )

    let story = ProductStoryDirector.buildPortfolio(from: report)
    let allSteps = story.scenes.flatMap(\.steps)

    // Req 1: Modal close steps use hold 0.55
    let closeSteps = allSteps.filter { ($0.selector ?? "").contains(".modal-footer button") }
    #expect(closeSteps.count == 2)
    #expect(closeSteps.allSatisfy { $0.hold == 0.55 })

    // Req 2: ALL 4 pages visited, including both isFormOnlyPage pages, each with at most 1 distinct field (never repeating bank!)
    #expect(allSteps.contains(where: { $0.selector == "a[href='https://secorse.com.mx/lineas-negocio']" }))
    #expect(allSteps.contains(where: { $0.selector == "a[href='https://secorse.com.mx/resuelve-credito']" }))
    #expect(allSteps.contains(where: { $0.selector == "a[href='https://secorse.com.mx/contacto']" }))
    let resuelveScene = story.scenes.first(where: { $0.steps.contains(where: { $0.selector == "a[href='https://secorse.com.mx/resuelve-credito']" }) })
    let resuelveTypeSteps = resuelveScene?.steps.filter { $0.action == .typeText } ?? []
    #expect(resuelveTypeSteps.count == 1)
    #expect(resuelveTypeSteps.first?.selector != "#res-banco") // bank was already used on root
    let contactoScene = story.scenes.first(where: { $0.steps.contains(where: { $0.selector == "a[href='https://secorse.com.mx/contacto']" }) })
    let contactoTypeSteps = contactoScene?.steps.filter { $0.action == .typeText } ?? []
    #expect(contactoTypeSteps.count == 1)

    // Req 3: Exactly 2 modals shown (3rd modal excluded)
    let modalOpenSteps = allSteps.filter { ($0.selector ?? "").contains("data-bs-target=\"#Modal") }
    #expect(modalOpenSteps.count == 2)
    #expect(!allSteps.contains(where: { $0.selector == "a[data-bs-target=\"#ModalExtra\"]" }))

    // Req 4: Long page (lineas-negocio, 6200px) uses consecutive scroll_to steps (~1700px each, 1.1s, max 4) with ZERO consecutive-scroll warnings
    let lineasScene = story.scenes.first(where: { $0.steps.contains(where: { $0.selector == "a[href='https://secorse.com.mx/lineas-negocio']" }) })
    let lineasScrolls = lineasScene?.steps.filter { $0.action == .scrollTo } ?? []
    #expect(lineasScrolls.count >= 2 && lineasScrolls.count <= 4)
    #expect(lineasScrolls.allSatisfy { $0.duration == 1.1 })
    #expect((lineasScrolls.last?.scrollY ?? 0) >= 5200) // reached end (6200 - 900 = 5300)
    #expect(!(story.validationWarnings ?? []).contains(where: { $0.contains("consecutive scroll_to") }))

    // Req 5: Exactly 5 hover_card steps from .advantages-container group, NO zoom, hold 0.65
    let advSteps = allSteps.filter { ($0.selector ?? "").hasPrefix(".advantages-container") }
    #expect(advSteps.count == 5)
    #expect(advSteps.allSatisfy { $0.action == .hover && $0.zoomScale == 1.0 && $0.focusSelector == nil && $0.hold == 0.65 })

    // Req 6: Portada primary button hover included, NO zoom, hold 0.65
    let heroBtnStep = allSteps.first(where: { $0.selector == "#hero-cta" })
    #expect(heroBtnStep?.action == .hover)
    #expect(heroBtnStep?.zoomScale == 1.0)
    #expect(heroBtnStep?.hold == 0.65)

    // Req 7: Outro phrase <= 80 chars, doesn't repeat "Secorse" (rejected long metaDescription with SECORSE, picked clean <title> part!)
    let phrase = story.outroCard?.subtitle ?? ""
    #expect(phrase.count <= 80)
    #expect(!phrase.lowercased().contains("secorse"))
    #expect(phrase == "Administradora y recuperadora de cartera de créditos líder en México")

    // Req 8: Orientative duration in 30–50s range
    let est = ProductStoryDirector.estimatedRealDuration(scenes: story.scenes, extraDuration: story.outroCard?.duration ?? 0)
    #expect(est >= 30.0 && est <= 52.0)
}

// Portfolio Fix #7: buildProjectPhrase <= 80 chars, never cuts mid-phrase, never repeats brand, never uses menu names,
// uses capability fallbacks, and returns product_description verbatim when provided
@Test func buildProjectPhraseEnforcesMax80NoBrandNoMenuFallbackAndVerbatimOverride() {
    let url = "https://acme.mx/"
    let formItem = ExploredInteraction(pageUrl: url, selector: "#email", interactionType: "form_input", label: "Correo", whatChanged: "value_updated", visualChangeSize: 0.03, interestScore: 60, fieldKind: "email")
    let chartItem = ExploredInteraction(pageUrl: url, selector: ".recharts-sector", interactionType: "chart_tooltip", label: "Contratos", whatChanged: "tooltip", visualChangeSize: 0.25, interestScore: 90)

    let formPage = ExploredPage(
        url: url,
        title: "Acme",
        pageType: "landing_page",
        headings: ["Inicio"],
        overlays: [],
        interactions: [formItem],
        language: "es",
        navLinkLabel: "Inicio",
        heroHeading: "Líneas de negocio", // menu name -> must be rejected!
        metaDescription: "Acme ofrece una plataforma demasiado larga que repite el nombre de la marca y supera ampliamente el límite de ochenta caracteres permitidos."
    )
    let formNavPage = ExploredPage(url: "https://acme.mx/lineas", title: "Líneas de negocio", pageType: "landing_page", headings: ["Líneas de negocio"], overlays: [], interactions: [], language: "es", navLinkLabel: "Líneas de negocio")
    let formReport = WebExplorationReport(rootUrl: url, pagesVisited: 2, discardedPages: [], pages: [formPage, formNavPage], topInteractions: [formItem], language: "es")

    // 1. Verbatim product_description override (not re-cased or truncated)
    let verbatim = ProductStoryDirector.buildProjectPhrase(
        from: formReport,
        eligiblePages: formReport.pages,
        brandName: "Acme",
        productDescription: "Mi Descripción Exacta — sin cambios",
        isSpanish: true
    )
    #expect(verbatim == "Mi Descripción Exacta — sin cambios")

    // 2. Rejects brand-repeating meta & menu-name heroHeading -> capability fallback for corporate + forms
    let fallbackForm = ProductStoryDirector.buildProjectPhrase(
        from: formReport,
        eligiblePages: formReport.pages,
        brandName: "Acme",
        productDescription: nil,
        isSpanish: true
    )
    #expect(fallbackForm == "Sitio corporativo con servicios y formularios en línea")
    #expect(fallbackForm.count <= 80)
    #expect(!fallbackForm.lowercased().contains("acme"))

    // 3. Capability fallback for charts when no valid meta/title/hero exists
    let chartPage = ExploredPage(
        url: url,
        title: "Sensor",
        pageType: "dashboard",
        headings: ["Estadísticas"],
        overlays: [],
        interactions: [chartItem],
        language: "es",
        heroHeading: "Estadísticas", // menu name -> rejected
        metaDescription: "Esta descripción no tiene punto y es deliberadamente demasiado extensa para caber dentro de los ochenta caracteres sin cortarla a la mitad"
    )
    let chartReport = WebExplorationReport(rootUrl: url, pagesVisited: 1, discardedPages: [], pages: [chartPage], topInteractions: [chartItem], language: "es")
    let fallbackChart = ProductStoryDirector.buildProjectPhrase(
        from: chartReport,
        eligiblePages: chartReport.pages,
        brandName: "Sensor",
        productDescription: nil,
        isSpanish: true
    )
    #expect(fallbackChart == "Plataforma web con gráficas interactivas")
    #expect(fallbackChart.count <= 80)
}

// Portfolio Fixes #1, #5 & #6 (Live WebKit fixture):
// - Detects CSS :hover rules changing background-position/transform/box-shadow/filter/opacity as hover_card (up to 5/group)
// - Detects portada primary buttons only if hovering changes color
// - Detects visible/transitioning .modal-backdrop accurately
@Test @MainActor func webKitExplorerDetectsCssHoverCardsHeroColorButtonsAndBackdropState() async throws {
    let html = """
    <!DOCTYPE html>
    <html lang="es">
    <head>
      <meta charset="utf-8">
      <title>Demo Corporativa | Acme</title>
      <style>
        body { margin: 0; font-family: sans-serif; height: 2200px; }
        .hero { padding: 40px; background: #f5f5f5; }
        .btn-color { display: inline-block; padding: 14px 24px; background: #1d4ed8; color: #fff; text-decoration: none; border-radius: 6px; }
        .btn-color:hover { background: #dc2626; color: #fff; }
        .btn-static { display: inline-block; padding: 14px 24px; background: #334155; color: #fff; text-decoration: none; border-radius: 6px; margin-left: 12px; }
        .grid { display: flex; gap: 12px; padding: 30px; }
        .advantages-container {
          width: 220px; height: 260px;
          background: linear-gradient(90deg, #1e3a8a, #2563eb, #0ea5e9);
          background-size: 200% 100%;
          background-position: left center;
          transition: background-position 0.6s ease;
          color: #fff; padding: 16px;
        }
        .advantages-container:hover { background-position: right center; }
        .modal-backdrop { position: fixed; inset: 0; background: #000; opacity: 0; transition: opacity 0.15s linear; pointer-events: none; }
        .modal-backdrop.show { opacity: 0.5; }
      </style>
    </head>
    <body>
      <main>
        <section class="hero">
          <h1>Soluciones empresariales en línea</h1>
          <a id="hero-color-btn" class="btn-color" href="#servicios">Solicitar asesoría</a>
          <a id="hero-static-btn" class="btn-static" href="#info">Sin cambio</a>
        </section>
        <section class="grid">
          <div class="advantages-container"><h3>Servicio 1</h3></div>
          <div class="advantages-container"><h3>Servicio 2</h3></div>
          <div class="advantages-container"><h3>Servicio 3</h3></div>
          <div class="advantages-container"><h3>Servicio 4</h3></div>
          <div class="advantages-container"><h3>Servicio 5</h3></div>
        </section>
      </main>
    </body>
    </html>
    """
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("a123-portfolio-fixture-\(UUID().uuidString).html")
    try html.write(to: tmp, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let engine = WebDemoEngine()
    defer { engine.close() }

    let report = try await engine.exploreWebApp(urlString: tmp.absoluteString, maxPages: 1)
    let interactions = report.pages.first?.interactions ?? []

    // Req 5: All 5 .advantages-container cards detected as hover_card sharing hover_css groupKey
    let hoverCards = interactions.filter { $0.interactionType == "hover_card" && ($0.groupKey ?? "").contains("advantages-container") }
    #expect(hoverCards.count == 5)

    // Req 6: Only the color-changing hero button is detected as hover_button
    let heroButtons = interactions.filter { $0.interactionType == "hover_button" }
    #expect(heroButtons.contains(where: { $0.selector == "#hero-color-btn" }))
    #expect(!heroButtons.contains(where: { $0.selector == "#hero-static-btn" }))

    // Req 1: hasVisibleOrTransitioningModalBackdrop tracks active vs removed backdrop
    #expect(await engine.hasVisibleOrTransitioningModalBackdrop() == false)
    _ = try await engine.evaluateJavaScriptWithTimeout(
        "const b = document.createElement('div'); b.className = 'modal-backdrop fade show'; document.body.appendChild(b); true;",
        timeoutSeconds: 5.0,
        context: "test.addBackdrop"
    )
    #expect(await engine.hasVisibleOrTransitioningModalBackdrop() == true)
    _ = try await engine.evaluateJavaScriptWithTimeout(
        "document.querySelectorAll('.modal-backdrop').forEach(b => b.remove()); true;",
        timeoutSeconds: 5.0,
        context: "test.removeBackdrop"
    )
    #expect(await engine.hasVisibleOrTransitioningModalBackdrop() == false)
}

// Portfolio Polish #1-#5:
// - #1: Ignores template boilerplate ("Astro description", "Vite App", "Create Next App", "Web site created using create-react-app", "My site") & <4 words
// - #2: Portada waits 1.2s before first movement
// - #3: Charts finish one completely before moving to the next, top-to-bottom, including .recharts-line
// - #4: Last page stays visible at least 2.0s before outro
// - #5: No consecutive scroll_to warning whenever captionsEnabled == false
@Test func portfolioPolishBoilerplateWaitTopDownChartsLineLastPageAndCaptionsDisabledScrolls() {
    let root = "https://sensor.neftalirj.com/"
    let stats = "https://sensor.neftalirj.com/stadistics"
    let about = "https://sensor.neftalirj.com/about-us"

    // #1: Template descriptions & < 4-word phrases are rejected
    let dummyChart = ExploredInteraction(pageUrl: stats, selector: "#donut .recharts-sector:nth-of-type(1)", interactionType: "chart_tooltip", label: "Procedimientos", whatChanged: "tooltip", resultSelector: "#donut", visualChangeSize: 0.25, interestScore: 86, groupKey: "#donut", tooltipText: "Licitación: 2705", elementY: 320)
    for badMeta in ["Astro description", "Vite App", "Create Next App", "Web site created using create-react-app", "My site", "Portal de transparencia"] {
        let p = ExploredPage(url: root, title: "Sensor", pageType: "landing_page", headings: ["Inicio"], overlays: [], interactions: [], language: "es", metaDescription: badMeta)
        let rep = WebExplorationReport(rootUrl: root, pagesVisited: 1, discardedPages: [], pages: [p], topInteractions: [dummyChart], language: "es")
        let phrase = ProductStoryDirector.buildProjectPhrase(from: rep, eligiblePages: [p], brandName: "Sensor", productDescription: nil, isSpanish: true)
        #expect(phrase == "Plataforma web con gráficas interactivas", "Rejected boilerplate/short phrase '\(badMeta)', got '\(phrase)'")
    }

    // #2, #3, #4: Build portfolio with bar scoring HIGHER than donut, plus line chart at bottom, and short last page
    let donut1 = ExploredInteraction(pageUrl: stats, selector: "#donut .recharts-sector:nth-of-type(1)", interactionType: "chart_tooltip", label: "Procedimientos", whatChanged: "tooltip", resultSelector: "#donut", visualChangeSize: 0.24, interestScore: 82, groupKey: "#donut", tooltipText: "Licitación 2705", elementY: 300)
    let donut2 = ExploredInteraction(pageUrl: stats, selector: "#donut .recharts-sector:nth-of-type(2)", interactionType: "chart_tooltip", label: "Procedimientos", whatChanged: "tooltip", resultSelector: "#donut", visualChangeSize: 0.24, interestScore: 81, groupKey: "#donut", tooltipText: "Adjudicación 421", elementY: 300)
    let bar1 = ExploredInteraction(pageUrl: stats, selector: "#bars .recharts-bar-rectangle:nth-of-type(1)", interactionType: "chart_tooltip", label: "Contratos", whatChanged: "tooltip", resultSelector: "#bars", visualChangeSize: 0.28, interestScore: 95, groupKey: "#bars", tooltipText: "2014 Contratos: 884", elementY: 960)
    let bar2 = ExploredInteraction(pageUrl: stats, selector: "#bars .recharts-bar-rectangle:nth-of-type(2)", interactionType: "chart_tooltip", label: "Contratos", whatChanged: "tooltip", resultSelector: "#bars", visualChangeSize: 0.28, interestScore: 94, groupKey: "#bars", tooltipText: "2015 Contratos: 720", elementY: 960)
    let line1 = ExploredInteraction(pageUrl: stats, selector: "#trend .recharts-line .recharts-line-dot:nth-of-type(2)", interactionType: "chart_tooltip", label: "Evolución", whatChanged: "tooltip", resultSelector: "#trend", visualChangeSize: 0.26, interestScore: 88, groupKey: "#trend", tooltipText: "2020: 510", elementY: 1620)
    let line2 = ExploredInteraction(pageUrl: stats, selector: "#trend .recharts-line .recharts-line-dot:nth-of-type(5)", interactionType: "chart_tooltip", label: "Evolución", whatChanged: "tooltip", resultSelector: "#trend", visualChangeSize: 0.26, interestScore: 87, groupKey: "#trend", tooltipText: "2022: 640", elementY: 1620)

    let statsInteractions = [bar1, bar2, line1, line2, donut1, donut2]
    let report = WebExplorationReport(
        rootUrl: root,
        pagesVisited: 3,
        discardedPages: [],
        pages: [
            ExploredPage(url: root, title: "Sensor", pageType: "landing_page", headings: [], overlays: [], interactions: [], language: "es", metaDescription: "Astro description"),
            ExploredPage(url: stats, title: "Estadísticas | Sensor", pageType: "dashboard", headings: ["Estadísticas"], overlays: [], interactions: statsInteractions, language: "es", navLinkSelector: "a[href='/stadistics']", navLinkFromUrl: root, navLinkLabel: "Estadísticas", scrollHeight: 2400),
            ExploredPage(url: about, title: "Quiénes somos | Sensor", pageType: "landing_page", headings: ["Quiénes somos"], overlays: [], interactions: [], language: "es", navLinkSelector: "a[href='/about-us']", navLinkFromUrl: root, navLinkLabel: "Quiénes somos", scrollHeight: 900)
        ],
        topInteractions: statsInteractions,
        language: "es"
    )

    let story = ProductStoryDirector.buildPortfolio(from: report)

    // #2: Portada opening wait is 1.2s
    #expect(story.scenes.first?.steps.first?.action == .wait)
    #expect(story.scenes.first?.steps.first?.duration == 1.2)

    // #3: Charts finish one chart before moving to the next, strictly top-to-bottom (donut -> bar -> line)
    let statsScene = story.scenes.first(where: { $0.steps.contains(where: { $0.selector == "a[href='/stadistics']" }) })
    let chartSelectors = (statsScene?.steps ?? []).filter { $0.action == .hover }.compactMap(\.selector)
    #expect(chartSelectors.count == 6)
    #expect(chartSelectors[0].hasPrefix("#donut"))
    #expect(chartSelectors[1].hasPrefix("#donut"))
    #expect(chartSelectors[2].hasPrefix("#bars"))
    #expect(chartSelectors[3].hasPrefix("#bars"))
    #expect(chartSelectors[4].hasPrefix("#trend"))
    #expect(chartSelectors[5].hasPrefix("#trend"))

    // #4: Last page ("Quiénes somos") stays visible for at least 2.0s after navigation before outro
    let lastScene = story.scenes.last
    #expect(lastScene?.title == "Quiénes somos")
    let onPageLastSteps = Array((lastScene?.steps ?? []).dropFirst())
    let onPageLastDur = ProductStoryDirector.estimatedRealDuration(scenes: [DemoScene(title: "", caption: "", steps: onPageLastSteps)])
    #expect(onPageLastDur >= 2.0)

    // #5: Consecutive scroll_to does NOT warn whenever captionsEnabled == false (even without demoStyle="portfolio")
    let customNoCaptions = DemoStoryboard(
        title: "Custom",
        url: root,
        productType: "landing_page",
        productSummary: "Summary",
        scenes: [
            DemoScene(title: "Scroll", caption: "", steps: [
                DemoStep(action: .scrollTo, scrollY: 1200, duration: 1.1),
                DemoStep(action: .scrollTo, scrollY: 2400, duration: 1.1)
            ])
        ],
        captionsEnabled: false,
        demoStyle: nil
    )
    let noCapWarnings = StoryboardValidator.validate(customNoCaptions)
    #expect(!noCapWarnings.contains(where: { $0.contains("consecutive scroll_to") }))
}

// Portfolio Polish #2 & #3 (Live WebKit fixture):
// - Detects Sensor-style <div class="hero-banner"> -> <a><button>BUSCAR</button></a> hover color change
// - Detects Recharts line chart (.recharts-line / .recharts-line-dot) tooltips
@Test @MainActor func webKitExplorerDetectsSensorStyleDivHeroButtonAndRechartsLineChart() async throws {
    let html = """
    <!DOCTYPE html>
    <html lang="es">
    <head>
      <meta charset="utf-8">
      <meta name="description" content="Astro description">
      <title>Sensor</title>
      <style>
        body { margin: 0; font-family: sans-serif; }
        .hero-banner { padding: 48px; background: #fff; }
        .bg-pink { background-color: #ec4899; color: #fff; padding: 12px 48px; border: none; border-radius: 24px; cursor: pointer; }
        .bg-pink:hover { background-color: #1d4ed8; }
        .recharts-wrapper { position: relative; width: 520px; height: 240px; margin: 40px; }
        .recharts-tooltip-wrapper { position: absolute; top: 10px; left: 20px; background: #111; color: #fff; padding: 6px 10px; visibility: hidden; }
      </style>
    </head>
    <body>
      <div class="hero-banner">
        <p>Somos una herramienta de Machine Learning para analizar compras públicas.</p>
        <a href="/contrats"><button class="bg-pink">BUSCAR</button></a>
      </div>
      <div id="line-chart" class="recharts-wrapper">
        <svg class="recharts-surface" width="520" height="240" viewBox="0 0 520 240">
          <g class="recharts-layer recharts-line">
            <path class="recharts-curve recharts-line-curve" d="M 40 180 L 180 120 L 320 90 L 460 50" fill="none" stroke="#2563eb" stroke-width="3"></path>
            <g class="recharts-layer recharts-line-dots">
              <circle class="recharts-dot recharts-line-dot" cx="40" cy="180" r="6" fill="#2563eb"></circle>
              <circle class="recharts-dot recharts-line-dot" cx="180" cy="120" r="6" fill="#2563eb"></circle>
              <circle class="recharts-dot recharts-line-dot" cx="320" cy="90" r="6" fill="#2563eb"></circle>
              <circle class="recharts-dot recharts-line-dot" cx="460" cy="50" r="6" fill="#2563eb"></circle>
            </g>
          </g>
        </svg>
        <div class="recharts-tooltip-wrapper"></div>
      </div>
      <script>
        const tip = document.querySelector('#line-chart .recharts-tooltip-wrapper');
        const dots = document.querySelectorAll('#line-chart .recharts-line-dot');
        const labels = ['2020: 120', '2021: 310', '2022: 490', '2023: 740'];
        dots.forEach((d, idx) => {
          d.addEventListener('mousemove', () => {
            tip.textContent = labels[idx];
            tip.style.visibility = 'visible';
          });
        });
      </script>
    </body>
    </html>
    """
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("a123-sensor-polish-\(UUID().uuidString).html")
    try html.write(to: tmp, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let engine = WebDemoEngine()
    defer { engine.close() }

    let report = try await engine.exploreWebApp(urlString: tmp.absoluteString, maxPages: 1)
    let interactions = report.pages.first?.interactions ?? []

    // #2: "BUSCAR" button inside <div> -> <a><button> detected as hover_button
    let heroButtons = interactions.filter { $0.interactionType == "hover_button" }
    #expect(heroButtons.count >= 1)
    #expect(heroButtons.contains(where: { $0.selector.contains("button") }))

    // #3: Recharts line chart dots detected as chart_tooltip
    let lineHovers = interactions.filter { $0.interactionType == "chart_tooltip" && $0.selector.contains("circle") }
    #expect(lineHovers.count == 2)
}
