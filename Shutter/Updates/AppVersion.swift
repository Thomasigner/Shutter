import Foundation

/// A dotted release version such as 1.10.2. A leading "v" is allowed; pre-release or build
/// suffixes ("1.2.0-beta", "1.2.0+5") don't parse, so those releases are never offered.
struct AppVersion: Comparable, Hashable, CustomStringConvertible, Sendable {
    let parts: [Int]

    init?(_ string: String) {
        var s = Substring(string.trimmingCharacters(in: .whitespacesAndNewlines))
        if s.first == "v" || s.first == "V" { s = s.dropFirst() }
        let pieces = s.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count <= 4 else { return nil }
        var parts: [Int] = []
        for piece in pieces {
            guard !piece.isEmpty, piece.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(piece) else { return nil }
            parts.append(n)
        }
        self.parts = parts
    }

    static var current: AppVersion? {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(AppVersion.init)
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    // 1.2 and 1.2.0 are the same version.
    private var trimmed: ArraySlice<Int> {
        var p = parts[...]
        while p.last == 0 { p = p.dropLast() }
        return p
    }

    static func == (a: AppVersion, b: AppVersion) -> Bool { a.trimmed == b.trimmed }

    func hash(into hasher: inout Hasher) { hasher.combine(Array(trimmed)) }

    static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) {
            let x = i < a.parts.count ? a.parts[i] : 0
            let y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return false
    }
}
