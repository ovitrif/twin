import Foundation

// A local socket per mirror window, so `twin shot` and `twin record` capture
// through it: ~/.local/state/twin/capture-<pid>.sock, owner-only. One
// request line per connection, one reply line:
//
//   hello                  ok <panes shown, comma-separated: android,iphone>
//   shot [target]          ok <saved file>
//   record start [target]  ok recording <target>
//   record stop            ok <saved file>
//
// target is both (the default), android (or pixel) or iphone. Errors reply
// `error <why>`.

final class CaptureServer {
    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/twin", isDirectory: true)
    }

    let path: String
    private let handle: (String, @escaping (String) -> Void) -> Void
    private var fd: Int32 = -1
    private let queue = DispatchQueue(label: "twin.capture.server")

    /// `handle` runs on the main thread with the request and a reply callback
    init(handle: @escaping (String, @escaping (String) -> Void) -> Void) {
        path = Self.folder.appendingPathComponent("capture-\(getpid()).sock").path
        self.handle = handle
    }

    func start() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        unlink(path)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { close(fd); fd = -1; return }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 8) == 0 else { close(fd); fd = -1; return }
        chmod(path, 0o600)
        let listener = fd
        queue.async { [weak self] in
            while true {
                let client = accept(listener, nil, nil)
                if client < 0 {
                    if errno == EINTR { continue }
                    return
                }
                self?.serve(client)
            }
        }
    }

    private func serve(_ client: Int32) {
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var noSigPipe: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while !data.contains(0x0A), data.count < 4096 {
            let n = read(client, &buffer, buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        let line = String(decoding: data.prefix { $0 != 0x0A }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // Each reply goes out once, then the connection closes
        let done = DispatchSemaphore(value: 0)
        var reply = "error no reply"
        // In every mode, so a request is answered while a menu or sheet is open
        RunLoop.main.perform(inModes: [.common, .eventTracking, .modalPanel]) {
            self.handle(line) { text in
                reply = text
                done.signal()
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        // A recording can take a while to finish writing
        _ = done.wait(timeout: .now() + 60)
        let out = Array((reply + "\n").utf8)
        _ = out.withUnsafeBytes { write(client, $0.baseAddress, out.count) }
        close(client)
    }

    func stop() {
        if fd >= 0 { close(fd) }
        fd = -1
        unlink(path)
    }

    /// Runs a request against `capturer`, through `bar` so the window shows it
    static func handle(_ line: String, capturer: Capturer, reply: @escaping (String) -> Void) {
        let words = line.split(separator: " ").map(String.init)
        func target(_ index: Int) -> CaptureTarget? {
            guard index < words.count else { return .both }
            return CaptureTarget(argument: words[index])
        }
        switch words.first?.lowercased() {
        case "hello":
            reply("ok " + capturer.sources().map { $0.side == .android ? "android" : "iphone" }.joined(separator: ","))
        case "shot":
            guard let target = target(1) else { return reply("error unknown target \(words[1]): use both, android or iphone") }
            do { reply("ok " + (try capturer.screenshot(target)).path) } catch { reply("error " + error.localizedDescription) }
        case "record":
            switch words.count > 1 ? words[1].lowercased() : "" {
            case "start":
                guard let target = target(2) else { return reply("error unknown target \(words[2]): use both, android or iphone") }
                do {
                    try capturer.startRecording(target)
                    reply("ok recording \((capturer.recordingTarget ?? target).rawValue)")
                } catch { reply("error " + error.localizedDescription) }
            case "stop":
                capturer.stopRecording { result in
                    switch result {
                    case .success(let url): reply("ok " + url.path)
                    case .failure(let error): reply("error " + error.localizedDescription)
                    }
                }
            default:
                reply("error use record start [target] or record stop")
            }
        default:
            reply("error unknown request: use hello, shot or record")
        }
    }
}
