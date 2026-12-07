import Foundation
import Network

// Servidor HTTP mínimo para el control remoto: lo justo para servir una página, un API en JSON y archivos
// de audio por tramos, dentro de la red local. Solo depende de Foundation y Network.

struct HTTPRequest {
    var method: String
    /// Ruta ya descodificada, sin la parte de consulta.
    var path: String
    /// Cabeceras con el nombre en minúsculas.
    var headers: [String: String]
    var body: Data
}

struct HTTPResponse {
    var status = 200
    var headers: [(String, String)] = []
    var body = Data()

    static func data(_ data: Data, type: String, cache: String = "no-store") -> HTTPResponse {
        HTTPResponse(headers: [("Content-Type", type), ("Cache-Control", cache)], body: data)
    }

    static func text(_ text: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", "text/plain; charset=utf-8"), ("Cache-Control", "no-store")], body: Data(text.utf8))
    }

    static func json(_ object: Any, status: Int = 200) -> HTTPResponse {
        let body = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return HTTPResponse(status: status, headers: [("Content-Type", "application/json; charset=utf-8"), ("Cache-Control", "no-store")], body: body)
    }

    static func redirect(to location: String) -> HTTPResponse {
        HTTPResponse(status: 302, headers: [("Location", location)])
    }

    static let notFound = text("No encontrado", status: 404)

    /// Un archivo completo o, si la petición trae `Range`, solo el tramo pedido (lo necesita el reproductor del teléfono).
    static func file(_ data: Data, type: String, range header: String?) -> HTTPResponse {
        let common = [("Content-Type", type), ("Accept-Ranges", "bytes"), ("Cache-Control", "private, max-age=3600")]
        guard let header else { return HTTPResponse(headers: common, body: data) }
        guard let range = HTTPParse.byteRange(header, size: data.count) else {
            return HTTPResponse(status: 416, headers: [("Content-Range", "bytes */\(data.count)")])
        }
        let slice = data.subdata(in: (data.startIndex + range.lowerBound)..<(data.startIndex + range.upperBound))
        return HTTPResponse(status: 206, headers: common + [("Content-Range", "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(data.count)")], body: slice)
    }

    fileprivate static let reasons = [200: "OK", 206: "Partial Content", 302: "Found", 400: "Bad Request", 403: "Forbidden", 404: "Not Found",
                                      413: "Payload Too Large", 416: "Range Not Satisfiable", 500: "Internal Server Error"]

    /// Bytes que se envían por la conexión. Con `head`, solo las cabeceras.
    func serialized(head: Bool, close: Bool) -> Data {
        var text = "HTTP/1.1 \(status) \(HTTPResponse.reasons[status] ?? "OK")\r\n"
        for (name, value) in headers { text += "\(name): \(value)\r\n" }
        text += "Content-Length: \(body.count)\r\nConnection: \(close ? "close" : "keep-alive")\r\n\r\n"
        var out = Data(text.utf8)
        if !head { out.append(body) }
        return out
    }
}

enum HTTPParse {
    static let maxHeader = 32 * 1024
    static let maxBody = 256 * 1024

    enum Result {
        case incomplete
        case invalid(Int)
        case request(HTTPRequest, consumed: Int)
    }

    /// Intenta sacar una petición completa del principio de `buffer`.
    static func parse(_ buffer: Data) -> Result {
        let separator = Data("\r\n\r\n".utf8)
        guard let end = buffer.range(of: separator) else { return buffer.count > maxHeader ? .invalid(400) : .incomplete }
        guard let head = String(data: buffer[buffer.startIndex..<end.lowerBound], encoding: .utf8) else { return .invalid(400) }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count == 3, first[2].hasPrefix("HTTP/1.") else { return .invalid(400) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0 else { return .invalid(400) }
        guard length <= maxBody else { return .invalid(413) }
        let headerBytes = buffer.distance(from: buffer.startIndex, to: end.upperBound)
        guard buffer.count >= headerBytes + length else { return .incomplete }
        let target = String(first[1])
        let rawPath = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "/"
        guard let path = rawPath.removingPercentEncoding, path.hasPrefix("/"), !path.contains("..") else { return .invalid(400) }
        let body = buffer.subdata(in: end.upperBound..<buffer.index(end.upperBound, offsetBy: length))
        return .request(HTTPRequest(method: String(first[0]).uppercased(), path: path, headers: headers, body: body), consumed: headerBytes + length)
    }

    /// Tramo pedido con `Range: bytes=a-b`, `bytes=a-` o `bytes=-n`. Devuelve nil si no se puede atender.
    static func byteRange(_ header: String, size: Int) -> Range<Int>? {
        let value = header.trimmingCharacters(in: .whitespaces)
        guard size > 0, value.hasPrefix("bytes="), !value.contains(",") else { return nil }
        let parts = value.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        if parts[0].isEmpty {
            guard let suffix = Int(parts[1]), suffix > 0 else { return nil }
            return max(0, size - suffix)..<size
        }
        guard let start = Int(parts[0]), start >= 0, start < size else { return nil }
        if parts[1].isEmpty { return start..<size }
        guard let end = Int(parts[1]), end >= start else { return nil }
        return start..<min(end + 1, size)
    }
}

/// Atiende peticiones HTTP en un puerto. El manejador se llama en la cola del servidor y puede responder más tarde.
final class HTTPServer {
    typealias Handler = (HTTPRequest, @escaping (HTTPResponse) -> Void) -> Void

    private let queue = DispatchQueue(label: "salsamania.remote.http")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: HTTPConnection] = [:]
    private let handler: Handler
    private(set) var port: UInt16 = 0

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    /// Abre el primer puerto libre de `ports`. Lanza el último error si ninguno se puede abrir.
    func start(ports: [UInt16]) throws {
        stop()
        var lastError: Error = NWError.posix(.EADDRINUSE)
        for candidate in ports {
            do {
                try open(candidate)
                return
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private func open(_ candidate: UInt16) throws {
        // Se comprueba antes con un socket normal: NWListener avisa de un puerto ocupado solo más tarde, por su manejador de estado.
        guard HTTPServer.isFree(candidate), let nwPort = NWEndpoint.Port(rawValue: candidate) else { throw NWError.posix(.EADDRINUSE) }
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: nwPort)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        self.listener = listener
        port = candidate
    }

    private static func isFree(_ port: UInt16) -> Bool {
        let fd = socket(AF_INET6, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in6()
        address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        address.sin6_family = sa_family_t(AF_INET6)
        address.sin6_port = port.bigEndian
        address.sin6_addr = in6addr_any
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) == 0 }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        port = 0
        queue.async { [weak self] in
            self?.connections.values.forEach { $0.cancel() }
            self?.connections = [:]
        }
    }

    private func accept(_ connection: NWConnection) {
        // Demasiadas conexiones abiertas a la vez: no es un teléfono usando el control.
        guard connections.count < 64 else {
            connection.cancel()
            return
        }
        let item = HTTPConnection(connection: connection, handler: handler)
        let key = ObjectIdentifier(item)
        connections[key] = item
        item.onClose = { [weak self] in self?.connections[key] = nil }
        item.start(queue: queue)
    }
}

/// Una conexión: lee peticiones una tras otra (keep-alive) y envía cada respuesta antes de leer la siguiente.
private final class HTTPConnection {
    private let connection: NWConnection
    private let handler: HTTPServer.Handler
    private var buffer = Data()
    private var queue: DispatchQueue?
    private var closed = false
    var onClose: (() -> Void)?

    init(connection: NWConnection, handler: @escaping HTTPServer.Handler) {
        self.connection = connection
        self.handler = handler
    }

    func start(queue: DispatchQueue) {
        self.queue = queue
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.finish()
            default: break
            }
        }
        connection.start(queue: queue)
        read()
    }

    func cancel() {
        connection.cancel()
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        connection.cancel()
        onClose?()
        onClose = nil
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data { self.buffer.append(data) }
            if error != nil || (isComplete && self.buffer.isEmpty) {
                self.finish()
                return
            }
            self.process(peerClosed: isComplete)
        }
    }

    private func process(peerClosed: Bool) {
        switch HTTPParse.parse(buffer) {
        case .incomplete:
            if peerClosed { finish() } else { read() }
        case .invalid(let status):
            send(HTTPResponse.text("Petición no válida", status: status), head: false, close: true)
        case .request(let request, let consumed):
            buffer.removeSubrange(buffer.startIndex..<buffer.index(buffer.startIndex, offsetBy: consumed))
            let close = peerClosed || request.headers["connection"]?.lowercased() == "close"
            handler(request) { [weak self] response in
                self?.queue?.async { self?.send(response, head: request.method == "HEAD", close: close) }
            }
        }
    }

    private func send(_ response: HTTPResponse, head: Bool, close: Bool) {
        guard !closed else { return }
        connection.send(content: response.serialized(head: head, close: close), completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if close || error != nil {
                self.finish()
            } else if self.buffer.isEmpty {
                self.read()
            } else {
                self.process(peerClosed: false)
            }
        })
    }
}

/// Direcciones con las que otro aparato de la red llega a este Mac.
enum LocalNetwork {
    /// Nombre Bonjour del Mac ("MacBook-de-Ana.local"): no cambia aunque el router le dé otra dirección IP.
    static var bonjourName: String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count) == 0 else { return nil }
        let name = String(cString: buffer)
        return name.hasSuffix(".local") ? name : nil
    }

    /// Direcciones IPv4 de las interfaces de red activas (Wi-Fi, cable), sin la local 127.0.0.1.
    static var ipv4Addresses: [String] {
        var result: [String] = []
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var cursor = first
        while let item = cursor {
            defer { cursor = item.pointee.ifa_next }
            let flags = Int32(item.pointee.ifa_flags)
            guard let address = item.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            guard String(cString: item.pointee.ifa_name).hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let text = String(cString: host)
                // 169.254.x.x es la dirección que el Mac se pone solo cuando no hay red: desde el teléfono no sirve.
                if !text.hasPrefix("169.254.") { result.append(text) }
            }
        }
        return result
    }
}
