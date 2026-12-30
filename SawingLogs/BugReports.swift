import AVFAudio
import SwiftUI

// In-app bug reports (BugFiler), filed as issues in the private danfoygel/sawing-logs-bugs.
// Debug builds only: Release builds, which go to the App Store, have no bug button and no token, and
// scripts/bug-reports-build.sh removes BugFiler's resource bundles (its privacy manifests) from them.

#if DEBUG
import BugFilerUI

extension BugFiler {
    /// The token comes from the `BugReportToken` Info.plist key, which scripts/bug-reports-build.sh fills in from the
    /// Mac's keychain; until it's there, reports wait on the device.
    @MainActor
    static func app(_ model: AppModel) -> BugFiler {
        let filer = BugFiler(configuration: Configuration(
            repository: Repository("danfoygel/sawing-logs-bugs")!,
            mode: .dedicated,
            appName: "Sawing Logs",
            markerName: "sawing-logs-fixed",
            statusLabels: [.init("fixing", "Being fixed"), .init("pr-open", "Fix ready")])) {
            let token = Bundle.main.object(forInfoDictionaryKey: "BugReportToken") as? String
            return token?.isEmpty == false ? token : nil
        }
        // Settings, permissions and counts only: never recordings, results or Health readings.
        filer.details = { _ in
            let microphone = switch AVAudioApplication.shared.recordPermission {
            case .granted: "Allowed"
            case .denied: "Refused"
            case .undetermined: "Not asked"
            @unknown default: "Unknown"
            }
            let recording = !model.isRunning ? "No" : model.status.keeping ? "Yes" : "Waiting for other audio to stop"
            return [
                .init("Recording", recording),
                .init("Mic mode", model.mode.rawValue),
                .init("Microphone", microphone),
                .init("Confidence needed", model.detector.startThreshold.percent),
                .init("Nights", model.nights.count.formatted()),
                .init("Nights being searched", model.analyzing.count.formatted()),
            ]
        }
        return filer
    }
}

/// At the app's root: gives the screens below the filer, and files waiting reports at launch.
struct BugReportsRoot: ViewModifier {
    @State private var filer: BugFiler

    init(model: AppModel) { _filer = State(initialValue: BugFiler.app(model)) }

    func body(content: Content) -> some View {
        content
            .bugFiler(filer)
            .task { await filer.sync() }
    }
}
#endif

extension View {
    /// The bug button, next to a screen's `navigationTitle`, in Debug builds; nothing in Release.
    @ViewBuilder
    func reportsBugs(file: String = #fileID, line: Int = #line) -> some View {
        #if DEBUG
        bugButton(file: file, line: line)
        #else
        self
        #endif
    }
}
