import Foundation
import Network

/// 帧来源：最新单帧 + 逐帧订阅（供 MJPEG 推流）。
protocol FrameSource: AnyObject {
    func currentFrame() -> (data: Data, seq: UInt64)?
    func addSubscriber(_ callback: @escaping (Data, UInt64) -> Void) -> UUID
    func removeSubscriber(_ id: UUID)
}

/// 极简 HTTP 服务：
///   GET /shot.jpg   -> 最新一帧 JPEG（单帧抓拍，低延迟）
///   GET /videofeed  -> MJPEG 实时流（浏览器 / OpenCV 可直接打开）
///   GET /           -> 预览页面
final class HTTPServer {
    weak var source: FrameSource?

    private let port: UInt16
    private let queue = DispatchQueue(label: "http.server")
    private var listener: NWListener?
    private var mjpegClients: [ObjectIdentifier: MJPEGClient] = [:] // 仅在 queue 上访问

    init(port: UInt16) {
        self.port = port
    }

    func start() {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            print("HTTP 服务启动失败: \(error)")
        }
    }

    // MARK: - 请求接收

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(connection, buffer: Data())
    }

    private func receiveRequest(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            if let range = buf.range(of: Data("\r\n\r\n".utf8)) {
                let header = String(data: buf[..<range.lowerBound], encoding: .utf8) ?? ""
                let requestLine = header.components(separatedBy: "\r\n").first ?? ""
                let parts = requestLine.split(separator: " ")
                let path = parts.count >= 2 ? String(parts[1]) : "/"
                self.route(path: path, connection: connection)
            } else if isComplete || error != nil || buf.count > 1_048_576 {
                connection.cancel()
            } else {
                self.receiveRequest(connection, buffer: buf)
            }
        }
    }

    // MARK: - 路由

    private func route(path: String, connection: NWConnection) {
        let cleanPath = path.split(separator: "?").first.map(String.init) ?? "/"
        switch cleanPath {
        case "/shot.jpg", "/shot", "/jpeg":
            if let frame = source?.currentFrame() {
                sendResponse(connection, status: "200 OK", contentType: "image/jpeg", body: frame.data)
            } else {
                sendResponse(connection, status: "503 Service Unavailable",
                             contentType: "text/plain; charset=utf-8", body: Data("相机尚未产生帧".utf8))
            }
        case "/videofeed", "/video", "/mjpeg":
            startMJPEG(connection)
        case "/":
            let html = """
            <html><head><meta charset="utf-8"><title>IP Camera</title></head>
            <body style="font-family:sans-serif">
            <h3>IP Camera 640&times;480</h3>
            <img src="/videofeed" width="640" height="480">
            <p>单帧: <a href="/shot.jpg">/shot.jpg</a> &nbsp; 视频流: /videofeed</p>
            </body></html>
            """
            sendResponse(connection, status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(html.utf8))
        default:
            sendResponse(connection, status: "404 Not Found",
                         contentType: "text/plain; charset=utf-8", body: Data("not found".utf8))
        }
    }

    private func sendResponse(_ connection: NWConnection, status: String, contentType: String, body: Data) {
        let head = "HTTP/1.1 \(status)\r\n"
            + "Server: IPCamera\r\n"
            + "Content-Type: \(contentType)\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Cache-Control: no-cache, no-store\r\n"
            + "Pragma: no-cache\r\n"
            + "Access-Control-Allow-Origin: *\r\n"
            + "Connection: close\r\n\r\n"
        var out = Data(head.utf8)
        out.append(body)
        connection.send(content: out, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - MJPEG 推流

    private final class MJPEGClient {
        let connection: NWConnection
        var sending = false
        var stopped = false
        var subscriberID: UUID?
        init(_ connection: NWConnection) { self.connection = connection }
    }

    private func startMJPEG(_ connection: NWConnection) {
        let client = MJPEGClient(connection)
        mjpegClients[ObjectIdentifier(connection)] = client
        connection.stateUpdateHandler = { [weak self, weak client] state in
            switch state {
            case .failed, .cancelled:
                self?.queue.async { self?.stop(client: client) }
            default:
                break
            }
        }
        let header = "HTTP/1.1 200 OK\r\n"
            + "Server: IPCamera\r\n"
            + "Connection: close\r\n"
            + "Cache-Control: no-cache, no-store\r\n"
            + "Pragma: no-cache\r\n"
            + "Access-Control-Allow-Origin: *\r\n"
            + "Content-Type: multipart/x-mixed-replace; boundary=frame\r\n\r\n"
        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self, weak client] error in
            guard let self, let client else { connection.cancel(); return }
            self.queue.async {
                if error != nil { self.stop(client: client); return }
                client.subscriberID = self.source?.addSubscriber { [weak self, weak client] data, _ in
                    self?.queue.async {
                        guard let self, let client else { return }
                        self.sendFrame(data, to: client)
                    }
                }
                // 立即发一帧，客户端无需等待下一帧
                if let frame = self.source?.currentFrame() {
                    self.sendFrame(frame.data, to: client)
                }
            }
        })
    }

    /// 客户端来不及接收时直接丢帧，永远只推最新帧，避免延迟累积。
    private func sendFrame(_ jpeg: Data, to client: MJPEGClient) {
        guard !client.stopped, !client.sending else { return }
        client.sending = true
        var part = Data("--frame\r\nContent-Type: image/jpeg\r\nContent-Length: \(jpeg.count)\r\n\r\n".utf8)
        part.append(jpeg)
        part.append(Data("\r\n".utf8))
        client.connection.send(content: part, completion: .contentProcessed { [weak self, weak client] error in
            self?.queue.async {
                guard let self, let client else { return }
                client.sending = false
                if error != nil { self.stop(client: client) }
            }
        })
    }

    private func stop(client: MJPEGClient?) {
        guard let client, !client.stopped else { return }
        client.stopped = true
        if let id = client.subscriberID {
            source?.removeSubscriber(id)
        }
        mjpegClients.removeValue(forKey: ObjectIdentifier(client.connection))
        client.connection.stateUpdateHandler = nil
        client.connection.cancel()
    }
}
