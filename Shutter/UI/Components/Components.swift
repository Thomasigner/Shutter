import SwiftUI

struct StatusDot: View {
    let state: RecorderState
    var saving = false
    @State private var pulsing = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .overlay {
                if state == .buffering {
                    Circle()
                        .stroke(color.opacity(0.5), lineWidth: 2)
                        .scaleEffect(pulsing ? 2.2 : 1)
                        .opacity(pulsing ? 0 : 1)
                }
            }
            .onAppear { pulsing = state == .buffering }
            .onChange(of: state) { _, new in pulsing = new == .buffering }
            .animation(state == .buffering ? .easeOut(duration: 1.6).repeatForever(autoreverses: false) : .default, value: pulsing)
            .accessibilityHidden(true)
    }

    private var color: Color {
        if saving { return .blue }
        switch state {
        case .buffering: return .red
        case .starting, .suspended: return .orange
        case .idle: return .secondary
        case .permissionDenied, .failed: return .yellow
        }
    }
}

struct LevelMeterView: View {
    let level: Float

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(level > 0.9 ? Color.red : level > 0.6 ? Color.yellow : Color.green)
                    .frame(width: geo.size.width * CGFloat(min(1, max(0, level))))
                    .animation(.linear(duration: 0.1), value: level)
            }
        }
        .frame(height: 5)
        .accessibilityLabel("Audio level")
        .accessibilityValue("\(Int(level * 100)) percent")
    }
}

struct BufferProgress: View {
    let seconds: Double
    let limit: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ProgressView(value: min(seconds, Double(limit)), total: Double(max(limit, 1)))
                .progressViewStyle(.linear)
                .tint(.red)
            HStack {
                Text("\(Format.duration(min(seconds, Double(limit)))) buffered")
                Spacer()
                Text("of \(Format.bufferLength(limit))")
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
    }
}

struct KeyCapsView: View {
    let combo: KeyCombo?

    var body: some View {
        if let combo {
            Text(combo.displayString)
                .font(.system(.caption, design: .rounded).weight(.medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary, in: .rect(cornerRadius: 5))
                .foregroundStyle(.secondary)
        }
    }
}

struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    var action: (title: String, run: () -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(message)
        } actions: {
            if let action {
                Button(action.title, action: action.run)
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
            }
        }
    }
}

struct Banner: View {
    let symbol: String
    let text: String
    var tint: Color = .orange
    var action: (title: String, run: () -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let action {
                Button(action.title, action: action.run).controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 12))
    }
}
