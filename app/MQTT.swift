// A minimal MQTT 3.1.1 client (QoS 0) built on Network.framework, enough to talk to
// Home Assistant's MQTT broker: connect with a username, password and last will,
// publish retained messages, subscribe to one topic, keep the connection alive and
// reconnect after a drop.

import Foundation
import Network

struct MQTTSettings: Equatable {
    var host: String
    var port: UInt16
    var useTLS: Bool
    var username: String
    var password: String
    var clientID: String
    var willTopic: String
    var willPayload: String
}

final class MQTTClient {
    enum Status: Equatable {
        case disconnected
        case connecting
        case connected
        case failed(String)
    }

    /// Called on the main queue.
    var onStatus: ((Status) -> Void)?
    /// Called on the main queue with the topic and payload of each incoming message.
    var onMessage: ((String, Data) -> Void)?

    private let queue = DispatchQueue(label: "uk.demora.evnia-lights.mqtt")
    private var settings: MQTTSettings?
    private var connection: NWConnection?
    private var buffer: [UInt8] = []
    private var pingTimer: DispatchSourceTimer?
    private var reconnectWork: DispatchWorkItem?
    private var retryDelay: TimeInterval = 2
    private var packetID: UInt16 = 1
    private var wantsConnection = false
    private var isConnected = false
    private let keepAlive: UInt16 = 60

    // MARK: Public API (safe to call from any thread)

    func start(_ settings: MQTTSettings) {
        queue.async {
            self.settings = settings
            self.wantsConnection = true
            self.retryDelay = 2
            self.teardown()
            self.connect()
        }
    }

    func stop() {
        queue.async {
            self.wantsConnection = false
            self.reconnectWork?.cancel()
            if self.isConnected { self.send([0xE0, 0x00]) }  // DISCONNECT
            self.teardown()
            self.report(.disconnected)
        }
    }

    func publish(_ topic: String, _ payload: String, retain: Bool = true) {
        queue.async {
            guard self.isConnected else { return }
            var body = Self.string(topic)
            body += Array(payload.utf8)
            self.send(Self.packet(0x30 | (retain ? 0x01 : 0x00), body))
        }
    }

    func subscribe(_ topic: String) {
        queue.async {
            guard self.isConnected else { return }
            let id = self.nextPacketID()
            var body: [UInt8] = [UInt8(id >> 8), UInt8(id & 0xFF)]
            body += Self.string(topic)
            body.append(0)  // QoS 0
            self.send(Self.packet(0x82, body))
        }
    }

    // MARK: Connection

    private func connect() {
        guard let s = settings, wantsConnection else { return }
        guard let port = NWEndpoint.Port(rawValue: s.port), !s.host.isEmpty else {
            report(.failed("Enter the broker address and port."))
            return
        }
        report(.connecting)
        let params: NWParameters = s.useTLS ? NWParameters(tls: NWProtocolTLS.Options(), tcp: NWProtocolTCP.Options())
                                            : .tcp
        let conn = NWConnection(host: NWEndpoint.Host(s.host), port: port, using: params)
        connection = conn
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self, let conn, conn === self.connection else { return }
            switch state {
            case .ready:
                self.sendConnect(s)
                self.receive(on: conn)
            case .waiting(let error):
                self.fail("Can't reach the broker: \(error.localizedDescription)")
            case .failed(let error):
                self.fail("Connection failed: \(error.localizedDescription)")
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func teardown() {
        pingTimer?.cancel()
        pingTimer = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        buffer.removeAll()
        isConnected = false
    }

    private func fail(_ message: String) {
        teardown()
        report(.failed(message))
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard wantsConnection else { return }
        reconnectWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.connect() }
        reconnectWork = work
        queue.asyncAfter(deadline: .now() + retryDelay, execute: work)
        retryDelay = min(retryDelay * 2, 60)
    }

    private func sendConnect(_ s: MQTTSettings) {
        var flags: UInt8 = 0x02  // clean session
        flags |= 0x04 | 0x20     // last will, retained
        if !s.username.isEmpty { flags |= 0x80 }
        if !s.password.isEmpty { flags |= 0x40 }
        var body = Self.string("MQTT")
        body += [0x04, flags, UInt8(keepAlive >> 8), UInt8(keepAlive & 0xFF)]
        body += Self.string(s.clientID)
        body += Self.string(s.willTopic)
        body += Self.string(s.willPayload)
        if !s.username.isEmpty { body += Self.string(s.username) }
        if !s.password.isEmpty { body += Self.string(s.password) }
        send(Self.packet(0x10, body))
    }

    private func startPing() {
        pingTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + .seconds(Int(keepAlive / 2)), repeating: .seconds(Int(keepAlive / 2)))
        t.setEventHandler { [weak self] in self?.send([0xC0, 0x00]) }  // PINGREQ
        t.resume()
        pingTimer = t
    }

    private func send(_ bytes: [UInt8]) {
        connection?.send(content: Data(bytes), completion: .contentProcessed { [weak self] error in
            if let error { self?.fail("Send failed: \(error.localizedDescription)") }
        })
    }

    private func receive(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak conn] data, _, done, error in
            guard let self, let conn, conn === self.connection else { return }
            if let data, !data.isEmpty {
                self.buffer += Array(data)
                self.parse()
            }
            if let error {
                self.fail("Connection lost: \(error.localizedDescription)")
            } else if done {
                self.fail("The broker closed the connection.")
            } else {
                self.receive(on: conn)
            }
        }
    }

    // MARK: Packets

    private func parse() {
        while buffer.count >= 2 {
            var length = 0, multiplier = 1, index = 1
            while true {
                guard index < buffer.count else { return }  // need more bytes
                let b = buffer[index]
                length += Int(b & 0x7F) * multiplier
                multiplier *= 128
                index += 1
                if b & 0x80 == 0 { break }
                if index > 4 { fail("The broker sent a malformed message."); return }
            }
            guard buffer.count >= index + length else { return }
            let header = buffer[0]
            let body = Array(buffer[index ..< index + length])
            buffer.removeFirst(index + length)
            handle(header, body)
        }
    }

    private func handle(_ header: UInt8, _ body: [UInt8]) {
        switch header >> 4 {
        case 2:  // CONNACK
            let code = body.count >= 2 ? body[1] : 255
            if code == 0 {
                isConnected = true
                retryDelay = 2
                startPing()
                report(.connected)
            } else {
                let reasons: [UInt8: String] = [
                    1: "The broker doesn't support this MQTT version.",
                    2: "The broker rejected the client ID.",
                    3: "The broker is unavailable.",
                    4: "Wrong username or password.",
                    5: "Not authorised. Check the username and password.",
                ]
                fail(reasons[code] ?? "The broker refused the connection.")
            }
        case 3:  // PUBLISH
            guard body.count >= 2 else { return }
            let topicLength = Int(body[0]) << 8 | Int(body[1])
            guard body.count >= 2 + topicLength else { return }
            let topic = String(decoding: body[2 ..< 2 + topicLength], as: UTF8.self)
            var start = 2 + topicLength
            if (header >> 1) & 0x03 > 0 { start += 2 }  // skip packet ID for QoS 1 and 2
            guard start <= body.count else { return }
            let payload = Data(body[start...])
            DispatchQueue.main.async { self.onMessage?(topic, payload) }
        default:
            break  // SUBACK, PINGRESP and others need no action
        }
    }

    private func nextPacketID() -> UInt16 {
        packetID = packetID == UInt16.max ? 1 : packetID + 1
        return packetID
    }

    private func report(_ status: Status) {
        DispatchQueue.main.async { self.onStatus?(status) }
    }

    private static func string(_ s: String) -> [UInt8] {
        let bytes = Array(s.utf8)
        return [UInt8(bytes.count >> 8), UInt8(bytes.count & 0xFF)] + bytes
    }

    private static func packet(_ type: UInt8, _ body: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [type]
        var n = body.count
        repeat {
            var b = UInt8(n % 128)
            n /= 128
            if n > 0 { b |= 0x80 }
            out.append(b)
        } while n > 0
        return out + body
    }
}

// MARK: - Keychain storage for the broker password

enum Keychain {
    private static let service = "uk.demora.evnia-lights.mqtt"

    static func password() -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func setPassword(_ value: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}
