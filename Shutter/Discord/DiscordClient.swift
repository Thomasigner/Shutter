import Darwin
import Foundation

enum DiscordError: Error, Equatable {
    case notRunning
    case disconnected
    /// Discord closed the connection or refused a command, with its own explanation.
    case rejected(String)
}

/// Talks to the Discord app over its local socket: an 8-byte header (opcode, length, little
/// endian) followed by JSON. Discord drops the presence by itself when the socket closes.
final class DiscordClient: @unchecked Sendable {
    private enum Op: UInt32 {
        case handshake, frame, close, ping, pong
    }

    private let queue = DispatchQueue(label: "dev.shutter.discord", qos: .utility)
    private let directories: [String]
    private var fd: Int32 = -1
    private var connectedID = ""

    init(directories: [String] = DiscordClient.socketDirectories) {
        self.directories = directories
    }

    deinit {
        if fd >= 0 { close(fd) }
    }

    static var socketDirectories: [String] {
        let env = ProcessInfo.processInfo.environment
        var seen = Set<String>()
        return [env["XDG_RUNTIME_DIR"], env["TMPDIR"], NSTemporaryDirectory(), "/tmp"]
            .compactMap { $0 }.filter { seen.insert($0).inserted }
    }

    /// Connects if needed and shows `activity`. Sending again is harmless and also notices a
    /// Discord that has quit or restarted.
    func show(_ activity: DiscordActivity, applicationID: String) async throws {
        try await run { [self] in
            if fd >= 0 && connectedID != applicationID { disconnect() }
            if fd < 0 { try connect(applicationID) }
            do {
                try send(activity)
            } catch DiscordError.disconnected {
                disconnect()
                try connect(applicationID)
                try send(activity)
            }
        }
    }

    func clear() async {
        try? await run { [self] in disconnect() }
    }

    private func run(_ work: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try work()
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    // MARK: On the queue

    private func disconnect() {
        if fd >= 0 { close(fd) }
        fd = -1
    }

    private func connect(_ applicationID: String) throws {
        for dir in directories {
            for i in 0..<10 {
                // Discord leaves its socket files behind when it quits, so try each one.
                guard let opened = Self.open((dir as NSString).appendingPathComponent("discord-ipc-\(i)")) else { continue }
                fd = opened
                do {
                    try write(.handshake, ["v": 1, "client_id": applicationID])
                    try waitForReply { $0["evt"] as? String == "READY" }
                    connectedID = applicationID
                    return
                } catch DiscordError.disconnected {
                    disconnect()
                } catch {
                    disconnect()
                    throw error
                }
            }
        }
        throw DiscordError.notRunning
    }

    private func send(_ activity: DiscordActivity) throws {
        let nonce = UUID().uuidString
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(activity))
        try write(.frame, ["cmd": "SET_ACTIVITY", "nonce": nonce,
                           "args": ["pid": Int(getpid()), "activity": json] as [String: Any]])
        try waitForReply { $0["nonce"] as? String == nonce }
    }

    private func waitForReply(_ matches: ([String: Any]) -> Bool) throws {
        while true {
            let (op, body) = try read()
            switch op {
            case .ping:
                try write(.pong, body)
            case .close:
                disconnect()
                throw DiscordError.rejected(body["message"] as? String ?? "Discord closed the connection.")
            default:
                guard matches(body) || body["evt"] as? String == "ERROR" else { continue }
                if body["evt"] as? String == "ERROR" {
                    let data = body["data"] as? [String: Any]
                    throw DiscordError.rejected(data?["message"] as? String ?? "Discord refused the request.")
                }
                return
            }
        }
    }

    private static func open(_ path: String) -> Int32? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    private func write(_ op: Op, _ body: [String: Any]) throws {
        let json = try JSONSerialization.data(withJSONObject: body)
        var packet = Data()
        for value in [op.rawValue, UInt32(json.count)] {
            withUnsafeBytes(of: value.littleEndian) { packet.append(contentsOf: $0) }
        }
        packet.append(json)
        try packet.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + sent, raw.count - sent)
                guard n > 0 else { throw DiscordError.disconnected }
                sent += n
            }
        }
    }

    private func read() throws -> (Op, [String: Any]) {
        let header = try read(8)
        let op = header.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        let length = header.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
        guard let op = Op(rawValue: op), length < 1 << 20 else { throw DiscordError.disconnected }
        let body = try JSONSerialization.jsonObject(with: Data(read(Int(length)))) as? [String: Any]
        return (op, body ?? [:])
    }

    private func read(_ count: Int) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + got, count - got) }
            guard n > 0 else { throw DiscordError.disconnected }
            got += n
        }
        return buffer
    }
}
