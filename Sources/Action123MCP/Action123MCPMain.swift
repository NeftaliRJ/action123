import Foundation

@main
struct Action123MCPMain {
    static func main() async {
        let server = MCPServer()
        await server.run()
    }
}
