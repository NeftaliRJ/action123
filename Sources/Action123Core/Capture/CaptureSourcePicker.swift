import ScreenCaptureKit

@MainActor
public final class CaptureSourcePicker: NSObject, SCContentSharingPickerObserver {
    private let picker = SCContentSharingPicker.shared
    private var pending: CheckedContinuation<SCContentFilter?, Error>?

    public override init() { super.init() }

    public func select() async throws -> SCContentFilter? {
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = [.singleWindow, .singleDisplay]
        configuration.allowsChangingSelectedContent = false
        picker.defaultConfiguration = configuration
        picker.add(self)
        picker.isActive = true
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            picker.present()
        }
    }

    public func finish() {
        picker.remove(self)
        picker.isActive = false
    }

    nonisolated public func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in
            pending?.resume(returning: nil)
            pending = nil
        }
    }

    nonisolated public func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in
            pending?.resume(returning: filter)
            pending = nil
        }
    }

    nonisolated public func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in
            pending?.resume(throwing: error)
            pending = nil
        }
    }
}
