// Home Assistant support: publishes the monitor lighting to an MQTT broker using
// Home Assistant's MQTT discovery, so it appears in Home Assistant as a colour light
// with brightness and effects, and follows commands sent from there.

import AppKit
import Foundation

let haEffectRainbow = "Rainbow"
let haEffectBreathe = "Breathe"
let haEffectMonitor = "Monitor settings"

extension Lights {
    private var haBase: String { "evnia_lights/\(deviceID)" }
    private var haUniqueID: String { "evnia_lights_\(deviceID)" }
    private var haConfigTopic: String { "homeassistant/light/\(haUniqueID)/config" }
    private var haStateTopic: String { "\(haBase)/state" }
    private var haCommandTopic: String { "\(haBase)/set" }
    private var haAvailabilityTopic: String { "\(haBase)/availability" }

    var haStatusText: String {
        switch haStatus {
        case .disconnected: return haEnabled ? "Not connected" : "Off"
        case .connecting: return "Connecting to \(haHost)..."
        case .connected: return "Connected to Home Assistant"
        case .failed(let why): return why
        }
    }

    func haSetUp() {
        mqtt.onStatus = { [weak self] status in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.haStatus = status
                if status == .connected { self.haDidConnect() }
            }
        }
        mqtt.onMessage = { [weak self] topic, payload in
            MainActor.assumeIsolated { self?.haHandle(topic: topic, payload: payload) }
        }
        if haEnabled { haConnect() }
    }

    /// Saves the settings and connects, or disconnects and removes the light from Home Assistant.
    func haApplySettings() {
        let d = UserDefaults.standard
        d.set(haEnabled, forKey: "haEnabled")
        d.set(haHost.trimmingCharacters(in: .whitespaces), forKey: "haHost")
        d.set(haPort, forKey: "haPort")
        d.set(haUser, forKey: "haUser")
        d.set(haTLS, forKey: "haTLS")
        Keychain.setPassword(haPassword)
        if haEnabled {
            haConnect()
        } else if haStatus == .connected {
            // Sharing turned off: remove the light from Home Assistant, then disconnect.
            mqtt.publish(haConfigTopic, "")
            mqtt.publish(haAvailabilityTopic, "offline")
            mqtt.stop()
        } else {
            mqtt.stop()
        }
    }

    func haConnect() {
        guard haEnabled else { return }
        let host = haHost.trimmingCharacters(in: .whitespaces)
        mqtt.start(MQTTSettings(
            host: host,
            port: UInt16(haPort) ?? (haTLS ? 8883 : 1883),
            useTLS: haTLS,
            username: haUser,
            password: haPassword,
            clientID: "evnia-lights-\(deviceID)",
            willTopic: haAvailabilityTopic,
            willPayload: "offline"))
    }

    /// Reconnect after the Mac wakes, if the connection dropped while it slept.
    func haReconnectIfNeeded() {
        if haEnabled, haStatus != .connected { haConnect() }
    }

    /// Mark the light unavailable before the app quits. The broker's last will covers crashes.
    func haGoOffline() {
        guard haStatus == .connected else { return }
        mqtt.publish(haAvailabilityTopic, "offline")
        mqtt.stop()
    }

    private func haDidConnect() {
        let config: [String: Any] = [
            "platform": "light",
            "schema": "json",
            "name": NSNull(),
            "unique_id": haUniqueID,
            "command_topic": haCommandTopic,
            "state_topic": haStateTopic,
            "availability_topic": haAvailabilityTopic,
            "brightness": true,
            "supported_color_modes": ["rgb"],
            "effect": true,
            "effect_list": [haEffectRainbow, haEffectBreathe, haEffectMonitor],
            "icon": "mdi:monitor-shimmer",
            "device": [
                "identifiers": [haUniqueID],
                "name": "Evnia Ambiglow",
                "manufacturer": "Evnia Lights (unofficial)",
                "model": "Philips Evnia 49M2C8900 Ambiglow",
                "sw_version": appVersion,
            ] as [String: Any],
            "origin": ["name": "Evnia Lights", "sw_version": appVersion, "support_url": projectURL.absoluteString],
        ]
        mqtt.publish(haConfigTopic, json(config))
        mqtt.subscribe(haCommandTopic)
        haPublishAvailability()
        haPublishState()
    }

    func haPublishAvailability() {
        guard haStatus == .connected else { return }
        mqtt.publish(haAvailabilityTopic, connected ? "online" : "offline")
    }

    func haPublishState() {
        guard haStatus == .connected else { return }
        func rgb(_ hex: String) -> [String: Int] {
            let v = Int(hex, radix: 16) ?? 0xFFFFFF
            return ["r": (v >> 16) & 0xFF, "g": (v >> 8) & 0xFF, "b": v & 0xFF]
        }
        var state: [String: Any] = [
            "state": "ON",
            "brightness": Int((brightness * 255 / 100).rounded()),
            "color_mode": "rgb",
            "color": rgb(lastColour),
            "effect": NSNull(),
        ]
        switch mode {
        case .off: state = ["state": "OFF"]
        case .solid(let h): state["color"] = rgb(h)
        case .breathe(let h): state["color"] = rgb(h); state["effect"] = haEffectBreathe
        case .rainbow: state["effect"] = haEffectRainbow
        case .monitor: state["effect"] = haEffectMonitor
        }
        mqtt.publish(haStateTopic, json(state))
    }

    private func haHandle(topic: String, payload: Data) {
        guard topic == haCommandTopic,
              let cmd = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else { return }

        if (cmd["state"] as? String)?.uppercased() == "OFF" {
            apply(.off)
            return
        }

        var brightnessChanged = false
        if let b = cmd["brightness"] as? Double {
            brightness = max(5, min(100, (b * 100 / 255).rounded()))
            UserDefaults.standard.set(brightness, forKey: "brightness")
            brightnessChanged = true
        }

        var newColour: String?
        if let c = cmd["color"] as? [String: Any],
           let r = c["r"] as? Int, let g = c["g"] as? Int, let b = c["b"] as? Int {
            newColour = String(format: "%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
        }

        if let effect = cmd["effect"] as? String {
            switch effect {
            case haEffectRainbow: apply(.rainbow)
            case haEffectBreathe: apply(.breathe(newColour ?? lastColour))
            case haEffectMonitor: apply(.monitor)
            default: apply(.solid(newColour ?? lastColour))
            }
        } else if let c = newColour {
            // A new colour while breathing keeps the pulse; otherwise it's a solid colour.
            if case .breathe = mode { apply(.breathe(c)) } else { apply(.solid(c)) }
        } else {
            switch mode {
            case .off: apply(.solid(lastColour))
            case .monitor: if brightnessChanged { apply(.solid(lastColour)) }
            default: if brightnessChanged { apply(mode) }
            }
        }
        // Each successful change publishes the new state; a failed one leaves Home Assistant showing the truth.
    }

    private func json(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
