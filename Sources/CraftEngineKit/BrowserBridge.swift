import Darwin
import Foundation

/// How a builder's tool server reaches the browser a person is looking at in the app: a Unix socket
/// the running app listens on, readable only by this user. One request per connection: a line of
/// JSON (`{"op": "page", "project": …}`), answered by a line of JSON.
public enum BrowserBridge {
    /// The environment variable that names the socket. The app sets it for the engine it starts, so
    /// the builders' tool servers find it; without it they use `defaultPath`.
    public static let environmentKey = "CRAFT_ANYTHING_BROWSER_SOCKET"

    /// The app's socket when nothing names another: in its Application Support folder.
    public static var defaultPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CraftAnythingNative/browser.sock").path
    }

    public static func path(in environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        environment[environmentKey].flatMap { $0.isEmpty ? nil : $0 } ?? defaultPath
    }

    /// Send `request` to the app and wait for its answer. Nil when no app is listening there (or it
    /// didn't answer within `timeout`).
    public static func send(_ request: JSONValue, to path: String, timeout: TimeInterval = 30) async -> JSONValue? {
        await Task.detached {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            guard var addr = address(path) else { return nil }
            let connected = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard connected == 0 else { return nil }
            guard writeAll(fd, Data((request.compact() + "\n").utf8)), let line = readLine(fd) else { return nil }
            return JSONValue.parse(line)
        }.value
    }

    static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return addr
    }

    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { buf in
            var sent = 0
            while sent < buf.count {
                let n = write(fd, buf.baseAddress!.advanced(by: sent), buf.count - sent)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    /// Up to the first newline (or the end), at most 8 MB.
    static func readLine(_ fd: Int32) -> String? {
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while data.count < 8 << 20 {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            data.append(contentsOf: chunk[0..<n])
            if chunk[0..<n].contains(0x0A) { break }
        }
        guard !data.isEmpty else { return nil }
        if let nl = data.firstIndex(of: 0x0A) { data = data[..<nl] }
        return String(decoding: data, as: UTF8.self)
    }
}

/// The app's end of the bridge: listens on `path` and answers each request with `handle`.
public final class BrowserBridgeServer: @unchecked Sendable {
    public typealias Handler = @Sendable (JSONValue) async -> JSONValue

    public let path: String
    private let handle: Handler
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?

    public init(path: String, handle: @escaping Handler) {
        self.path = path
        self.handle = handle
    }

    /// Start listening, replacing a socket left by an app that's gone. Throws when it can't.
    public func start() throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, var addr = BrowserBridge.address(path) else { throw POSIXError(.EINVAL) }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 8) == 0 else {
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        chmod(path, 0o600)
        self.fd = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global())
        source.setEventHandler { [weak self] in self?.accept() }
        source.resume()
        self.source = source
    }

    public func stop() {
        source?.cancel()
        source = nil
        if fd >= 0 { close(fd) }
        fd = -1
        unlink(path)
    }

    deinit { stop() }

    private func accept() {
        let client = Darwin.accept(fd, nil, nil)
        guard client >= 0 else { return }
        let handle = self.handle
        Task.detached {
            defer { close(client) }
            var tv = timeval(tv_sec: 10, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            guard let line = BrowserBridge.readLine(client), let request = JSONValue.parse(line) else { return }
            let reply = await handle(request)
            _ = BrowserBridge.writeAll(client, Data((reply.compact() + "\n").utf8))
        }
    }
}
