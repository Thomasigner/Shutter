import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationModel.self) private var nav
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        @Bindable var nav = nav
        NavigationSplitView {
            Sidebar(selection: $nav.selection)
                .navigationSplitViewColumnWidth(min: 200, ideal: 224, max: 300)
        } detail: {
            detail
                .frame(minWidth: 560, minHeight: 480)
        }
        .sheet(isPresented: Binding(
            get: { !settings.app.hasCompletedOnboarding },
            set: { if !$0 { model.completeOnboarding() } }
        )) {
            OnboardingView()
                .interactiveDismissDisabled()
        }
        .overlay(alignment: .bottom) {
            if let message = model.store.saveError ?? model.store.loadError {
                Banner(symbol: "exclamationmark.triangle.fill", text: message)
                    .padding()
                    .frame(maxWidth: 560)
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch nav.selection ?? .allClips {
        case .allClips:
            LibraryView(favoritesOnly: false)
        case .favorites:
            LibraryView(favoritesOnly: true)
        case .editor:
            EditorContainer()
        case .recording:
            RecordingView()
        case .settings(let pane):
            SettingsDetail(pane: pane)
        }
    }
}

struct Sidebar: View {
    @Binding var selection: SidebarItem?
    @Environment(AppModel.self) private var model

    var body: some View {
        List(selection: $selection) {
            Section("Library") {
                Label("All Clips", systemImage: "square.grid.2x2")
                    .badge(model.store.clips.count)
                    .tag(SidebarItem.allClips)
                Label("Favorites", systemImage: "star")
                    .badge(model.store.clips.filter(\.isFavorite).count)
                    .tag(SidebarItem.favorites)
            }
            Section("Create") {
                Label("Editor", systemImage: "timeline.selection")
                    .tag(SidebarItem.editor)
            }
            Section("Capture") {
                Label("Recording", systemImage: "record.circle")
                    .tag(SidebarItem.recording)
            }
            Section("Settings") {
                ForEach(SettingsPane.allCases) { pane in
                    Label(pane.title, systemImage: pane.symbol)
                        .tag(SidebarItem.settings(pane))
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            SidebarStatus()
                .padding(10)
        }
    }
}

/// Compact recorder status pinned to the bottom of the sidebar, with the save button always in reach.
struct SidebarStatus: View {
    @Environment(AppModel.self) private var model
    @Environment(RecorderStatus.self) private var status
    @Environment(SettingsStore.self) private var settings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                StatusDot(state: status.state, saving: status.isSaving)
                Text(status.headline)
                    .font(.callout.weight(.medium))
                Spacer()
            }
            if status.isBuffering {
                BufferProgress(seconds: status.stats.seconds, limit: settings.recording.bufferSeconds)
            }
            Button {
                model.saveReplay()
            } label: {
                Label("Save Clip", systemImage: "arrow.counterclockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .disabled(!status.isBuffering)
            .help("Save the last \(Format.bufferLength(settings.recording.effectiveClipSeconds)) (\(settings.hotkeys[.saveReplay]?.displayString ?? "no shortcut"))")
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
    }
}
