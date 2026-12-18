// Evnia Lights: a menu bar front end for the `evnia` command-line tool.

import AppKit
import ServiceManagement
import SwiftUI

private let evniaPath = "/opt/homebrew/bin/evnia"

private let presets: [(name: String, hex: String)] = [
    ("White", "FFFFFF"), ("Warm", "FF9A3C"), ("Red", "FF0000"), ("Orange", "FF5A00"),
    ("Yellow", "FFC800"), ("Green", "00FF00"), ("Cyan", "00FFFF"), ("Blue", "0000FF"),
    ("Purple", "8000FF"), ("Pink", "FF2080"), ("Magenta", "FF00FF"),
]

private func color(fromHex hex: String) -> Color {
    let v = Int(hex, radix: 16) ?? 0
    return Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
                 blue: Double(v & 0xFF) / 255)
}

private func hex(from color: Color) -> String {
    let c = NSColor(color).usingColorSpace(.sRGB) ?? .white
    let r = Int((c.redComponent * 255).rounded()), g = Int((c.greenComponent * 255).rounded())
    let b = Int((c.blueComponent * 255).rounded())
    return String(format: "%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
}

enum Mode: Equatable {
    case monitor, off, rainbow
    case solid(String)
    case breathe(String)

    var label: String {
        switch self {
        case .monitor: return "Monitor menu"
        case .off: return "Off"
        case .rainbow: return "Rainbow"
        case .solid(let h): return presets.first { $0.hex == h }?.name ?? "#\(h)"
        case .breathe(let h): return "Breathe " + (presets.first { $0.hex == h }?.name ?? "#\(h)")
        }
    }
}

@MainActor
final class Lights: ObservableObject {
    @Published var connected = false
    @Published var mode: Mode = .monitor
    @Published var custom: Color = .white
    @Published var brightness: Double = 100
    @Published var message: String?
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled

    private var effect: Process?

    init() { refresh() }

    @discardableResult
    private func run(_ args: [String]) -> (code: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: evniaPath)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch {
            return (-1, "Could not run \(evniaPath). Run 'make install' in ~/Developer/evnia-lights.")
        }
        p.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let out = (String(data: data, encoding: .utf8) ?? "")
            .replacingOccurrences(of: "evnia: ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (p.terminationStatus, out)
    }

    func refresh() {
        let r = run(["probe"])
        connected = r.code == 0
        if r.code == 0 {
            if message?.contains("not found") == true { message = nil }
        } else {
            message = "Lighting controller not found. Connect the monitor's USB upstream port to this Mac."
        }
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

    func reapply() {
        switch mode {
        case .solid, .rainbow, .breathe: apply(mode)
        default: break
        }
    }

    private func oneShot(_ args: [String], _ newMode: Mode) {
        let r = run(args)
        if r.code == 0 {
            mode = newMode
            connected = true
            message = nil
        } else {
            message = r.output
            if r.output.contains("not found") { connected = false }
        }
    }

    private func startEffect(_ args: [String], _ newMode: Mode) {
        refresh()
        guard connected else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: evniaPath)
        p.arguments = args
        do {
            try p.run()
            effect = p
            mode = newMode
            message = nil
        } catch {
            message = "Could not start the effect."
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            message = "Could not change the login setting: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func quit() {
        stopEffect()
        NSApp.terminate(nil)
    }
}

struct Panel: View {
    @EnvironmentObject var lights: Lights
    private let columns = Array(repeating: GridItem(.fixed(30), spacing: 8), count: 6)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Circle().fill(lights.connected ? Color.green : Color.red).frame(width: 8, height: 8)
                Text(lights.connected ? "Evnia lighting connected" : "Evnia lighting not connected")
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
                    Button { lights.apply(.solid(p.hex)) } label: {
                        RoundedRectangle(cornerRadius: 6).fill(color(fromHex: p.hex))
                            .frame(width: 30, height: 30)
                            .overlay(RoundedRectangle(cornerRadius: 6)
                                .stroke(lights.mode == .solid(p.hex) ? Color.primary : Color.secondary.opacity(0.4),
                                        lineWidth: lights.mode == .solid(p.hex) ? 2 : 1))
                    }
                    .buttonStyle(.plain).help(p.name)
                }
            }
            HStack {
                ColorPicker("Custom", selection: $lights.custom, supportsOpacity: false)
                Button("Apply") { lights.apply(.solid(hex(from: lights.custom))) }
            }

            Text("Brightness \(Int(lights.brightness))%").font(.subheadline.bold())
            Slider(value: $lights.brightness, in: 5...100, step: 5) { editing in
                if !editing { lights.reapply() }
            }

            Text("Effects").font(.subheadline.bold())
            HStack {
                Button("Rainbow") { lights.apply(.rainbow) }
                Button("Breathe") { lights.apply(.breathe(currentHex())) }
                    .help("Slow pulse in the current colour")
            }

            HStack {
                Button("Lights off") { lights.apply(.off) }
                Button("Monitor menu") { lights.apply(.monitor) }
                    .help("Hand lighting back to the monitor's own settings")
            }

            if let m = lights.message {
                Text(m).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Toggle("Open at login", isOn: Binding(
                get: { lights.launchAtLogin },
                set: { lights.setLaunchAtLogin($0) }))
            Button("Quit Evnia Lights") { lights.quit() }
        }
        .padding(14)
        .frame(width: 270)
        .disabled(false)
    }

    private func currentHex() -> String {
        switch lights.mode {
        case .solid(let h), .breathe(let h): return h
        default: return hex(from: lights.custom)
        }
    }
}

@main
struct EvniaLightsApp: App {
    @StateObject private var lights = Lights()

    var body: some Scene {
        MenuBarExtra {
            Panel().environmentObject(lights)
        } label: {
            Image(systemName: "lightbulb.fill")
        }
        .menuBarExtraStyle(.window)
    }
}
