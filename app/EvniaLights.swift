// Evnia Lights: a menu bar app for the Ambiglow lighting on a Philips Evnia 49M2C8900.
// It drives the bundled `evnia` command-line tool, which talks to the monitor over USB.

import AppKit
import ServiceManagement
import SwiftUI

let projectURL = URL(string: "https://github.com/bendemora/evnia-lights")!
let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

// MARK: - Colours

let presets: [(name: String, hex: String)] = [
    ("White", "FFFFFF"), ("Warm", "FF9A3C"), ("Red", "FF0000"), ("Orange", "FF5A00"),
    ("Yellow", "FFC800"), ("Green", "00FF00"), ("Cyan", "00FFFF"), ("Blue", "0000FF"),
    ("Purple", "8000FF"), ("Pink", "FF2080"), ("Magenta", "FF00FF"),
]

func color(fromHex hex: String) -> Color {
    let v = Int(hex, radix: 16) ?? 0
    return Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
                 blue: Double(v & 0xFF) / 255)
}

func hex(from color: Color) -> String {
    let c = NSColor(color).usingColorSpace(.sRGB) ?? .white
    func byte(_ x: CGFloat) -> Int { max(0, min(255, Int((x * 255).rounded()))) }
    return String(format: "%02X%02X%02X", byte(c.redComponent), byte(c.greenComponent), byte(c.blueComponent))
}

// MARK: - Menu bar icon

/// A small full-colour rainbow drawn in code, so it looks the same on every Mac.
func rainbowMenuBarImage() -> NSImage {
    let size = NSSize(width: 22, height: 16)
    let image = NSImage(size: size, flipped: false) { _ in
        let bands: [NSColor] = [
            NSColor(srgbRed: 0.93, green: 0.20, blue: 0.24, alpha: 1),
            NSColor(srgbRed: 1.00, green: 0.55, blue: 0.10, alpha: 1),
            NSColor(srgbRed: 1.00, green: 0.82, blue: 0.10, alpha: 1),
            NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1),
            NSColor(srgbRed: 0.15, green: 0.55, blue: 1.00, alpha: 1),
            NSColor(srgbRed: 0.55, green: 0.30, blue: 0.95, alpha: 1),
        ]
        let centre = NSPoint(x: 11, y: 2)
        let outer: CGFloat = 10, width: CGFloat = 1.5
        for (i, c) in bands.enumerated() {
            let path = NSBezierPath()
            path.appendArc(withCenter: centre, radius: outer - CGFloat(i) * width - width / 2,
                           startAngle: 0, endAngle: 180)
            path.lineWidth = width
            c.setStroke()
            path.stroke()
        }
        return true
    }
    image.isTemplate = false
    return image
}

// MARK: - Lighting modes

enum Mode: Equatable {
    case monitor, off, rainbow
    case solid(String)
    case breathe(String)

    var label: String {
        func name(_ h: String) -> String { presets.first { $0.hex == h }?.name ?? "#\(h)" }
        switch self {
        case .monitor: return "Monitor's own settings"
        case .off: return "Off"
        case .rainbow: return "Rainbow"
        case .solid(let h): return name(h)
        case .breathe(let h): return "Breathe, " + name(h)
        }
    }

    var stored: String {
        switch self {
        case .monitor: return "monitor"
        case .off: return "off"
        case .rainbow: return "rainbow"
        case .solid(let h): return "solid:" + h
        case .breathe(let h): return "breathe:" + h
        }
    }

    init(stored: String) {
        let parts = stored.split(separator: ":", maxSplits: 1).map(String.init)
        switch (parts.first ?? "", parts.count > 1 ? parts[1] : "") {
        case ("off", _): self = .off
        case ("rainbow", _): self = .rainbow
        case ("solid", let h) where h.count == 6: self = .solid(h)
        case ("breathe", let h) where h.count == 6: self = .breathe(h)
        default: self = .monitor
        }
    }
}

// MARK: - Controller

@MainActor
final class Lights: ObservableObject {
    @Published var connected = false
    @Published var mode: Mode
    @Published var custom: Color
    @Published var brightness: Double
    @Published var message: String?
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled

    // Home Assistant (MQTT) settings and status.
    @Published var haEnabled: Bool
    @Published var haHost: String
    @Published var haPort: String
    @Published var haUser: String
    @Published var haPassword: String
    @Published var haTLS: Bool
    @Published var haStatus: MQTTClient.Status = .disconnected
    @Published var haShowSettings = false
    let mqtt = MQTTClient()
    let deviceID: String
    private(set) var lastColour: String

    private var effect: Process?
    private let defaults = UserDefaults.standard
    private let tool: URL?

    init() {
        tool = Lights.findTool()
        mode = Mode(stored: defaults.string(forKey: "mode") ?? "monitor")
        custom = color(fromHex: defaults.string(forKey: "custom") ?? "FFFFFF")
        let b = defaults.double(forKey: "brightness")
        brightness = b == 0 ? 100 : b
        lastColour = defaults.string(forKey: "lastColour") ?? "FFFFFF"

        if let id = defaults.string(forKey: "deviceID") {
            deviceID = id
        } else {
            deviceID = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
            defaults.set(deviceID, forKey: "deviceID")
        }
        haEnabled = defaults.bool(forKey: "haEnabled")
        haHost = defaults.string(forKey: "haHost") ?? ""
        haPort = defaults.string(forKey: "haPort") ?? "1883"
        haUser = defaults.string(forKey: "haUser") ?? ""
        haTLS = defaults.bool(forKey: "haTLS")
        haPassword = Keychain.password()

        refresh()
        // Bring back whatever the user last chose, for example after a restart.
        if connected, mode != .monitor { apply(mode) }
        haSetUp()

        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // The monitor can reset its lighting when it wakes, so put ours back.
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    MainActor.assumeIsolated { self?.wake() }
                }
            }
        }
    }

    private static func findTool() -> URL? {
        let candidates = [
            Bundle.main.url(forAuxiliaryExecutable: "evnia"),
            URL(fileURLWithPath: "/opt/homebrew/bin/evnia"),
            URL(fileURLWithPath: "/usr/local/bin/evnia"),
        ]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    @discardableResult
    private func run(_ args: [String]) -> (code: Int32, output: String) {
        guard let tool else { return (-1, "The evnia tool is missing from the app. Please reinstall Evnia Lights.") }
        let p = Process()
        p.executableURL = tool
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, "Could not run the evnia tool: \(error.localizedDescription)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let out = (String(data: data, encoding: .utf8) ?? "")
            .replacingOccurrences(of: "evnia: ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (p.terminationStatus, out)
    }

    func refresh() {
        let wasConnected = connected
        let r = run(["probe"])
        connected = r.code == 0
        if connected != wasConnected { haPublishAvailability() }
        if connected {
            if message?.contains("not found") == true || message?.contains("not connected") == true { message = nil }
            if !wasConnected, effect == nil, mode != .monitor, mode != .off { apply(mode) }
        } else if r.code == 1 {
            message = "Monitor lighting not connected. Connect the monitor's USB upstream port to this Mac, then press the refresh arrow."
        } else {
            message = r.output
        }
    }

    private func wake() {
        haReconnectIfNeeded()
        refresh()
        if connected, mode != .monitor { apply(mode) }
    }

    func stopEffect() {
        guard let p = effect else { return }
        if p.isRunning {
            p.terminate()
            p.waitUntilExit()
        }
        effect = nil
    }

    private var pct: String { String(Int(brightness)) }

    func apply(_ newMode: Mode) {
        stopEffect()
        switch newMode {
        case .solid(let h): oneShot(["color", h, "-b", pct], newMode)
        case .off: oneShot(["off"], newMode)
        case .monitor: oneShot(["release"], newMode)
        case .rainbow: startEffect(["rainbow", "-b", pct], newMode)
        case .breathe(let h): startEffect(["breathe", h, "-b", pct], newMode)
        }
    }

    func applyCustom() {
        let h = hex(from: custom)
        defaults.set(h, forKey: "custom")
        apply(.solid(h))
    }

    func brightnessChanged() {
        defaults.set(brightness, forKey: "brightness")
        switch mode {
        case .solid, .rainbow, .breathe: apply(mode)
        default: break
        }
    }

    private func remember(_ m: Mode) {
        mode = m
        defaults.set(m.stored, forKey: "mode")
        switch m {
        case .solid(let h), .breathe(let h):
            lastColour = h
            defaults.set(h, forKey: "lastColour")
        default: break
        }
        haPublishState()
    }

    private func oneShot(_ args: [String], _ newMode: Mode) {
        let r = run(args)
        if r.code == 0 {
            remember(newMode)
            connected = true
            message = nil
        } else {
            message = r.output.isEmpty ? "The monitor didn't accept that change." : r.output
            if r.output.contains("not found") { connected = false }
        }
    }

    private func startEffect(_ args: [String], _ newMode: Mode) {
        refresh()
        guard connected, let tool else { return }
        let p = Process()
        p.executableURL = tool
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] proc in
            // A clean stop (we asked it to) exits 0; anything else means the monitor dropped off.
            guard proc.terminationStatus != 0 else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.effect === proc else { return }
                    self.effect = nil
                    self.connected = false
                    self.haPublishAvailability()
                    self.message = "Lost contact with the monitor lighting. Press the refresh arrow to reconnect."
                }
            }
        }
        do {
            try p.run()
            effect = p
            remember(newMode)
            message = nil
        } catch {
            message = "Could not start the effect: \(error.localizedDescription)"
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            message = "Could not change the login setting. Move Evnia Lights to your Applications folder and try again."
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func quit() {
        stopEffect()
        haGoOffline()
        // Give the "offline" message a moment to reach Home Assistant.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { NSApp.terminate(nil) }
    }
}

// MARK: - Panel

struct Panel: View {
    @EnvironmentObject var lights: Lights
    private let columns = Array(repeating: GridItem(.fixed(30), spacing: 8), count: 6)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Circle().fill(lights.connected ? Color.green : Color.red).frame(width: 8, height: 8)
                Text(lights.connected ? "Monitor lighting connected" : "Monitor lighting not connected")
                    .font(.headline)
                Spacer()
                Button { lights.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("Check the connection again")
            }
            Text("Now: \(lights.mode.label)").font(.subheadline).foregroundStyle(.secondary)

            Divider()

            Text("Colour").font(.subheadline.bold())
            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                ForEach(presets, id: \.hex) { p in
                    let selected = lights.mode == .solid(p.hex)
                    Button { lights.apply(.solid(p.hex)) } label: {
                        RoundedRectangle(cornerRadius: 6).fill(color(fromHex: p.hex))
                            .frame(width: 30, height: 30)
                            .overlay(RoundedRectangle(cornerRadius: 6)
                                .stroke(selected ? Color.primary : Color.secondary.opacity(0.4),
                                        lineWidth: selected ? 2 : 1))
                    }
                    .buttonStyle(.plain).help(p.name)
                }
            }
            HStack {
                ColorPicker("Custom colour", selection: $lights.custom, supportsOpacity: false)
                Spacer()
                Button("Apply") { lights.applyCustom() }
            }

            Text("Brightness \(Int(lights.brightness))%").font(.subheadline.bold())
            Slider(value: $lights.brightness, in: 5...100, step: 5) { editing in
                if !editing { lights.brightnessChanged() }
            }

            Text("Effects").font(.subheadline.bold())
            HStack {
                Button("Rainbow") { lights.apply(.rainbow) }
                Button("Breathe") { lights.apply(.breathe(currentHex())) }
                    .help("A slow pulse in the current colour")
            }

            HStack {
                Button("Lights off") { lights.apply(.off) }
                Button("Monitor's own settings") { lights.apply(.monitor) }
                    .help("Give the lighting back to the monitor's on-screen menu")
            }

            if let m = lights.message {
                Text(m).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HomeAssistantSection()

            Divider()

            Toggle("Open at login", isOn: Binding(
                get: { lights.launchAtLogin },
                set: { lights.setLaunchAtLogin($0) }))
            HStack {
                Button("Help") { NSWorkspace.shared.open(projectURL) }
                Spacer()
                Button("Quit") { lights.quit() }
            }
        }
        .padding(14)
        .frame(width: 280)
        .onAppear { lights.refresh() }
    }

    private func currentHex() -> String {
        switch lights.mode {
        case .solid(let h), .breathe(let h): return h
        default: return hex(from: lights.custom)
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var lights: Lights?
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { lights?.stopEffect() }
    }
}

@main
struct EvniaLightsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var lights = Lights()

    var body: some Scene {
        MenuBarExtra {
            Panel()
                .environmentObject(lights)
                .onAppear { delegate.lights = lights }
        } label: {
            Image(nsImage: rainbowMenuBarImage())
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: - Home Assistant section

struct HomeAssistantSection: View {
    @EnvironmentObject var lights: Lights
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Share with Home Assistant", isOn: Binding(
                get: { lights.haEnabled },
                set: { on in
                    lights.haEnabled = on
                    if on && lights.haHost.isEmpty { lights.haShowSettings = true }
                    lights.haApplySettings()
                }))
            if lights.haEnabled {
                HStack(spacing: 6) {
                    Circle().fill(statusColour).frame(width: 7, height: 7)
                    Text(lights.haStatusText).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                DisclosureGroup("MQTT broker settings", isExpanded: $lights.haShowSettings) {
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("Broker address, e.g. homeassistant.local", text: $lights.haHost)
                        HStack {
                            TextField("Port", text: $lights.haPort).frame(width: 60)
                            Toggle("Use TLS", isOn: $lights.haTLS)
                        }
                        TextField("Username", text: $lights.haUser)
                        SecureField("Password", text: $lights.haPassword)
                        Button("Save and connect") { lights.haApplySettings() }
                    }
                    .textFieldStyle(.roundedBorder)
                    .padding(.top, 4)
                }
                .font(.caption)
            }
        }
    }

    private var statusColour: Color {
        switch lights.haStatus {
        case .connected: return .green
        case .connecting: return .yellow
        default: return .red
        }
    }
}
