import Foundation
import Network

/// 只监听 127.0.0.1 的极简静态文件服务。
/// 目的：让 WKWebView 以 http 源加载页面 —— file:// 源在 iOS 上取不到 localStorage、cookie，
/// 且 fetch 会被按 null origin 处理；走 loopback http 则一切按普通网页规则运行。
final class LocalHTTPServer {

    private let root: URL
    private let queue = DispatchQueue(label: "com.zhudong.wzw.http", qos: .userInitiated)
    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    private(set) var isRunning = false

    private static let mimeTypes: [String: String] = [
        "html": "text/html; charset=utf-8",
        "htm": "text/html; charset=utf-8",
        "js": "application/javascript; charset=utf-8",
        "mjs": "application/javascript; charset=utf-8",
        "css": "text/css; charset=utf-8",
        "json": "application/json; charset=utf-8",
        "png": "image/png",
        "jpg": "image/jpeg",
        "jpeg": "image/jpeg",
        "gif": "image/gif",
        "svg": "image/svg+xml",
        "ico": "image/x-icon",
        "webp": "image/webp",
        "woff": "font/woff",
        "woff2": "font/woff2",
        "ttf": "font/ttf",
        "otf": "font/otf",
        "txt": "text/plain; charset=utf-8",
        "map": "application/json; charset=utf-8",
        "wasm": "application/wasm",
        "mp3": "audio/mpeg",
        "mp4": "video/mp4"
    ]

    init(root: URL) {
        self.root = root
    }

    deinit {
        stop()
    }

    @discardableResult
    func start() -> Bool {
        stop()

        for attempt in 0..<8 {
            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
                    tcp.noDelay = true
                    tcp.connectionTimeout = 5
                }
                // 只绑回环，避免 iOS 14+ 的本地网络权限弹窗，也避免暴露到局域网
                let wanted: NWEndpoint.Port = attempt == 0
                    ? .any
                    : NWEndpoint.Port(rawValue: UInt16(41000 + Int.random(in: 0..<2000)))!
                params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: wanted)

                let listener = try NWListener(using: params)
                let sem = DispatchSemaphore(value: 0)

                listener.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready:
                        self?.port = listener.port?.rawValue ?? 0
                        self?.isRunning = (self?.port ?? 0) > 0
                        sem.signal()
                    case .failed, .cancelled:
                        self?.isRunning = false
                        sem.signal()
                    default:
                        break
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    self?.accept(connection)
                }
                listener.start(queue: queue)
                self.listener = listener

                _ = sem.wait(timeout: .now() + 3)
                if isRunning && port > 0 {
                    return true
                }
                listener.cancel()
                self.listener = nil
                isRunning = false
                port = 0
            } catch {
                self.listener?.cancel()
                self.listener = nil
                isRunning = false
                port = 0
            }
        }
        return false
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
        port = 0
    }

    // MARK: - 连接处理

    private func accept(_ connection: NWConnection) {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.receive(on: connection)
            case .failed, .cancelled:
                connection.cancel()
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, error in
            guard let self = self, error == nil, let data = data, !data.isEmpty else {
                connection.cancel()
                return
            }
            let response = self.makeResponse(for: data)
            connection.send(content: response, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }

    // MARK: - 请求解析

    private func makeResponse(for request: Data) -> Data {
        guard let text = String(data: request, encoding: .utf8),
              let requestLine = text.components(separatedBy: "\r\n").first else {
            return Self.plain(400, "Bad Request")
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return Self.plain(400, "Bad Request") }

        let method = String(parts[0]).uppercased()
        guard method == "GET" || method == "HEAD" else {
            return Self.plain(405, "Method Not Allowed")
        }

        var path = String(parts[1])
        if let q = path.firstIndex(of: "?") { path = String(path[path.startIndex..<q]) }
        if let h = path.firstIndex(of: "#") { path = String(path[path.startIndex..<h]) }
        path = path.removingPercentEncoding ?? path
        if path.isEmpty || path == "/" { path = "/index.html" }
        if path.hasPrefix("/") { path.removeFirst() }

        let rootPath = root.standardizedFileURL.path
        var target = root.appendingPathComponent(path)
        let targetPath = target.standardizedFileURL.path
        guard targetPath == rootPath || targetPath.hasPrefix(rootPath + "/") else {
            return Self.plain(403, "Forbidden")
        }

        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: targetPath, isDirectory: &isDir), isDir.boolValue {
            target = target.appendingPathComponent("index.html")
        }
        guard let body = try? Data(contentsOf: target) else {
            return Self.plain(404, "Not Found")
        }

        let mime = Self.mimeTypes[target.pathExtension.lowercased()] ?? "application/octet-stream"
        var head = "HTTP/1.1 200 OK\r\n"
        head += "Content-Type: \(mime)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-cache, no-store, must-revalidate\r\n"
        head += "Access-Control-Allow-Origin: *\r\n"
        head += "Connection: close\r\n\r\n"

        var out = Data(head.utf8)
        if method == "GET" { out.append(body) }
        return out
    }

    private static func plain(_ code: Int, _ message: String) -> Data {
        let body = Data(message.utf8)
        var head = "HTTP/1.1 \(code) \(message)\r\n"
        head += "Content-Type: text/plain; charset=utf-8\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Connection: close\r\n\r\n"
        var out = Data(head.utf8)
        out.append(body)
        return out
    }
}
