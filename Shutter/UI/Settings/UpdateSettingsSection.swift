import SwiftUI

struct UpdateSettingsSection: View {
    @Environment(SettingsStore.self) private var settings
    private let updater = Updater.shared

    var body: some View {
        @Bindable var settings = settings
        Section {
            Toggle(isOn: $settings.app.checkForUpdates) {
                Text("Check for updates automatically")
                Text("Shutter looks for a new version once a day and asks before installing it.")
            }
            LabeledContent("Current version", value: updater.currentVersion.description)
            LabeledContent("Last checked") {
                if let date = updater.lastChecked {
                    Text(date, format: .dateTime.day().month().year().hour().minute())
                } else {
                    Text("Never")
                }
            }
            LabeledContent {
                HStack(spacing: 8) {
                    if updater.status == .checking {
                        ProgressView().controlSize(.small)
                    }
                    if updater.release != nil {
                        Button("Show Update…") { updater.showWindow() }
                    } else {
                        Button("Check Now") { updater.checkNow(showingWindow: false) }
                            .disabled(updater.status == .checking)
                    }
                }
            } label: {
                Text("Status")
                statusText
            }
        } header: {
            Text("Updates")
        } footer: {
            Text("Updates come from Shutter's GitHub releases and are only installed if their signature checks out.")
        }
    }

    @ViewBuilder private var statusText: some View {
        switch updater.status {
        case .idle: EmptyView()
        case .checking: Text("Checking…")
        case .upToDate: Text("Shutter is up to date")
        case .available(let release): Text("Shutter \(release.version.description) is available").foregroundStyle(Color.accentColor)
        case .failed(let message): Text(message).foregroundStyle(.orange)
        }
    }
}
