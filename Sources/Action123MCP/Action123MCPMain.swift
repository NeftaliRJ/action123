import Foundation
import AppKit

@main
struct Action123MCPMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()

        let server = MCPServer()
        Task.detached {
            await server.run()
            await MainActor.run {
                NSApp.terminate(nil)
            }
        }

        app.run()
    }
}
