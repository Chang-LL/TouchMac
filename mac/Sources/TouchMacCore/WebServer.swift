import Foundation
import Network
import CryptoKit

// MARK: - RFC 6455 WebSocket Frame Codec (exposed for unit tests)

public enum WebSocketOpcode: UInt8, Sendable {
    case continuation = 0x0
    case text = 0x1
    case binary = 0x2
    case close = 0x8
    case ping = 0x9
    case pong = 0xA
}

public struct WebSocketFrame: Equatable, Sendable {
    public let fin: Bool
    public let opcode: WebSocketOpcode
    public let payload: Data

    public init(fin: Bool = true, opcode: WebSocketOpcode, payload: Data) {
        self.fin = fin
        self.opcode = opcode
        self.payload = payload
    }
}

public enum WebSocketCodec {
    private static let magicGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    public static func acceptKey(for clientKey: String) -> String {
        let combined = clientKey.trimmingCharacters(in: .whitespacesAndNewlines) + magicGUID
        let digest = Insecure.SHA1.hash(data: Data(combined.utf8))
        return Data(digest).base64EncodedString()
    }

    /// Encodes a server-to-client (unmasked) WebSocket frame.
    public static func encodeFrame(opcode: WebSocketOpcode, payload: Data, fin: Bool = true) -> Data {
        var header = Data(capacity: 10)
        header.append((fin ? 0x80 : 0x00) | opcode.rawValue)

        let length = payload.count
        if length < 126 {
            header.append(UInt8(length))
        } else if length <= Int(UInt16.max) {
            header.append(126)
            var len16 = UInt16(length).bigEndian
            withUnsafeBytes(of: &len16) { header.append(contentsOf: $0) }
        } else {
            header.append(127)
            var len64 = UInt64(length).bigEndian
            withUnsafeBytes(of: &len64) { header.append(contentsOf: $0) }
        }

        var out = Data(capacity: header.count + payload.count)
        out.append(header)
        out.append(payload)
        return out
    }

    /// Attempts to decode one complete WebSocket frame from the front of `buffer`.
    /// Removes consumed bytes from `buffer` on success.
    public static func decodeNextFrame(from buffer: inout Data) -> WebSocketFrame? {
        guard buffer.count >= 2 else { return nil }
        let start = buffer.startIndex
        let b0 = buffer[start]
        let b1 = buffer[start + 1]

        let fin = (b0 & 0x80) != 0
        guard let opcode = WebSocketOpcode(rawValue: b0 & 0x0F) else {
            buffer.removeAll()
            return nil
        }
        let masked = (b1 & 0x80) != 0
        var payloadLen = UInt64(b1 & 0x7F)
        var offset = 2

        if payloadLen == 126 {
            guard buffer.count >= offset + 2 else { return nil }
            payloadLen = (UInt64(buffer[start + offset]) << 8) | UInt64(buffer[start + offset + 1])
            offset += 2
        } else if payloadLen == 127 {
            guard buffer.count >= offset + 8 else { return nil }
            var val: UInt64 = 0
            for i in 0..<8 {
                val = (val << 8) | UInt64(buffer[start + offset + i])
            }
            payloadLen = val
            offset += 8
        }

        let maskLen = masked ? 4 : 0
        let totalLen = offset + maskLen + Int(payloadLen)
        guard buffer.count >= totalLen else { return nil }

        var payload: Data
        if masked {
            let maskStart = start + offset
            let m0 = buffer[maskStart]
            let m1 = buffer[maskStart + 1]
            let m2 = buffer[maskStart + 2]
            let m3 = buffer[maskStart + 3]
            let mask = [m0, m1, m2, m3]
            let payloadStart = maskStart + 4
            var bytes = [UInt8](repeating: 0, count: Int(payloadLen))
            for i in 0..<Int(payloadLen) {
                bytes[i] = buffer[payloadStart + i] ^ mask[i & 3]
            }
            payload = Data(bytes)
        } else {
            let payloadStart = start + offset
            payload = Data(buffer[payloadStart..<(payloadStart + Int(payloadLen))])
        }

        buffer.removeFirst(totalLen)
        return WebSocketFrame(fin: fin, opcode: opcode, payload: payload)
    }
}

// MARK: - WebSocket Client Session

public final class WebSocketClient: @unchecked Sendable {
    public let id: UUID = UUID()
    public let remoteAddress: String
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let sendLock = NSLock()
    private var isClosed = false
    private var _isAuthorized = false
    private var inFlightJPEG = false
    private var inFlightH264Count = 0
    private var inFlightAudioCount = 0
    private var awaitingH264Keyframe = true

    public var isAuthorized: Bool {
        sendLock.withLock { _isAuthorized }
    }

    public func setAuthorized(_ authorized: Bool) {
        sendLock.withLock {
            _isAuthorized = authorized
            if authorized {
                awaitingH264Keyframe = true
            }
        }
    }

    public var onTextMessage: ((WebSocketClient, String) -> Void)?
    public var onDisconnect: ((WebSocketClient) -> Void)?

    private var readBuffer = Data()
    private var fragmentedOpcode: WebSocketOpcode?
    private var fragmentedBuffer = Data()

    init(connection: NWConnection, remoteAddress: String, queue: DispatchQueue, initialLeftover: Data) {
        self.connection = connection
        self.remoteAddress = remoteAddress
        self.queue = queue
        if !initialLeftover.isEmpty {
            self.readBuffer.append(initialLeftover)
        }
    }

    func startReading() {
        processReadBuffer()
        receiveNext()
    }

    public func markNeedsH264Keyframe() {
        sendLock.lock()
        awaitingH264Keyframe = true
        sendLock.unlock()
    }

    public func sendText(_ text: String) {
        sendRaw(WebSocketCodec.encodeFrame(opcode: .text, payload: Data(text.utf8)))
    }

    public func sendJSON<T: Encodable>(_ value: T) {
        guard let data = try? JSONEncoder().encode(value),
              let str = String(data: data, encoding: .utf8) else { return }
        sendText(str)
    }

    public func sendH264Init(_ packet: Data) {
        sendLock.lock()
        guard _isAuthorized, !isClosed else {
            sendLock.unlock()
            return
        }
        awaitingH264Keyframe = true
        sendLock.unlock()
        sendRaw(WebSocketCodec.encodeFrame(opcode: .binary, payload: packet))
    }

    public func sendLosslessStillFrame(_ packet: Data) {
        guard isAuthorized else { return }
        sendRaw(WebSocketCodec.encodeFrame(opcode: .binary, payload: packet))
    }

    /// Sends a JPEG frame only if authorized and the previous JPEG frame has finished writing.
    public func sendJPEGFrameIfReady(_ packet: Data) {
        sendLock.lock()
        if isClosed || !_isAuthorized || inFlightJPEG {
            sendLock.unlock()
            return
        }
        inFlightJPEG = true
        sendLock.unlock()

        let frame = WebSocketCodec.encodeFrame(opcode: .binary, payload: packet)
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.sendLock.lock()
            self.inFlightJPEG = false
            self.sendLock.unlock()
            if error != nil {
                self.close()
            }
        })
    }

    /// Sends an H.264 fMP4 fragment with bounded backlog; drops cleanly until next IDR keyframe if congested.
    /// Returns `true` if caller should request a keyframe due to congestion.
    public func sendH264Fragment(_ packet: Data, isKeyframe: Bool) -> Bool {
        sendLock.lock()
        if isClosed || !_isAuthorized {
            sendLock.unlock()
            return false
        }
        if awaitingH264Keyframe {
            guard isKeyframe else {
                sendLock.unlock()
                return false
            }
            awaitingH264Keyframe = false
        }
        if inFlightH264Count >= 6 {
            awaitingH264Keyframe = true
            sendLock.unlock()
            return true
        }
        inFlightH264Count += 1
        sendLock.unlock()

        let frame = WebSocketCodec.encodeFrame(opcode: .binary, payload: packet)
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.sendLock.lock()
            self.inFlightH264Count = max(0, self.inFlightH264Count - 1)
            self.sendLock.unlock()
            if error != nil {
                self.close()
            }
        })
        return false
    }

    public func sendAudioPCM(_ packet: Data) {
        sendLock.lock()
        if isClosed || !_isAuthorized || inFlightAudioCount >= 4 {
            sendLock.unlock()
            return
        }
        inFlightAudioCount += 1
        sendLock.unlock()

        let frame = WebSocketCodec.encodeFrame(opcode: .binary, payload: packet)
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.sendLock.lock()
            self.inFlightAudioCount = max(0, self.inFlightAudioCount - 1)
            self.sendLock.unlock()
            if error != nil {
                self.close()
            }
        })
    }

    public func close() {
        sendLock.lock()
        if isClosed {
            sendLock.unlock()
            return
        }
        isClosed = true
        sendLock.unlock()

        connection.cancel()
        onDisconnect?(self)
    }

    private func sendRaw(_ data: Data) {
        sendLock.lock()
        let closed = isClosed
        sendLock.unlock()
        guard !closed else { return }

        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            if error != nil {
                self?.close()
            }
        })
    }

    private func receiveNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] content, _, isComplete, error in
            guard let self else { return }
            if let data = content, !data.isEmpty {
                self.readBuffer.append(data)
                self.processReadBuffer()
            }
            if isComplete || error != nil {
                self.close()
                return
            }
            self.receiveNext()
        }
    }

    private func processReadBuffer() {
        while let frame = WebSocketCodec.decodeNextFrame(from: &readBuffer) {
            switch frame.opcode {
            case .text:
                if frame.fin {
                    if let text = String(data: frame.payload, encoding: .utf8) {
                        onTextMessage?(self, text)
                    }
                } else {
                    fragmentedOpcode = .text
                    fragmentedBuffer = frame.payload
                }
            case .continuation:
                fragmentedBuffer.append(frame.payload)
                if frame.fin, fragmentedOpcode == .text {
                    if let text = String(data: fragmentedBuffer, encoding: .utf8) {
                        onTextMessage?(self, text)
                    }
                    fragmentedOpcode = nil
                    fragmentedBuffer.removeAll(keepingCapacity: false)
                }
            case .ping:
                sendRaw(WebSocketCodec.encodeFrame(opcode: .pong, payload: frame.payload))
            case .close:
                sendRaw(WebSocketCodec.encodeFrame(opcode: .close, payload: Data()))
                close()
                return
            case .pong, .binary:
                break
            }
        }
    }
}

// MARK: - Single-Port HTTP + WebSocket Server

public final class LocalWebServer: @unchecked Sendable {
    public let port: UInt16
    public let pwaDirectory: URL

    public var onClientConnected: ((WebSocketClient) -> Void)?
    public var onClientDisconnected: ((WebSocketClient) -> Void)?
    public var onClientTextMessage: ((WebSocketClient, String) -> Void)?

    private let queue = DispatchQueue(label: "com.touchmac.webserver", qos: .userInteractive)
    private var listener: NWListener?
    private let clientsLock = NSLock()
    private var clients: [UUID: WebSocketClient] = [:]

    public init(port: UInt16 = 8765, pwaDirectory: URL) {
        self.port = port
        self.pwaDirectory = pwaDirectory
    }

    public func start() throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if let tcpOptions = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcpOptions.noDelay = true
        }
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "TouchMac", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid port \(port)"])
        }
        let listener = try NWListener(using: params, on: nwPort)
        listener.newConnectionHandler = { [weak self] connection in
            self?.handleNewConnection(connection)
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        clientsLock.lock()
        let all = Array(clients.values)
        clients.removeAll()
        clientsLock.unlock()
        for client in all {
            client.close()
        }
    }

    public func connectedClients() -> [WebSocketClient] {
        clientsLock.lock()
        defer { clientsLock.unlock() }
        return Array(clients.values)
    }

    public func authorizedClients() -> [WebSocketClient] {
        clientsLock.lock()
        defer { clientsLock.unlock() }
        return clients.values.filter { $0.isAuthorized }
    }

    public func client(withID id: UUID) -> WebSocketClient? {
        clientsLock.lock()
        defer { clientsLock.unlock() }
        return clients[id]
    }

    public var clientCount: Int {
        clientsLock.lock()
        defer { clientsLock.unlock() }
        return clients.count
    }

    public var authorizedClientCount: Int {
        clientsLock.lock()
        defer { clientsLock.unlock() }
        return clients.values.reduce(0) { $0 + ($1.isAuthorized ? 1 : 0) }
    }

    private func handleNewConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPHeader(on: connection, accumulated: Data())
    }

    private func receiveHTTPHeader(on connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] content, _, isComplete, error in
            guard let self else { return }
            guard let data = content, !data.isEmpty else {
                if isComplete || error != nil { connection.cancel() }
                return
            }
            var buffer = accumulated
            buffer.append(data)

            let delimiter = Data("\r\n\r\n".utf8)
            if let range = buffer.range(of: delimiter) {
                let headerData = buffer[..<range.lowerBound]
                let leftover = Data(buffer[range.upperBound...])
                self.handleHTTPRequest(headerData: Data(headerData), leftover: leftover, connection: connection)
            } else if buffer.count > 32_768 || isComplete || error != nil {
                connection.cancel()
            } else {
                self.receiveHTTPHeader(on: connection, accumulated: buffer)
            }
        }
    }

    private func handleHTTPRequest(headerData: Data, leftover: Data, connection: NWConnection) {
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            sendHTTPResponse(connection: connection, status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
            return
        }
        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            connection.cancel()
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            connection.cancel()
            return
        }
        let rawPath = String(parts[1])
        let path = rawPath.split(separator: "?").first.map(String.init) ?? "/"

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }

        // Check WebSocket upgrade on /ws
        if path == "/ws",
           headers["upgrade"]?.lowercased() == "websocket",
           let wsKey = headers["sec-websocket-key"] {
            upgradeToWebSocket(connection: connection, clientKey: wsKey, leftover: leftover)
            return
        }

        // Serve static PWA file
        serveStaticFile(path: path, connection: connection)
    }

    private func upgradeToWebSocket(connection: NWConnection, clientKey: String, leftover: Data) {
        let accept = WebSocketCodec.acceptKey(for: clientKey)
        let response = """
        HTTP/1.1 101 Switching Protocols\r
        Upgrade: websocket\r
        Connection: Upgrade\r
        Sec-WebSocket-Accept: \(accept)\r
        \r

        """
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil {
                connection.cancel()
                return
            }
            let remoteIP = Self.extractIPAddress(from: connection.endpoint)
            let client = WebSocketClient(connection: connection, remoteAddress: remoteIP, queue: self.queue, initialLeftover: leftover)
            client.onTextMessage = { [weak self] c, text in
                self?.onClientTextMessage?(c, text)
            }
            client.onDisconnect = { [weak self] c in
                guard let self else { return }
                self.clientsLock.lock()
                self.clients.removeValue(forKey: c.id)
                self.clientsLock.unlock()
                self.onClientDisconnected?(c)
            }

            self.clientsLock.lock()
            self.clients[client.id] = client
            self.clientsLock.unlock()

            self.onClientConnected?(client)
            client.startReading()
        })
    }

    private func serveStaticFile(path: String, connection: NWConnection) {
        let relative = (path == "/" || path.isEmpty) ? "index.html" : String(path.dropFirst())
        // Prevent path traversal
        if relative.contains("..") {
            sendHTTPResponse(connection: connection, status: "403 Forbidden", contentType: "text/plain", body: Data("Forbidden".utf8))
            return
        }

        let fileURL = pwaDirectory.appendingPathComponent(relative).standardizedFileURL
        let basePath = pwaDirectory.standardizedFileURL.path
        guard fileURL.path.hasPrefix(basePath),
              let data = try? Data(contentsOf: fileURL) else {
            let msg = "404 Not Found: \(relative)\n(PWA root: \(basePath))"
            sendHTTPResponse(connection: connection, status: "404 Not Found", contentType: "text/plain; charset=utf-8", body: Data(msg.utf8))
            return
        }

        let mime = mimeType(for: fileURL.pathExtension.lowercased())
        sendHTTPResponse(connection: connection, status: "200 OK", contentType: mime, body: data)
    }

    private func sendHTTPResponse(connection: NWConnection, status: String, contentType: String, body: Data) {
        let header = """
        HTTP/1.1 \(status)\r
        Content-Type: \(contentType)\r
        Content-Length: \(body.count)\r
        Cache-Control: no-cache\r
        Connection: close\r
        \r

        """
        var full = Data(header.utf8)
        full.append(body)
        connection.send(content: full, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func extractIPAddress(from endpoint: NWEndpoint) -> String {
        switch endpoint {
        case .hostPort(let host, _):
            let raw = "\(host)"
            // Strip interface scope suffix like "%en0" from IPv6 addresses
            return raw.split(separator: "%").first.map(String.init) ?? raw
        default:
            return "局域网设备"
        }
    }

    private func mimeType(for ext: String) -> String {
        switch ext {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json", "webmanifest": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "ico": return "image/x-icon"
        default: return "application/octet-stream"
        }
    }
}
