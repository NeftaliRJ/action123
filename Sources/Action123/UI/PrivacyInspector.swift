import Action123Core
import SwiftUI

struct PrivacyInspector: View {
    @ObservedObject var state: Action123State
    let session: RecordingSession
    @Binding var scanning: Bool
    @State private var progress = 0.0
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sensitive Text").font(.headline)
            if scanning {
                ProgressView(value: progress)
                Button("Cancel Scan") { scanning = false }
            } else if let changes = session.sensitiveTextFrames {
                if changes.contains(where: { !$0.regions.isEmpty }) {
                    Toggle("Blur Detected Text", isOn: Binding(
                        get: { session.style.blurSensitiveText != false },
                        set: { state.currentSession?.style.blurSensitiveText = $0 }
                    ))
                    Text("Review the preview before sharing. The project retains the original recording.")
                        .font(.caption)
                } else {
                    Text("No matching text detected.").font(.caption)
                }
            } else {
                Button("Scan for Sensitive Text") {
                    progress = 0
                    error = nil
                    scanning = true
                }
                .disabled(state.isExporting)
                Text("Find emails, recognizable API keys and labeled passwords on this Mac.")
                    .font(.caption)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .task(id: scanning) {
            guard scanning else { return }
            do {
                let changes = try await SensitiveTextBlur.scan(session) { value in
                    await MainActor.run { progress = value }
                }
                try Task.checkCancellation()
                guard state.currentSession?.id == session.id else { return }
                state.currentSession?.sensitiveTextFrames = changes
                state.currentSession?.style.blurSensitiveText = true
            } catch {
                if Task.isCancelled { return }
                self.error = error.localizedDescription
            }
            scanning = false
        }
    }
}
