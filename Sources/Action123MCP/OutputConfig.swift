import Foundation

/// Resolves configurable output directories and per-project subfolders for Action123MCP.
public enum OutputConfig {
    private struct StoredConfig: Codable {
        var baseDirectory: String
    }

    private static var configFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/action123-mcp/config.json")
    }

    public static var defaultBaseDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Movies/Action123", isDirectory: true)
    }

    public static func currentBaseDirectory(override: String? = nil) -> URL {
        if let override, !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        if let env = ProcessInfo.processInfo.environment["ACTION123_OUTPUT_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true)
        }
        if let data = try? Data(contentsOf: configFileURL),
           let stored = try? JSONDecoder().decode(StoredConfig.self, from: data),
           !stored.baseDirectory.isEmpty {
            return URL(fileURLWithPath: (stored.baseDirectory as NSString).expandingTildeInPath, isDirectory: true)
        }
        return defaultBaseDirectory
    }

    @discardableResult
    public static func setBaseDirectory(_ path: String) throws -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: configFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(StoredConfig(baseDirectory: url.path))
        try data.write(to: configFileURL)
        return url
    }

    /// Derives a clean filesystem-safe folder name from `projectName` or target URL.
    public static func projectSlug(projectName: String?, urlString: String?) -> String {
        let raw: String
        if let projectName, !projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            raw = projectName
        } else if let urlString, let url = URL(string: urlString), let host = url.host, !host.isEmpty {
            if let port = url.port {
                raw = "\(host)-\(port)"
            } else {
                raw = host
            }
        } else {
            raw = "screen-recordings"
        }

        let lower = raw.lowercased()
        let allowed = CharacterSet.alphanumerics
        var slug = ""
        var lastWasDash = false
        for scalar in lower.unicodeScalars {
            if allowed.contains(scalar) {
                slug.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash && !slug.isEmpty {
                slug.append("-")
                lastWasDash = true
            }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        return slug.isEmpty ? "default-project" : slug
    }

    /// Resolves `(destinationURL, projectDirectoryURL)`, creating the per-project folder automatically.
    public static func resolveDestination(
        explicitOutputPath: String?,
        outputDirOverride: String?,
        projectName: String?,
        urlString: String?,
        prefix: String,
        fileExtension: String
    ) throws -> (fileURL: URL, projectDir: URL) {
        if let explicitOutputPath, !explicitOutputPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = (explicitOutputPath as NSString).expandingTildeInPath
            let fileURL = URL(fileURLWithPath: expanded)
            let parent = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            return (fileURL, parent)
        }

        let baseDir = currentBaseDirectory(override: outputDirOverride)
        let slug = projectSlug(projectName: projectName, urlString: urlString)
        let projectDir = baseDir.appendingPathComponent(slug, isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)

        let timestamp = Int(Date().timeIntervalSince1970)
        let fileURL = projectDir.appendingPathComponent("\(prefix)-\(timestamp).\(fileExtension)")
        return (fileURL, projectDir)
    }
}
