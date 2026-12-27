import SwiftUI

struct DiscordSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        let discord = settings.app.discord
        Form {
            Section {
                Toggle(isOn: $settings.app.discord.enabled) {
                    Text("Show what I'm playing on Discord")
                    Text("Your Discord profile shows the game while it's running. Off by default.")
                }
                if discord.enabled {
                    LabeledContent("Status") { statusLabel }
                }
            }

            Section {
                PresencePreview(activity: DiscordActivity(settings: discord, game: previewGame,
                                                          since: model.games.currentSince ?? Date()))
            } header: {
                Text("Preview")
            } footer: {
                if model.games.current == nil {
                    Text("Roblox is only an example. Shutter fills in the game you're playing.")
                }
            }

            Section {
                TextField("Title", text: $settings.app.discord.title)
                TextField("First line", text: $settings.app.discord.firstLine)
                TextField("Second line", text: $settings.app.discord.secondLine)
                Toggle("Show time played", isOn: $settings.app.discord.showsElapsedTime)
            } header: {
                Text("Text")
            } footer: {
                Text("Write {game} wherever the game's name should go. Leave a line empty to hide it. If your version of Discord doesn't support custom titles, it shows your Discord application's name instead.")
            }

            Section {
                Picker("Icon", selection: $settings.app.discord.icon) {
                    ForEach(DiscordIcon.allCases) { Text($0.label).tag($0) }
                }
                if discord.icon == .custom {
                    TextField("Image link or asset name", text: $settings.app.discord.customIcon,
                              prompt: Text("https://example.com/icon.png"))
                    if let problem = DiscordActivity.iconProblem(discord.customIcon) {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
                Toggle("Show a small Shutter badge", isOn: $settings.app.discord.showsBadge)
            } header: {
                Text("Icon")
            } footer: {
                Text(iconFooter)
            }

            Section {
                TextField("Application ID", text: $settings.app.discord.applicationID,
                          prompt: Text(DiscordPresence.shutterApplicationID.isEmpty ? "Required" : "Using Shutter's"))
                Link("Open the Discord Developer Portal", destination: URL(string: "https://discord.com/developers/applications")!)
            } header: {
                Text("Discord Application")
            } footer: {
                Text("Discord shows a presence under a registered application. Create one for free in the Developer Portal, name it what you'd like people to see, and paste its Application ID here.")
            }

            Section {
                Button("Restore Defaults") {
                    settings.app.discord = DiscordSettings(enabled: discord.enabled, applicationID: discord.applicationID)
                }
            }
        }
    }

    private var previewGame: RunningGame {
        model.games.current ?? RunningGame(id: "example", name: "Roblox", artURL: GameCatalog.game(named: "Roblox")?.artURL)
    }

    private var iconFooter: String {
        switch settings.app.discord.icon {
        case .game: "Artwork is available for popular games. Others show the Shutter icon."
        case .shutter: "The Shutter icon is shown for every game."
        case .custom: "Use a public https link to an image, or the name of an image uploaded under Rich Presence › Art Assets in your Discord application."
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch model.discord.status {
        case .off: Text("Off")
        case .needsApplicationID:
            Label("Add a Discord Application ID below", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        case .waitingForGame: Text("Waiting for a game")
        case .discordNotRunning: Text("Discord isn't running")
        case .showing(let game): Label("Showing \(game)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        }
    }
}

private struct PresencePreview: View {
    let activity: DiscordActivity

    var body: some View {
        HStack(spacing: 14) {
            image(activity.assets.large_image)
                .frame(width: 72, height: 72)
                .clipShape(.rect(cornerRadius: 10))
                .overlay(alignment: .bottomTrailing) {
                    if let small = activity.assets.small_image {
                        image(small)
                            .frame(width: 24, height: 24)
                            .clipShape(.circle)
                            .overlay { Circle().stroke(.background, lineWidth: 2) }
                            .offset(x: 6, y: 6)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(activity.name ?? "Your application's name").font(.headline)
                if let details = activity.details { Text(details) }
                if let state = activity.state { Text(state).foregroundStyle(.secondary) }
                if let start = activity.timestamps?.start {
                    Text(Date(timeIntervalSince1970: Double(start) / 1000), style: .timer)
                        .monospacedDigit()
                        .foregroundStyle(.green)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func image(_ source: String) -> some View {
        if source == DiscordActivity.shutterIcon {
            Image(nsImage: NSApp.applicationIconImage).resizable()
        } else if source.hasPrefix("https://"), let url = URL(string: source) {
            AsyncImage(url: url) { phase in
                if let loaded = phase.image {
                    loaded.resizable().scaledToFill()
                } else {
                    placeholder(phase.error == nil ? "gamecontroller" : "photo.badge.exclamationmark")
                }
            }
        } else {
            placeholder("photo")
        }
    }

    private func placeholder(_ symbol: String) -> some View {
        Rectangle().fill(.quaternary).overlay { Image(systemName: symbol).foregroundStyle(.secondary) }
    }
}
