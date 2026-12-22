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
}

public struct DemoStep: Codable, Sendable {
    public enum Action: String, Codable, Sendable {
        case scrollTo = "scroll_to"
        case hover
        case click
        case typeText = "type_text"
        case typeSecret = "type_secret"
        case wait
    }

    public var action: Action
    public var selector: String?
    public var scrollY: Double?
    public var text: String?
    public var secretKey: String?
    public var zoomScale: Double?
    public var duration: Double

    public init(
        action: Action,
        selector: String? = nil,
        scrollY: Double? = nil,
        text: String? = nil,
        secretKey: String? = nil,
        zoomScale: Double? = nil,
        duration: Double = 1.5
    ) {
        self.action = action
        self.selector = selector
        self.scrollY = scrollY
        self.text = text
        self.secretKey = secretKey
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

    public init(
        title: String,
        url: String,
        productType: String,
        productSummary: String,
        scenes: [DemoScene]
    ) {
        self.title = title
        self.url = url
        self.productType = productType
        self.productSummary = productSummary
        self.scenes = scenes
    }
}
