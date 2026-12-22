import Action123Core
import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct Action123App: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var state = Action123State()

    var body: some Scene {
        WindowGroup("Action123") {
            Group {
                if state.currentSession != nil {
                    StudioEditorView(state: state).id(state.editorGeneration)
                } else {
                    RecorderHUDView(state: state)
                }
            }
            .onOpenURL { state.openProject(at: $0) }
            .background(FloatingWindowBridge(isFloating: state.isRecording && state.currentSession == nil))
            .alert("Action123 Project", isPresented: Binding(
                get: { state.projectError != nil },
                set: { if !$0 { state.projectError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(state.projectError ?? "")
            }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Open Project…") { state.openProject() }
                    .keyboardShortcut("o")
                    .disabled(state.isRecording || state.isChangingRecording || state.isExporting)
                Button("Save Project As…") { state.saveProject() }
                    .keyboardShortcut("s")
                    .disabled(state.currentSession == nil)
            }
        }
        .windowResizability(.contentSize)

        MenuBarExtra("Action123", systemImage: state.isRecording ? "record.circle.fill" : "record.circle") {
            Button(state.isRecording ? "Stop Recording" : "Start Recording") {
                Task { await state.toggleRecording() }
            }
            Divider()
            Button("Show Action123") {
                NSApp.activate(ignoringOtherApps: true)
            }
            Button("Quit Action123") {
                NSApplication.shared.terminate(nil)
            }
        }
    }
}

/// Keeps the recording HUD floating above all other windows & Spaces while actively recording.
private struct FloatingWindowBridge: NSViewRepresentable {
    let isFloating: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { applyLevel(to: view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { applyLevel(to: nsView.window) }
    }

    private func applyLevel(to window: NSWindow?) {
        guard let window else { return }
        if isFloating {
            window.level = .floating
            window.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
            window.orderFrontRegardless()
        } else {
            window.level = .normal
            window.collectionBehavior.remove(.fullScreenAuxiliary)
        }
    }
}
