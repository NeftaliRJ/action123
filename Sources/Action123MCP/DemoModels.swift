import Foundation
import CoreGraphics

public struct LoginPlan: Codable, Sendable {
    public var loginUrl: String?
    public var usernameSelector: String?
    public var passwordSelector: String?
    public var submitSelector: String?
    public var usernameSecret: String?
    public var passwordSecret: String?
    public var waitAfterLoginSeconds: Double?

    public init(
        loginUrl: String? = nil,
        usernameSelector: String? = nil,
        passwordSelector: String? = nil,
        submitSelector: String? = nil,
        usernameSecret: String? = nil,
        passwordSecret: String? = nil,
        waitAfterLoginSeconds: Double? = nil
    ) {
        self.loginUrl = loginUrl
        self.usernameSelector = usernameSelector
        self.passwordSelector = passwordSelector
        self.submitSelector = submitSelector
        self.usernameSecret = usernameSecret
        self.passwordSecret = passwordSecret
        self.waitAfterLoginSeconds = waitAfterLoginSeconds
    }
}

public struct InspectedElement: Codable, Sendable {
    public let tag: String
    public let role: String
    public let text: String
    public let selector: String
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
}

public struct WebInspectionReport: Codable, Sendable {
    public let url: String
    public let title: String
    public let pageType: String
    public let authDetected: Bool
    public let viewportWidth: Double
    public let viewportHeight: Double
    public let scrollHeight: Double
    public let headings: [String]
    public let navigationItems: [InspectedElement]
    public let primaryActions: [InspectedElement]
    public let dashboardWidgets: [InspectedElement]
    public let overlays: [InspectedElement]?
    public let visibilityState: String?
    public let language: String?
    public let primaryCtaText: String?
    public let heroHeading: String?
    public let metaDescription: String?
}

public struct ExploredInteraction: Codable, Sendable {
    public let pageUrl: String
    public let selector: String
    public let interactionType: String
    public let label: String
    public let whatChanged: String
    public let resultSelector: String?
    public let visualChangeSize: Double
    public let interestScore: Double
    public let fieldKind: String?
    public let formSelector: String?
    public let closeSelector: String?
    public let groupKey: String?
    public let tooltipText: String?
    public let sectionHeading: String?
    public let elementY: Double?

    enum CodingKeys: String, CodingKey {
        case pageUrl = "page_url"
        case selector
        case interactionType = "type"
        case label
        case whatChanged = "what_changed"
        case resultSelector = "result_selector"
        case visualChangeSize = "visual_change_size"
        case interestScore = "interest_score"
        case fieldKind = "field_kind"
        case formSelector = "form_selector"
        case closeSelector = "close_selector"
        case groupKey = "group_key"
        case tooltipText = "tooltip_text"
        case sectionHeading = "section_heading"
        case elementY = "element_y"
    }

    public init(
        pageUrl: String,
        selector: String,
        interactionType: String,
        label: String,
        whatChanged: String,
        resultSelector: String? = nil,
        visualChangeSize: Double,
        interestScore: Double,
        fieldKind: String? = nil,
        formSelector: String? = nil,
        closeSelector: String? = nil,
        groupKey: String? = nil,
        tooltipText: String? = nil,
        sectionHeading: String? = nil,
        elementY: Double? = nil
    ) {
        self.pageUrl = pageUrl
        self.selector = selector
        self.interactionType = interactionType
        self.label = label
        self.whatChanged = whatChanged
        self.resultSelector = resultSelector
        self.visualChangeSize = visualChangeSize
        self.interestScore = interestScore
        self.fieldKind = fieldKind
        self.formSelector = formSelector
        self.closeSelector = closeSelector
        self.groupKey = groupKey
        self.tooltipText = tooltipText
        self.sectionHeading = sectionHeading
        self.elementY = elementY
    }
}

public struct ExploredPage: Codable, Sendable {
    public let url: String
    public let title: String
    public let pageType: String
    public let headings: [String]
    public let overlays: [InspectedElement]
    public let interactions: [ExploredInteraction]
    public let language: String?
    public let navLinkSelector: String?
    public let navLinkFromUrl: String?
    public let navLinkLabel: String?
    public let primaryCtaText: String?
    public let hasEmptyMainTable: Bool?
    public let isFormOnlyPage: Bool?
    public let contentCardSelectors: [String]?
    public let scrollHeight: Double?
    public let heroHeading: String?
    public let metaDescription: String?

    public init(
        url: String,
        title: String,
        pageType: String,
        headings: [String],
        overlays: [InspectedElement],
        interactions: [ExploredInteraction],
        language: String? = nil,
        navLinkSelector: String? = nil,
        navLinkFromUrl: String? = nil,
        navLinkLabel: String? = nil,
        primaryCtaText: String? = nil,
        hasEmptyMainTable: Bool? = nil,
        isFormOnlyPage: Bool? = nil,
        contentCardSelectors: [String]? = nil,
        scrollHeight: Double? = nil,
        heroHeading: String? = nil,
        metaDescription: String? = nil
    ) {
        self.url = url
        self.title = title
        self.pageType = pageType
        self.headings = headings
        self.overlays = overlays
        self.interactions = interactions
        self.language = language
        self.navLinkSelector = navLinkSelector
        self.navLinkFromUrl = navLinkFromUrl
        self.navLinkLabel = navLinkLabel
        self.primaryCtaText = primaryCtaText
        self.hasEmptyMainTable = hasEmptyMainTable
        self.isFormOnlyPage = isFormOnlyPage
        self.contentCardSelectors = contentCardSelectors
        self.scrollHeight = scrollHeight
        self.heroHeading = heroHeading
        self.metaDescription = metaDescription
    }
}

public struct WebExplorationReport: Codable, Sendable {
    public let rootUrl: String
    public let pagesVisited: Int
    public let discardedPages: [String]
    public let pages: [ExploredPage]
    public let topInteractions: [ExploredInteraction]
    public let language: String?

    public init(
        rootUrl: String,
        pagesVisited: Int,
        discardedPages: [String],
        pages: [ExploredPage],
        topInteractions: [ExploredInteraction],
        language: String? = nil
    ) {
        self.rootUrl = rootUrl
        self.pagesVisited = pagesVisited
        self.discardedPages = discardedPages
        self.pages = pages
        self.topInteractions = topInteractions
        self.language = language
    }
}

public struct MotionConfig: Codable, Sendable {
    public var cursorMoveDuration: Double
    public var zoomDelay: Double
    public var zoomInDuration: Double
    public var zoomOutDuration: Double
    public var minHold: Double
    public var zoomScale: Double

    enum CodingKeys: String, CodingKey {
        case cursorMoveDuration = "cursor_move_duration"
        case zoomDelay = "zoom_delay"
        case zoomInDuration = "zoom_in_duration"
        case zoomOutDuration = "zoom_out_duration"
        case minHold = "min_hold"
        case zoomScale = "zoom_scale"
    }

    public init(
        cursorMoveDuration: Double = 0.8,
        zoomDelay: Double = 0.15,
        zoomInDuration: Double = 0.7,
        zoomOutDuration: Double = 0.6,
        minHold: Double = 0.8,
        zoomScale: Double = 1.5
    ) {
        self.cursorMoveDuration = cursorMoveDuration
        self.zoomDelay = zoomDelay
        self.zoomInDuration = zoomInDuration
        self.zoomOutDuration = zoomOutDuration
        self.minHold = minHold
        self.zoomScale = zoomScale
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.cursorMoveDuration = try c.decodeIfPresent(Double.self, forKey: .cursorMoveDuration) ?? 0.8
        self.zoomDelay = try c.decodeIfPresent(Double.self, forKey: .zoomDelay) ?? 0.15
        self.zoomInDuration = try c.decodeIfPresent(Double.self, forKey: .zoomInDuration) ?? 0.7
        self.zoomOutDuration = try c.decodeIfPresent(Double.self, forKey: .zoomOutDuration) ?? 0.6
        self.minHold = try c.decodeIfPresent(Double.self, forKey: .minHold) ?? 0.8
        self.zoomScale = try c.decodeIfPresent(Double.self, forKey: .zoomScale) ?? 1.5
    }
}

public struct TitleCardSpec: Codable, Sendable {
    public var title: String
    public var subtitle: String?
    public var cta: String?
    public var logoPath: String?
    public var duration: Double?
    public var background: String?

    enum CodingKeys: String, CodingKey {
        case title
        case subtitle
        case cta
        case logoPath = "logo_path"
        case duration
        case background
    }

    public init(
        title: String,
        subtitle: String? = nil,
        cta: String? = nil,
        logoPath: String? = nil,
        duration: Double? = 2.0,
        background: String? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.cta = cta
        self.logoPath = logoPath
        self.duration = duration
        self.background = background
    }
}

public struct DemoStep: Codable, Sendable {
    public enum Action: String, Codable, Sendable {
        case scrollTo = "scroll_to"
        case hover
        case click
        case typeText = "type_text"
        case typeSecret = "type_secret"
        case selectOption = "select_option"
        case pressKey = "press_key"
        case drag
        case waitFor = "wait_for"
        case goBack = "go_back"
        case navigate
        case wait
    }

    public var action: Action
    public var selector: String?
    public var focusSelector: String?
    public var targetSelector: String?
    public var url: String?
    public var scrollY: Double?
    public var text: String?
    public var value: String?
    public var key: String?
    public var secretKey: String?
    public var deltaX: Double?
    public var deltaY: Double?
    public var timeout: Double?
    public var allowSubmit: Bool?
    public var caption: String?
    public var cursorMoveDuration: Double?
    public var zoomDelay: Double?
    public var zoomInDuration: Double?
    public var zoomOutDuration: Double?
    public var hold: Double?
    public var zoomScale: Double?
    public var duration: Double

    public init(
        action: Action,
        selector: String? = nil,
        focusSelector: String? = nil,
        targetSelector: String? = nil,
        url: String? = nil,
        scrollY: Double? = nil,
        text: String? = nil,
        value: String? = nil,
        key: String? = nil,
        secretKey: String? = nil,
        deltaX: Double? = nil,
        deltaY: Double? = nil,
        timeout: Double? = nil,
        allowSubmit: Bool? = nil,
        caption: String? = nil,
        cursorMoveDuration: Double? = nil,
        zoomDelay: Double? = nil,
        zoomInDuration: Double? = nil,
        zoomOutDuration: Double? = nil,
        hold: Double? = nil,
        zoomScale: Double? = nil,
        duration: Double = 1.5
    ) {
        self.action = action
        self.selector = selector
        self.focusSelector = focusSelector
        self.targetSelector = targetSelector
        self.url = url
        self.scrollY = scrollY
        self.text = text
        self.value = value
        self.key = key
        self.secretKey = secretKey
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.timeout = timeout
        self.allowSubmit = allowSubmit
        self.caption = caption
        self.cursorMoveDuration = cursorMoveDuration
        self.zoomDelay = zoomDelay
        self.zoomInDuration = zoomInDuration
        self.zoomOutDuration = zoomOutDuration
        self.hold = hold
        self.zoomScale = zoomScale
        self.duration = duration
    }
}

public struct DemoScene: Codable, Sendable {
    public var title: String
    public var caption: String
    public var steps: [DemoStep]

    public init(title: String, caption: String, steps: [DemoStep]) {
        self.title = title
        self.caption = caption
        self.steps = steps
    }
}

public struct DemoStoryboard: Codable, Sendable {
    public var title: String
    public var url: String
    public var productType: String
    public var productSummary: String
    public var scenes: [DemoScene]
    public var introCard: TitleCardSpec?
    public var outroCard: TitleCardSpec?
    public var validationWarnings: [String]?
    public var captionsEnabled: Bool?
    public var demoStyle: String?

    public init(
        title: String,
        url: String,
        productType: String,
        productSummary: String,
        scenes: [DemoScene],
        introCard: TitleCardSpec? = nil,
        outroCard: TitleCardSpec? = nil,
        validationWarnings: [String]? = nil,
        captionsEnabled: Bool? = nil,
        demoStyle: String? = nil
    ) {
        self.title = title
        self.url = url
        self.productType = productType
        self.productSummary = productSummary
        self.scenes = scenes
        self.introCard = introCard
        self.outroCard = outroCard
        self.validationWarnings = validationWarnings
        self.captionsEnabled = captionsEnabled
        self.demoStyle = demoStyle
    }
}
