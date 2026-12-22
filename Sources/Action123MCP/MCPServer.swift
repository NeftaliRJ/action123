import Foundation
import Action123Core

/// Standard MCP (Model Context Protocol) stdio JSON-RPC 2.0 server for Action123.
final class MCPServer: @unchecked Sendable {
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    func run() async {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let data = trimmed.data(using: .utf8),
                  let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            await handle(request: req)
        }
    }

    private func handle(request: [String: Any]) async {
        let id = request["id"]
        guard let method = request["method"] as? String else { return }
        let params = request["params"] as? [String: Any] ?? [:]

        // Notifications have no id and require no response
        if id == nil {
            return
        }

        do {
            let result: Any
            switch method {
            case "initialize":
                result = [
                    "protocolVersion": "2024-11-05",
                    "capabilities": [
                        "tools": ["listChanged": false],
                        "prompts": ["listChanged": false]
                    ],
                    "serverInfo": [
                        "name": "action123-mcp",
                        "version": "0.1.0"
                    ]
                ]
            case "ping":
                result = [String: Any]()
            case "tools/list":
                result = ["tools": toolDefinitions()]
            case "tools/call":
                result = try await callTool(params: params)
            case "prompts/list":
                result = ["prompts": promptDefinitions()]
            case "prompts/get":
                result = try getPrompt(params: params)
            default:
                sendError(id: id, code: -32601, message: "Method not found: \(method)")
                return
            }
            sendResponse(id: id, result: result)
        } catch {
            sendError(id: id, code: -32000, message: error.localizedDescription)
        }
    }

    private func callTool(params: [String: Any]) async throws -> [String: Any] {
        guard let name = params["name"] as? String else {
            throw NSError(domain: "Action123MCP", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing tool name."])
        }
        let args = params["arguments"] as? [String: Any] ?? [:]

        do {
            let text: String
            switch name {
            case "manage_demo_secrets":
                text = try handleSecrets(args: args)
            case "configure_output_directory":
                text = try handleOutputConfig(args: args)
            case "inspect_web_target":
                text = try await handleInspectWeb(args: args)
            case "generate_demo_storyboard":
                text = try await handleGenerateStoryboard(args: args)
            case "generate_demo_video":
                text = try await handleGenerateDemoVideo(args: args)
            case "generate_demo_cover":
                text = try await handleGenerateDemoCover(args: args)
            case "record_screen_demo":
                text = try await handleRecordScreenDemo(args: args)
            default:
                throw NSError(domain: "Action123MCP", code: 2, userInfo: [NSLocalizedDescriptionKey: "Unknown tool: \(name)"])
            }
            return [
                "content": [["type": "text", "text": text]],
                "isError": false
            ]
        } catch {
            return [
                "content": [["type": "text", "text": "Error: \(error.localizedDescription)"]],
                "isError": true
            ]
        }
    }

    // MARK: - Tool Handlers

    private func handleSecrets(args: [String: Any]) throws -> String {
        let action = (args["action"] as? String) ?? "list"
        switch action {
        case "list":
            let keys = SecretsStore.listKeys()
            return jsonString(["keys": keys, "storage": "macOS Keychain (com.action123.mcp.secrets)"])
        case "set":
            guard let key = args["key"] as? String, !key.isEmpty,
                  let value = args["value"] as? String else {
                throw NSError(domain: "Action123MCP", code: 3, userInfo: [NSLocalizedDescriptionKey: "Both 'key' and 'value' are required for action='set'."])
            }
            try SecretsStore.set(key: key, value: value)
            return jsonString(["status": "stored", "key": key])
        case "delete":
            guard let key = args["key"] as? String, !key.isEmpty else {
                throw NSError(domain: "Action123MCP", code: 4, userInfo: [NSLocalizedDescriptionKey: "'key' is required for action='delete'."])
            }
            SecretsStore.delete(key: key)
            return jsonString(["status": "deleted", "key": key])
        default:
            throw NSError(domain: "Action123MCP", code: 5, userInfo: [NSLocalizedDescriptionKey: "Unsupported action: \(action)"])
        }
    }

    private func handleOutputConfig(args: [String: Any]) throws -> String {
        let action = (args["action"] as? String) ?? "get"
        switch action {
        case "get":
            let dir = OutputConfig.currentBaseDirectory()
            return jsonString([
                "base_directory": dir.path,
                "env_override": ProcessInfo.processInfo.environment["ACTION123_OUTPUT_DIR"] ?? ""
            ])
        case "set":
            guard let path = args["output_dir"] as? String, !path.isEmpty else {
                throw NSError(domain: "Action123MCP", code: 12, userInfo: [NSLocalizedDescriptionKey: "'output_dir' is required for action='set'."])
            }
            let url = try OutputConfig.setBaseDirectory(path)
            return jsonString(["status": "updated", "base_directory": url.path])
        default:
            throw NSError(domain: "Action123MCP", code: 13, userInfo: [NSLocalizedDescriptionKey: "Unsupported action: \(action)"])
        }
    }

    private func handleInspectWeb(args: [String: Any]) async throws -> String {
        guard let url = args["url"] as? String else {
            throw NSError(domain: "Action123MCP", code: 6, userInfo: [NSLocalizedDescriptionKey: "'url' is required."])
        }
        let login = parseLogin(args["login"])
        let report = try await MainActor.run { () -> Task<WebInspectionReport, Error> in
            let engine = WebDemoEngine()
            return Task { @MainActor in
                try await engine.inspect(urlString: url, login: login)
            }
        }.value
        return encodeJSON(report)
    }

    private func handleGenerateStoryboard(args: [String: Any]) async throws -> String {
        guard let url = args["url"] as? String else {
            throw NSError(domain: "Action123MCP", code: 7, userInfo: [NSLocalizedDescriptionKey: "'url' is required."])
        }
        let description = args["product_description"] as? String
        let style = (args["demo_style"] as? String) ?? "auto"
        let duration = (args["duration_seconds"] as? Double) ?? 16.0
        let login = parseLogin(args["login"])

        let storyboard = try await MainActor.run { () -> Task<DemoStoryboard, Error> in
            let engine = WebDemoEngine()
            return Task { @MainActor in
                let report = try await engine.inspect(urlString: url, login: login)
                return engine.generateStoryboard(
                    from: report,
                    productDescription: description,
                    demoStyle: style,
                    targetDuration: duration
                )
            }
        }.value
        return encodeJSON(storyboard)
    }

    private func handleGenerateDemoVideo(args: [String: Any]) async throws -> String {
        guard let url = args["url"] as? String else {
            throw NSError(domain: "Action123MCP", code: 8, userInfo: [NSLocalizedDescriptionKey: "'url' is required."])
        }
        let dest = try OutputConfig.resolveDestination(
            explicitOutputPath: args["output_path"] as? String,
            outputDirOverride: args["output_dir"] as? String,
            projectName: args["project_name"] as? String,
            urlString: url,
            prefix: "demo",
            fileExtension: "mp4"
        )
        let destinationURL = dest.fileURL
        let login = parseLogin(args["login"])
        let description = args["product_description"] as? String
        let demoStyle = (args["demo_style"] as? String) ?? "auto"
        let duration = (args["duration_seconds"] as? Double) ?? 16.0
        let style = parseCanvasStyle(args["style"] as? [String: Any], resolution: args["resolution"] as? String)

        let customStoryboard: DemoStoryboard?
        if let sbDict = args["storyboard"] as? [String: Any],
           let sbData = try? JSONSerialization.data(withJSONObject: sbDict) {
            customStoryboard = try? JSONDecoder().decode(DemoStoryboard.self, from: sbData)
        } else {
            customStoryboard = nil
        }

        let result = try await MainActor.run { () -> Task<(outputURL: URL, duration: Double, zoomCount: Int), Error> in
            let engine = WebDemoEngine()
            return Task { @MainActor in
                let storyboard: DemoStoryboard
                if let customStoryboard {
                    storyboard = customStoryboard
                } else {
                    let report = try await engine.inspect(urlString: url, login: login)
                    storyboard = engine.generateStoryboard(
                        from: report,
                        productDescription: description,
                        demoStyle: demoStyle,
                        targetDuration: duration
                    )
                }
                return try await engine.recordDemo(
                    storyboard: storyboard,
                    login: login,
                    destinationURL: destinationURL,
                    style: style
                )
            }
        }.value

        return jsonString([
            "status": "exported",
            "project_dir": dest.projectDir.path,
            "output_path": result.outputURL.path,
            "duration_seconds": result.duration,
            "auto_zoom_segments": result.zoomCount,
            "resolution": "\(Int(style.outputSize.width))x\(Int(style.outputSize.height))",
            "fps": 60
        ])
    }

    private func handleGenerateDemoCover(args: [String: Any]) async throws -> String {
        guard let url = args["url"] as? String else {
            throw NSError(domain: "Action123MCP", code: 9, userInfo: [NSLocalizedDescriptionKey: "'url' is required."])
        }
        let dest = try OutputConfig.resolveDestination(
            explicitOutputPath: args["output_path"] as? String,
            outputDirOverride: args["output_dir"] as? String,
            projectName: args["project_name"] as? String,
            urlString: url,
            prefix: "cover",
            fileExtension: "png"
        )
        let destinationURL = dest.fileURL
        let login = parseLogin(args["login"])
        let scrollY = (args["scroll_y"] as? Double) ?? 0
        let style = parseCanvasStyle(args["style"] as? [String: Any], resolution: args["resolution"] as? String)

        let result = try await MainActor.run { () -> Task<(outputURL: URL, size: CGSize), Error> in
            let engine = WebDemoEngine()
            return Task { @MainActor in
                try await engine.captureCoverImage(
                    urlString: url,
                    login: login,
                    scrollY: scrollY,
                    destinationURL: destinationURL,
                    style: style
                )
            }
        }.value

        return jsonString([
            "status": "exported",
            "project_dir": dest.projectDir.path,
            "output_path": result.outputURL.path,
            "resolution": "\(Int(result.size.width))x\(Int(result.size.height))",
            "format": "png"
        ])
    }

    private func handleRecordScreenDemo(args: [String: Any]) async throws -> String {
        let duration = max(1.0, min((args["duration_seconds"] as? Double) ?? 8.0, 120.0))
        let dest = try OutputConfig.resolveDestination(
            explicitOutputPath: args["output_path"] as? String,
            outputDirOverride: args["output_dir"] as? String,
            projectName: args["project_name"] as? String,
            urlString: nil,
            prefix: "screen",
            fileExtension: "mp4"
        )
        let destinationURL = dest.fileURL
        let style = parseCanvasStyle(args["style"] as? [String: Any], resolution: args["resolution"] as? String)

        let session = try await MainActor.run { () -> Task<RecordingSession, Error> in
            let recorder = ScreenRecorder()
            return Task { @MainActor in
                let content = try await recorder.fetchShareableContent()
                guard let display = content.displays.first else {
                    throw RecorderError.noDisplayAvailable
                }
                try await recorder.startRecording(display: display, showSystemCursor: false)
                try await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
                var rec = try await recorder.stopRecording()
                rec.style = style
                return rec
            }
        }.value

        let eventsData = try Data(contentsOf: session.eventsURL)
        let events = try JSONDecoder().decode([CursorEvent].self, from: eventsData)
        let exporter = VideoExporter()
        try await exporter.export(
            session: session,
            events: events,
            destinationURL: destinationURL,
            outputSize: style.outputSize,
            format: .h264
        ) { _ in }

        return jsonString([
            "status": "exported",
            "project_dir": dest.projectDir.path,
            "output_path": destinationURL.path,
            "duration_seconds": session.duration,
            "auto_zoom_segments": session.zoomSegments.count,
            "resolution": "\(Int(style.outputSize.width))x\(Int(style.outputSize.height))",
            "fps": 60
        ])
    }

    // MARK: - Helpers

    private func parseLogin(_ raw: Any?) -> LoginPlan? {
        guard let dict = raw as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        return try? JSONDecoder().decode(LoginPlan.self, from: data)
    }

    private func parseCanvasStyle(_ dict: [String: Any]?, resolution: String?) -> CanvasStyle {
        var style = CanvasStyle()
        if let res = resolution?.lowercased(), res == "1080p" {
            style.activeResolution = .hd1080p
        } else {
            style.activeResolution = .uhd4K
        }
        if let bg = dict?["background"] as? String,
           let preset = CanvasStyle.BackgroundPreset(rawValue: bg) {
            style.background = preset
        }
        if let ratio = dict?["aspect_ratio"] as? String {
            switch ratio {
            case "9:16": style.aspectRatio = .vertical9x16
            case "1:1": style.aspectRatio = .square1x1
            case "4:5": style.aspectRatio = .portrait4x5
            default: style.aspectRatio = .landscape16x9
            }
        }
        if let padding = dict?["padding"] as? Double {
            style.padding = padding
        }
        if let cornerRadius = dict?["corner_radius"] as? Double {
            style.cornerRadius = cornerRadius
        }
        if let shadowRadius = dict?["shadow_radius"] as? Double {
            style.shadowRadius = shadowRadius
        }
        return style
    }

    private func encodeJSON<T: Encodable>(_ value: T) -> String {
        guard let data = try? encoder.encode(value),
              let str = String(data: data, encoding: .utf8) else { return "{}" }
        return str
    }

    private func jsonString(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else { return "{}" }
        return str
    }

    private func sendResponse(id: Any?, result: Any) {
        var payload: [String: Any] = ["jsonrpc": "2.0", "result": result]
        if let id { payload["id"] = id }
        writeLine(payload)
    }

    private func sendError(id: Any?, code: Int, message: String) {
        var payload: [String: Any] = [
            "jsonrpc": "2.0",
            "error": ["code": code, "message": message]
        ]
        if let id { payload["id"] = id }
        writeLine(payload)
    }

    private func writeLine(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let line = String(data: data, encoding: .utf8) else { return }
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    // MARK: - MCP Tool Schemas

    private func toolDefinitions() -> [[String: Any]] {
        [
            [
                "name": "manage_demo_secrets",
                "description": "Manage login credentials in macOS Keychain for authenticated demo recordings without exposing secret values to the model.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "enum": ["list", "set", "delete"]],
                        "key": ["type": "string", "description": "Secret identifier, e.g. DEMO_EMAIL or DEMO_PASSWORD"],
                        "value": ["type": "string", "description": "Secret value (only for action='set')"]
                    ],
                    "required": ["action"]
                ]
            ],
            [
                "name": "configure_output_directory",
                "description": "Get or set the default base directory where per-project folders (videos and cover images) are saved. Can also be overridden via ACTION123_OUTPUT_DIR env var.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "enum": ["get", "set"]],
                        "output_dir": ["type": "string", "description": "Base folder path when action='set'"]
                    ],
                    "required": ["action"]
                ]
            ],
            [
                "name": "inspect_web_target",
                "description": "Inspect a landing page or web dashboard using WebKit (persisting logged-in session cookies or using Keychain secrets) to discover headings, navigation, widgets, CTAs, and auth walls.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "url": ["type": "string"],
                        "login": [
                            "type": "object",
                            "properties": [
                                "loginUrl": ["type": "string"],
                                "usernameSelector": ["type": "string"],
                                "passwordSelector": ["type": "string"],
                                "submitSelector": ["type": "string"],
                                "usernameSecret": ["type": "string"],
                                "passwordSecret": ["type": "string"]
                            ]
                        ]
                    ],
                    "required": ["url"]
                ]
            ],
            [
                "name": "generate_demo_storyboard",
                "description": "Research a website or dashboard and automatically generate a timed demo storyboard with scenes, scroll/hover/click steps, and auto-zoom points.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "url": ["type": "string"],
                        "product_description": ["type": "string"],
                        "demo_style": ["type": "string", "enum": ["auto", "landing_tour", "dashboard_walkthrough"]],
                        "duration_seconds": ["type": "number"],
                        "login": ["type": "object"]
                    ],
                    "required": ["url"]
                ]
            ],
            [
                "name": "generate_demo_video",
                "description": "Generate a polished 4K 60fps Action123 product demo MP4 from a URL (landing page or authenticated dashboard) using a storyboard or auto-generated script, with Keychain secret login or persisted session.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "url": ["type": "string"],
                        "project_name": ["type": "string", "description": "Optional project folder name (auto-derived from URL if omitted)"],
                        "output_dir": ["type": "string", "description": "Optional base output directory override"],
                        "output_path": ["type": "string"],
                        "product_description": ["type": "string"],
                        "demo_style": ["type": "string", "enum": ["auto", "landing_tour", "dashboard_walkthrough"]],
                        "duration_seconds": ["type": "number"],
                        "resolution": ["type": "string", "enum": ["4k", "1080p"]],
                        "storyboard": ["type": "object"],
                        "login": ["type": "object"],
                        "style": [
                            "type": "object",
                            "properties": [
                                "background": ["type": "string"],
                                "aspect_ratio": ["type": "string", "enum": ["16:9", "9:16", "1:1", "4:5"]]
                            ]
                        ]
                    ],
                    "required": ["url"]
                ]
            ],
            [
                "name": "generate_demo_cover",
                "description": "Capture the home/hero view (or scrolled section) of a website or dashboard and frame it over an Action123 gradient/wallpaper background with rounded corners and drop shadow as a 4K PNG video cover/thumbnail.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "url": ["type": "string"],
                        "project_name": ["type": "string", "description": "Optional project folder name (auto-derived from URL if omitted)"],
                        "output_dir": ["type": "string", "description": "Optional base output directory override"],
                        "output_path": ["type": "string"],
                        "scroll_y": ["type": "number", "description": "Vertical scroll offset in pixels (default 0 for Home/Hero)"],
                        "resolution": ["type": "string", "enum": ["4k", "1080p"]],
                        "login": ["type": "object"],
                        "style": [
                            "type": "object",
                            "properties": [
                                "background": ["type": "string"],
                                "aspect_ratio": ["type": "string", "enum": ["16:9", "9:16", "1:1", "4:5"]],
                                "padding": ["type": "number"],
                                "corner_radius": ["type": "number"],
                                "shadow_radius": ["type": "number"]
                            ]
                        ]
                    ],
                    "required": ["url"]
                ]
            ],
            [
                "name": "record_screen_demo",
                "description": "Record the native macOS screen for a fixed duration with cursor tracking and auto-zoom, then export as a 4K 60fps Action123 MP4.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "duration_seconds": ["type": "number"],
                        "project_name": ["type": "string", "description": "Optional project folder name"],
                        "output_dir": ["type": "string", "description": "Optional base output directory override"],
                        "output_path": ["type": "string"],
                        "resolution": ["type": "string", "enum": ["4k", "1080p"]],
                        "style": ["type": "object"]
                    ]
                ]
            ]
        ]
    }

    // MARK: - MCP Prompt Templates

    private func promptDefinitions() -> [[String: Any]] {
        [
            [
                "name": "create-product-demo",
                "description": "Inspect a landing page or web app, generate a storyboard, and render a 4K 60fps Action123 demo MP4.",
                "arguments": [
                    ["name": "url", "description": "Target website or app URL", "required": true],
                    ["name": "product_description", "description": "Short summary of what the product does", "required": false],
                    ["name": "demo_style", "description": "auto | landing_tour | dashboard_walkthrough", "required": false]
                ]
            ],
            [
                "name": "create-dashboard-demo-with-login",
                "description": "Log into a protected dashboard using macOS Keychain secrets, explore key widgets/tabs, and export a 4K 60fps demo video.",
                "arguments": [
                    ["name": "url", "description": "Dashboard URL after login", "required": true],
                    ["name": "login_url", "description": "Login page URL (optional if same URL)", "required": false],
                    ["name": "username_secret", "description": "Keychain secret key for username/email", "required": true],
                    ["name": "password_secret", "description": "Keychain secret key for password", "required": true]
                ]
            ],
            [
                "name": "inspect-and-storyboard",
                "description": "Research a website or dashboard and return a reviewable demo storyboard before rendering video.",
                "arguments": [
                    ["name": "url", "description": "Target website or dashboard URL", "required": true],
                    ["name": "duration_seconds", "description": "Target demo duration in seconds", "required": false]
                ]
            ]
        ]
    }

    private func getPrompt(params: [String: Any]) throws -> [String: Any] {
        guard let name = params["name"] as? String else {
            throw NSError(domain: "Action123MCP", code: 10, userInfo: [NSLocalizedDescriptionKey: "Missing prompt name."])
        }
        let args = params["arguments"] as? [String: String] ?? [:]

        let userText: String
        switch name {
        case "create-product-demo":
            let url = args["url"] ?? "https://example.com"
            let desc = args["product_description"].map { " Product context: \($0)." } ?? ""
            let style = args["demo_style"] ?? "auto"
            userText = """
            Use Action123MCP to create a 4K 60fps product demo video for \(url).\(desc)
            1. First call `inspect_web_target` on \(url) to understand the layout, headings, navigation, and CTAs.
            2. Call `generate_demo_storyboard` with `demo_style: "\(style)"` and review the scenes.
            3. Call `generate_demo_video` with `resolution: "4k"` and `style: { "background": "Midnight Aurora", "aspect_ratio": "16:9" }`, then report the output MP4 path.
            """
        case "create-dashboard-demo-with-login":
            let url = args["url"] ?? "https://app.example.com/dashboard"
            let loginUrl = args["login_url"]
            let userKey = args["username_secret"] ?? "DEMO_EMAIL"
            let passKey = args["password_secret"] ?? "DEMO_PASSWORD"
            let loginClause = loginUrl.map { "loginUrl: \"\($0)\", " } ?? ""
            userText = """
            Use Action123MCP to record an authenticated 4K 60fps dashboard demo for \(url).
            1. Verify `\(userKey)` and `\(passKey)` exist via `manage_demo_secrets` (`action: "list"`). Never ask for or print secret values.
            2. Call `inspect_web_target` with `login: { \(loginClause)usernameSecret: "\(userKey)", passwordSecret: "\(passKey)" }`.
            3. Call `generate_demo_video` with `demo_style: "dashboard_walkthrough"`, `resolution: "4k"`, and the same `login` config, then share the exported MP4 path.
            """
        case "inspect-and-storyboard":
            let url = args["url"] ?? "https://example.com"
            let dur = args["duration_seconds"] ?? "16"
            userText = """
            Research \(url) using `inspect_web_target` and generate a \(dur)-second demo script using `generate_demo_storyboard`. Summarize the scenes, captions, and auto-zoom focus points before rendering.
            """
        default:
            throw NSError(domain: "Action123MCP", code: 11, userInfo: [NSLocalizedDescriptionKey: "Unknown prompt: \(name)"])
        }

        return [
            "description": "Action123MCP prompt: \(name)",
            "messages": [
                [
                    "role": "user",
                    "content": [
                        "type": "text",
                        "text": userText
                    ]
                ]
            ]
        ]
    }
}
