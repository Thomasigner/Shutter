import SwiftUI

struct ShareSettingsSection: View {
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Section {
            Picker("Discord upload limit", selection: $settings.app.discordLimitMB) {
                Text("10 MB (free)").tag(10)
                Text("50 MB (Nitro Basic)").tag(50)
                Text("500 MB (Nitro)").tag(500)
            }
        } header: {
            Text("Copy for Discord and X")
        } footer: {
            Text("Copy for Discord shrinks a clip to fit your upload limit, keeping only the end of a long clip if it has to. Copy for X keeps the last 2:20 at up to 1080p. Copies are saved in the Shared folder inside your clips folder.")
        }
    }
}
