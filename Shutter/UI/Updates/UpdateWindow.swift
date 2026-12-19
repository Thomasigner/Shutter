import AppKit
import SwiftUI

@MainActor
final class UpdateWindowController: NSObject, NSWindowDelegate {
    private unowned let updater: Updater
    private var window: NSWindow?

    init(updater: Updater) {
        self.updater = updater
    }

    /// Automatic prompts don't activate Shutter, so they never pull focus out of a game.
    func show(activate: Bool) {
        let window = window ?? makeWindow()
        self.window = window
        if !window.isVisible { window.center() }
        if activate {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFrontRegardless()
        }
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        updater.windowClosed()
    }

    private func makeWindow() -> NSWindow {
        let host = NSHostingController(rootView: UpdateView(updater: updater))
        host.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: host)
        window.title = "Software Update"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        return window
    }
}

private struct UpdateView: View {
    let updater: Updater

    var body: some View {
        if let release = updater.release {
            ReleasePrompt(updater: updater, release: release)
        } else {
            CheckResult(updater: updater)
        }
    }
}

private struct AppIcon: View {
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .frame(width: 64, height: 64)
    }
}

private struct CheckResult: View {
    let updater: Updater

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            AppIcon()
            VStack(alignment: .leading, spacing: 6) {
                switch updater.status {
                case .checking:
                    Text("Checking for Updates…").font(.headline)
                    ProgressView().progressViewStyle(.linear)
                case .failed(let message):
                    Text("Couldn't Check for Updates").font(.headline)
                    Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                default:
                    Text("You're up to date").font(.headline)
                    Text("Shutter \(updater.currentVersion.description) is the latest version.").foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    if updater.status == .checking {
                        Button("Cancel") { updater.dismiss() }
                            .keyboardShortcut(.cancelAction)
                    } else {
                        Button("OK") { updater.dismiss() }
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(.top, 8)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

private struct ReleasePrompt: View {
    let updater: Updater
    let release: Release

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            AppIcon()
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Shutter \(release.version.description) is available — you have \(updater.currentVersion.description)")
                        .font(.headline)
                    Text("Shutter quits and reopens to finish installing. Your saved clips and settings stay as they are.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ScrollView {
                    ReleaseNotes(markdown: release.notes)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .frame(height: 240)
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))

                footer
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    @ViewBuilder private var footer: some View {
        if let reason = updater.manualInstallReason {
            Text(reason)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Later") { updater.later() }
                    .keyboardShortcut(.cancelAction)
                Button("Open Release Page") { updater.openReleasePage() }
                    .keyboardShortcut(.defaultAction)
            }
        } else if let step = updater.step {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    if case .downloading(let fraction?) = step {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    Text(label(for: step))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Button("Cancel") { updater.cancelInstall() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(step == .installing)
            }
        } else {
            if let error = updater.installError {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Skip This Version") { updater.skip() }
                Spacer()
                if updater.installError != nil {
                    Button("Open Release Page") { updater.openReleasePage() }
                }
                Button("Later") { updater.later() }
                    .keyboardShortcut(.cancelAction)
                Button("Install and Relaunch") { updater.install() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func label(for step: Updater.Step) -> String {
        switch step {
        case .downloading(let fraction?): "Downloading… \(Int(fraction * 100))%"
        case .downloading: "Downloading…"
        case .verifying: "Verifying the download…"
        case .waiting: "Waiting for Shutter to finish saving…"
        case .installing: "Installing…"
        }
    }
}

/// Enough Markdown for release notes: headings, bullet lists and paragraphs, with inline styling and links.
private struct ReleaseNotes: View {
    let markdown: String

    private enum Block: Hashable {
        case heading(String, level: Int)
        case bullet(String)
        case paragraph(String)
    }

    var body: some View {
        let blocks = Self.blocks(markdown)
        VStack(alignment: .leading, spacing: 8) {
            if blocks.isEmpty {
                Text("No release notes.").foregroundStyle(.secondary)
            }
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let text, let level):
                    Text(Self.inline(text))
                        .font(level <= 1 ? .title3.bold() : .headline)
                        .padding(.top, 4)
                case .bullet(let text):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•")
                        Text(Self.inline(text))
                    }
                case .paragraph(let text):
                    Text(Self.inline(text))
                }
            }
        }
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }

    private static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    private static func blocks(_ markdown: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
            paragraph = []
        }
        // GitHub renders inline HTML such as <kbd>; this view doesn't, so keep just the text.
        let plain = markdown.replacingOccurrences(of: "<[^>\n]+>", with: "", options: .regularExpression)
        for raw in plain.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                flush()
            } else if line.hasPrefix("#") {
                flush()
                let level = line.prefix { $0 == "#" }.count
                blocks.append(.heading(line.dropFirst(level).trimmingCharacters(in: .whitespaces), level: level))
            } else if ["- ", "* ", "+ "].contains(where: line.hasPrefix) {
                flush()
                blocks.append(.bullet(String(line.dropFirst(2))))
            } else if line.range(of: #"^\d+\. "#, options: .regularExpression) != nil {
                flush()
                blocks.append(.paragraph(line))
            } else {
                paragraph.append(line)
            }
        }
        flush()
        return blocks
    }
}
