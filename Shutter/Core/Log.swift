import OSLog

enum Log {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "dev.shutter.Shutter"

    static let app = Logger(subsystem: subsystem, category: "app")
    static let capture = Logger(subsystem: subsystem, category: "capture")
    static let encoder = Logger(subsystem: subsystem, category: "encoder")
    static let buffer = Logger(subsystem: subsystem, category: "buffer")
    static let writer = Logger(subsystem: subsystem, category: "writer")
    static let library = Logger(subsystem: subsystem, category: "library")
    static let editor = Logger(subsystem: subsystem, category: "editor")
    static let hotkeys = Logger(subsystem: subsystem, category: "hotkeys")
    static let permissions = Logger(subsystem: subsystem, category: "permissions")
}
