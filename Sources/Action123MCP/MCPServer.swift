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
            case "explore_web_app":
                text = try await handleExploreWebApp(args: args)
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
        let hideSelectors = parseStringArray(args["hide_selectors"])
        let report = try await MainActor.run { () -> Task<WebInspectionReport, Error> in
            let engine = WebDemoEngine()
            return Task { @MainActor in
                defer { engine.close() }
                return try await engine.inspect(urlString: url, login: login, hideSelectors: hideSelectors)
            }
        }.value
        return encodeJSON(report)
    }

    private func handleExploreWebApp(args: [String: Any]) async throws -> String {
        guard let url = args["url"] as? String else {
            throw NSError(domain: "Action123MCP", code: 17, userInfo: [NSLocalizedDescriptionKey: "'url' is required."])
        }
        let login = parseLogin(args["login"])
        let hideSelectors = parseStringArray(args["hide_selectors"])
        let maxPages = (args["max_pages"] as? Int) ?? 8

        let exploration = try await MainActor.run { () -> Task<WebExplorationReport, Error> in
            let engine = WebDemoEngine()
            return Task { @MainActor in
                defer { engine.close() }
                return try await engine.exploreWebApp(
                    urlString: url,
                    login: login,
                    hideSelectors: hideSelectors,
                    maxPages: maxPages
                )
            }
        }.value
        return encodeJSON(exploration)
    }

    private func handleGenerateStoryboard(args: [String: Any]) async throws -> String {
        guard let url = args["url"] as? String else {
            throw NSError(domain: "Action123MCP", code: 7, userInfo: [NSLocalizedDescriptionKey: "'url' is required."])
        }
        let description = args["product_description"] as? String
        let style = (args["demo_style"] as? String) ?? "product_story"
        let duration = (args["duration_seconds"] as? Double) ?? (style == "portfolio" ? 40.0 : (style == "product_story" ? 36.0 : 16.0))
        let login = parseLogin(args["login"])
        let hideSelectors = parseStringArray(args["hide_selectors"])
        let maxPages = (args["max_pages"] as? Int) ?? (style == "portfolio" ? 8 : 4)

        let storyboard = try await MainActor.run { () -> Task<DemoStoryboard, Error> in
            let engine = WebDemoEngine()
            return Task { @MainActor in
                defer { engine.close() }
                if style == "portfolio" {
                    let exploration = try await engine.exploreWebApp(
                        urlString: url,
                        login: login,
                        hideSelectors: hideSelectors,
                        maxPages: maxPages
                    )
                    return ProductStoryDirector.buildPortfolio(
                        from: exploration,
                        productDescription: description
                    )
                } else if style == "product_story" {
                    let exploration = try await engine.exploreWebApp(
                        urlString: url,
                        login: login,
                        hideSelectors: hideSelectors,
                        maxPages: maxPages
                    )
                    return ProductStoryDirector.buildStory(
                        from: exploration,
                        productDescription: description,
                        targetDuration: duration
                    )
                } else {
                    let report = try await engine.inspect(urlString: url, login: login, hideSelectors: hideSelectors)
                    var sb = engine.generateStoryboard(
                        from: report,
                        productDescription: description,
                        demoStyle: style,
                        targetDuration: duration
                    )
                    sb.validationWarnings = StoryboardValidator.validate(sb)
                    return sb
                }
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
        let demoStyle = (args["demo_style"] as? String) ?? "product_story"
        let duration = (args["duration_seconds"] as? Double) ?? (demoStyle == "portfolio" ? 40.0 : (demoStyle == "product_story" ? 36.0 : 16.0))
        let style = parseCanvasStyle(args["style"] as? [String: Any], resolution: args["resolution"] as? String)
        let motion: MotionConfig
        if args["motion"] != nil {
            motion = try parseMotion(args["motion"])
        } else if demoStyle == "portfolio" {
            motion = MotionConfig(
                cursorMoveDuration: 0.5,
                zoomDelay: 0.10,
                zoomInDuration: 0.45,
                zoomOutDuration: 0.40,
                minHold: 0.65,
                zoomScale: 1.45
            )
        } else {
            motion = MotionConfig()
        }
        let hideSelectors = parseStringArray(args["hide_selectors"])
        let captionsEnabled = (args["captions"] as? Bool) ?? (demoStyle != "portfolio")
        let introCard = parseTitleCard(args["intro_card"])
        let outroCard = parseTitleCard(args["outro_card"])

        let customStoryboard: DemoStoryboard?
        if let rawStoryboard = args["storyboard"] {
            guard JSONSerialization.isValidJSONObject(rawStoryboard) else {
                throw NSError(domain: "Action123MCP", code: 14, userInfo: [NSLocalizedDescriptionKey: "Invalid 'storyboard': expected a JSON object."])
            }
            let sbData = try JSONSerialization.data(withJSONObject: rawStoryboard)
            do {
                customStoryboard = try JSONDecoder().decode(DemoStoryboard.self, from: sbData)
            } catch {
                throw NSError(domain: "Action123MCP", code: 15, userInfo: [NSLocalizedDescriptionKey: "Invalid 'storyboard' JSON: \(error.localizedDescription)"])
            }
        } else {
            customStoryboard = nil
        }

        let result = try await MainActor.run { () -> Task<(outputURL: URL, duration: Double, zoomCount: Int, warnings: [String], capturedSnapshots: Int), Error> in
            let engine = WebDemoEngine()
            return Task { @MainActor in
                defer { engine.close() }
                let storyboard: DemoStoryboard
                if let customStoryboard {
                    storyboard = customStoryboard
                } else if demoStyle == "portfolio" {
                    let exploration = try await engine.exploreWebApp(
                        urlString: url,
                        login: login,
                        hideSelectors: hideSelectors,
                        maxPages: 8
                    )
                    storyboard = ProductStoryDirector.buildPortfolio(
                        from: exploration,
                        productDescription: description,
                        zoomScale: motion.zoomScale
                    )
                } else if demoStyle == "product_story" {
                    let exploration = try await engine.exploreWebApp(
                        urlString: url,
                        login: login,
                        hideSelectors: hideSelectors,
                        maxPages: 4
                    )
                    storyboard = ProductStoryDirector.buildStory(
                        from: exploration,
                        productDescription: description,
                        targetDuration: duration,
                        zoomScale: motion.zoomScale
                    )
                } else {
                    let report = try await engine.inspect(urlString: url, login: login, hideSelectors: hideSelectors)
                    storyboard = engine.generateStoryboard(
                        from: report,
                        productDescription: description,
                        demoStyle: demoStyle,
                        targetDuration: duration,
                        zoomScale: motion.zoomScale
                    )
                }
                return try await engine.recordDemo(
                    storyboard: storyboard,
                    login: login,
                    destinationURL: destinationURL,
                    style: style,
                    motion: motion,
                    hideSelectors: hideSelectors,
                    captionsEnabled: captionsEnabled,
                    introCard: introCard,
                    outroCard: outroCard
                )
            }
        }.value

        return jsonString([
            "status": "exported",
            "project_dir": dest.projectDir.path,
            "output_path": result.outputURL.path,
            "duration_seconds": result.duration,
            "auto_zoom_segments": result.zoomCount,
            "captured_snapshots": result.capturedSnapshots,
            "warnings": result.warnings,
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
        let hideSelectors = parseStringArray(args["hide_selectors"])

        let result = try await MainActor.run { () -> Task<(outputURL: URL, size: CGSize), Error> in
            let engine = WebDemoEngine()
            return Task { @MainActor in
                defer { engine.close() }
                return try await engine.captureCoverImage(
                    urlString: url,
                    login: login,
                    scrollY: scrollY,
                    destinationURL: destinationURL,
                    style: style,
                    hideSelectors: hideSelectors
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

    private func parseStringArray(_ raw: Any?) -> [String] {
        (raw as? [String]) ?? []
    }

    private func parseTitleCard(_ raw: Any?) -> TitleCardSpec? {
        guard let dict = raw as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        return try? JSONDecoder().decode(TitleCardSpec.self, from: data)
    }

    private func parseMotion(_ raw: Any?) throws -> MotionConfig {
        guard let raw else { return MotionConfig() }
        guard JSONSerialization.isValidJSONObject(raw),
              let data = try? JSONSerialization.data(withJSONObject: raw) else {
            throw NSError(domain: "Action123MCP", code: 16, userInfo: [NSLocalizedDescriptionKey: "Invalid 'motion' object."])
        }
        return try JSONDecoder().decode(MotionConfig.self, from: data)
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
                        "hide_selectors": ["type": "array", "items": ["type": "string"], "description": "CSS selectors to hide (display: none !important) during inspection"],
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
                "name": "explore_web_app",
                "description": "Step 1 of workflow: Crawl up to 8 same-domain pages and safely probe menus, tabs, accordions, modals, carousels, filters, search, forms (without submitting), and tooltips. Returns ranked interactive moments with result_selector and interest_score.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "url": ["type": "string"],
                        "max_pages": ["type": "integer", "description": "Maximum same-domain pages to explore (1-8, default 8)"],
                        "hide_selectors": ["type": "array", "items": ["type": "string"]],
                        "login": ["type": "object"]
                    ],
                    "required": ["url"]
                ]
            ],
            [
                "name": "generate_demo_storyboard",
                "description": "Step 2-3 of workflow: Build a validated product_story (default, 30-45s, 8-12 interactive steps) or landing_tour/dashboard_walkthrough storyboard to review before rendering.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "url": ["type": "string"],
                        "product_description": ["type": "string"],
                        "demo_style": ["type": "string", "enum": ["product_story", "portfolio", "auto", "landing_tour", "dashboard_walkthrough"]],
                        "duration_seconds": ["type": "number"],
                        "max_pages": ["type": "integer"],
                        "hide_selectors": ["type": "array", "items": ["type": "string"], "description": "CSS selectors to hide during inspection"],
                        "login": ["type": "object"]
                    ],
                    "required": ["url"]
                ]
            ],
            [
                "name": "generate_demo_video",
                "description": "Step 4-5 of workflow: Render a quick 1080p preview or final 4K 60fps Action123 MP4 showing the product IN USE (virtual clock 60fps animations, real :hover, progressive typing, focusSelector framing, captions, intro/outro cards, motion blur, and page transitions). Final deliverable should always be 4K at 60fps.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "url": ["type": "string"],
                        "project_name": ["type": "string", "description": "Optional project folder name (auto-derived from URL if omitted)"],
                        "output_dir": ["type": "string", "description": "Optional base output directory override"],
                        "output_path": ["type": "string"],
                        "product_description": ["type": "string"],
                        "demo_style": ["type": "string", "enum": ["product_story", "portfolio", "auto", "landing_tour", "dashboard_walkthrough"]],
                        "duration_seconds": ["type": "number"],
                        "resolution": ["type": "string", "enum": ["4k", "1080p"]],
                        "captions": ["type": "boolean", "description": "Draw max-6-word benefit captions (default true)"],
                        "intro_card": [
                            "type": "object",
                            "properties": [
                                "title": ["type": "string"],
                                "subtitle": ["type": "string"],
                                "cta": ["type": "string"],
                                "logo_path": ["type": "string"],
                                "duration": ["type": "number"],
                                "background": ["type": "string", "description": "Optional wallpaper preset override for this card"]
                            ]
                        ],
                        "outro_card": [
                            "type": "object",
                            "properties": [
                                "title": ["type": "string"],
                                "subtitle": ["type": "string"],
                                "cta": ["type": "string"],
                                "logo_path": ["type": "string"],
                                "duration": ["type": "number"],
                                "background": ["type": "string", "description": "Optional wallpaper preset override for this card"]
                            ]
                        ],
                        "storyboard": ["type": "object"],
                        "hide_selectors": ["type": "array", "items": ["type": "string"], "description": "CSS selectors to hide (modals, cookie banners, popups) on every loaded page"],
                        "login": ["type": "object"],
                        "motion": [
                            "type": "object",
                            "description": "Synchronized cursor, pause, zoom, and hold timing parameters.",
                            "properties": [
                                "cursor_move_duration": ["type": "number", "description": "Seconds for cursor to glide to target (default 0.8)"],
                                "zoom_delay": ["type": "number", "description": "Pause seconds after cursor arrives before zoom-in (default 0.15)"],
                                "zoom_in_duration": ["type": "number", "description": "Zoom-in transition duration in seconds (default 0.7)"],
                                "zoom_out_duration": ["type": "number", "description": "Zoom-out transition duration in seconds (default 0.6)"],
                                "min_hold": ["type": "number", "description": "Minimum hold duration at full zoom in seconds (default 0.8)"],
                                "zoom_scale": ["type": "number", "description": "Zoom scale applied to auto-storyboard steps requesting zoom (default 1.5)"]
                            ]
                        ],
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
                        "hide_selectors": ["type": "array", "items": ["type": "string"], "description": "CSS selectors to hide before capturing the cover"],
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
            let style = args["demo_style"] ?? "product_story"
            userText = """
            Use Action123MCP to create a polished 4K 60fps product-in-use demo for \(url).\(desc)
            Follow this 5-step workflow:
            1. **Explore:** Call `explore_web_app` on \(url) to discover real interactive moments (menus, tabs, modals, accordions, forms, tooltips) and any distracting overlays to pass in `hide_selectors`.
            2. **Choose Story:** Call `generate_demo_storyboard` with `demo_style: "\(style)"` focusing on the highest-scoring interactions (action -> visible result via `focusSelector` -> read pause).
            3. **Show Storyboard:** Present the scenes, captions (<= 6 words), and any `validationWarnings` to the user.
            4. **Quick Preview:** Render a fast `resolution: "1080p"` preview with `generate_demo_video` to confirm pacing and framing.
            5. **Final 4K Render:** Export the final deliverable with `resolution: "4k"` at 60 fps (`style: { "background": "Midnight Aurora", "aspect_ratio": "16:9" }`), and share the output MP4 path.
            """
        case "create-dashboard-demo-with-login":
            let url = args["url"] ?? "https://app.example.com/dashboard"
            let loginUrl = args["login_url"]
            let userKey = args["username_secret"] ?? "DEMO_EMAIL"
            let passKey = args["password_secret"] ?? "DEMO_PASSWORD"
            let loginClause = loginUrl.map { "loginUrl: \"\($0)\", " } ?? ""
            userText = """
            Use Action123MCP to record an authenticated 4K 60fps product-in-use dashboard demo for \(url).
            1. Verify `\(userKey)` and `\(passKey)` exist via `manage_demo_secrets` (`action: "list"`). Never ask for or print secret values.
            2. **Explore:** Call `explore_web_app` with `login: { \(loginClause)usernameSecret: "\(userKey)", passwordSecret: "\(passKey)" }`. Never submit forms or click destructive actions.
            3. **Story & Review:** Generate and display a `product_story` storyboard (`generate_demo_storyboard`).
            4. **Quick Preview & Final 4K Render:** Render a quick `1080p` preview if needed, then deliver the final `resolution: "4k"` 60 fps MP4 via `generate_demo_video`.
            """
        case "inspect-and-storyboard":
            let url = args["url"] ?? "https://example.com"
            let dur = args["duration_seconds"] ?? "36"
            userText = """
            Explore \(url) using `explore_web_app` and generate a \(dur)-second `product_story` storyboard using `generate_demo_storyboard`. Show the scenes, focusSelectors, captions, and validation warnings before rendering a 1080p preview and final 4K 60fps MP4.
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
