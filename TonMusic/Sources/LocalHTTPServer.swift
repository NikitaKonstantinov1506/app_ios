import Foundation
import Network

/// Минимальный HTTP-сервер на 127.0.0.1:8765 (замена NanoHTTPD из Android-версии).
final class LocalHTTPServer {
    static let shared = LocalHTTPServer()
    static let port: UInt16 = 8765

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "app.ton.player.server")
    private let work = DispatchQueue(label: "app.ton.player.api", attributes: .concurrent)

    private init() {}

    func start() {
        if listener != nil { return }
        guard let port = NWEndpoint.Port(rawValue: Self.port) else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: port)
        do {
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] conn in
                self?.accept(conn)
            }
            l.stateUpdateHandler = { state in
                if case .failed(let e) = state {
                    NSLog("TonServer failed: %@", String(describing: e))
                }
            }
            l.start(queue: queue)
            listener = l
        } catch {
            NSLog("TonServer start error: %@", String(describing: error))
        }
    }

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self = self else {
                conn.cancel()
                return
            }
            if error != nil {
                conn.cancel()
                return
            }
            var buf = buffer
            if let d = data { buf.append(d) }
            if isComplete && buf.isEmpty {
                conn.cancel()
                return
            }
            let marker = Data("\r\n\r\n".utf8)
            if let headerEnd = buf.range(of: marker) {
                let headData = buf.subdata(in: 0..<headerEnd.lowerBound)
                let head = String(data: headData, encoding: .utf8) ?? ""
                let lines = head.components(separatedBy: "\r\n")
                var contentLength = 0
                for line in lines.dropFirst() {
                    let lower = line.lowercased()
                    if lower.hasPrefix("content-length:") {
                        let v = line.components(separatedBy: ":").dropFirst().joined(separator: ":")
                            .trimmingCharacters(in: .whitespaces)
                        contentLength = Int(v) ?? 0
                        break
                    }
                }
                let bodySoFar = buf.subdata(in: headerEnd.upperBound..<buf.endIndex)
                if bodySoFar.count >= contentLength {
                    let body = bodySoFar.prefix(contentLength)
                    let request = HTTPRequest.parse(head: head, body: Data(body))
                    self.work.async {
                        let resp = ApiRouter.shared.handle(request)
                        self.send(resp, on: conn)
                    }
                    return
                }
            } else if buf.count > 256 * 1024 {
                conn.cancel()
                return
            }
            if buf.count > 8 * 1024 * 1024 {
                conn.cancel()
                return
            }
            self.receive(conn, buffer: buf)
        }
    }

    private func send(_ resp: HTTPResponse, on conn: NWConnection) {
        var headers = resp.headers
        headers["Content-Length"] = String(resp.body.count)
        headers["Connection"] = "close"
        headers["Access-Control-Allow-Origin"] = "*"
        headers["Access-Control-Allow-Methods"] = "GET, POST, PUT, DELETE, OPTIONS"
        headers["Access-Control-Allow-Headers"] = "Content-Type"
        if headers["Content-Type"] == nil {
            headers["Content-Type"] = "application/json; charset=utf-8"
        }
        let statusText: String
        switch resp.status {
        case 200: statusText = "OK"
        case 204: statusText = "No Content"
        case 301: statusText = "Moved Permanently"
        case 302: statusText = "Found"
        case 400: statusText = "Bad Request"
        case 404: statusText = "Not Found"
        default: statusText = "Internal Server Error"
        }
        var head = "HTTP/1.1 \(resp.status) \(statusText)\r\n"
        for (k, v) in headers {
            head += "\(k): \(v)\r\n"
        }
        head += "\r\n"
        var out = Data(head.utf8)
        if resp.status != 204 {
            out.append(resp.body)
        }
        conn.send(content: out, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }
}

struct HTTPResponse {
    var status: Int = 200
    var headers: [String: String] = [:]
    var body: Data = Data()
}

struct HTTPRequest {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]
    let body: Data

    static func parse(head: String, body: Data) -> HTTPRequest {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").components(separatedBy: " ")
        let method = parts.count > 0 ? parts[0] : "GET"
        let target = parts.count > 1 ? parts[1] : "/"
        var path = target
        var query: [String: String] = [:]
        if let qi = target.firstIndex(of: "?") {
            path = String(target[..<qi])
            let qs = String(target[target.index(after: qi)...])
            for pair in qs.components(separatedBy: "&") {
                if pair.isEmpty { continue }
                let kv = pair.components(separatedBy: "=")
                let k = percentDecode(kv[0])
                let v = kv.count > 1 ? percentDecode(kv.dropFirst().joined(separator: "=")) : ""
                query[k] = v
            }
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let c = line.firstIndex(of: ":") {
                let k = line[..<c].lowercased()
                let v = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }
        return HTTPRequest(method: method, path: path, query: query, headers: headers, body: body)
    }
}
