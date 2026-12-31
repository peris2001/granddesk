// mac/Config.swift
// Ρυθμίσεις και φάκελοι.
import AppKit
import CryptoKit

struct SeatConfig: Codable, Identifiable {
    var id: Int                     // 2 ή 3
    var name: String                // π.χ. «Θέση 2» ή το όνομα του χρήστη
    var username: String
    var display: String?            // UUID οθόνης
    var devices: [String] = []      // πληκτρολόγιο και ποντίκι
    var sound = false
    var ready = false               // έχει δημιουργηθεί ο χρήστης μέσα στο Linux
}

struct Config: Codable {
    var seats: [SeatConfig] = [SeatConfig(id: 2, name: "Θέση 2", username: "thesi2"), SeatConfig(id: 3, name: "Θέση 3", username: "thesi3")]
    var homeURL = "https://www.google.gr"
    var homeTitle = "Αρχική σελίδα"
    var lockMinutes = 10            // αυτόματο κλείδωμα θέσης 1, 0 = ποτέ
    var autostart = true
    var configured = false

    static var file: URL { Paths.support.appendingPathComponent("config.json") }
    static func load() -> Config {
        guard let d = try? Data(contentsOf: file), let c = try? JSONDecoder().decode(Config.self, from: d) else { return Config() }
        return c
    }
    func save() {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try e.encode(self).write(to: Config.file, options: .atomic)
        } catch { log("αποθήκευση ρυθμίσεων: \(error)") }
    }
}

enum Paths {
    static let env = ProcessInfo.processInfo.environment
    static let home = URL(fileURLWithPath: env["GRANDDESK_HOME"] ?? NSHomeDirectory())
    static let support = home.appendingPathComponent("Library/Application Support/GrandDesk")
    static let shared = home.appendingPathComponent("GrandDesk/Κοινός φάκελος")
    static func personal(_ id: Int) -> URL { home.appendingPathComponent("GrandDesk/Θέση \(id)") }
    static func vm(_ id: Int) -> URL { support.appendingPathComponent("seat\(id)") }
    static let base = URL(fileURLWithPath: env["GRANDDESK_BASE"] ?? "/Library/Application Support/GrandDesk/linux.img")
    static let control = support.appendingPathComponent("control.sock").path
    static let inputSocket = env["GRANDDESK_INPUT"] ?? Wire.socketPath
}

extension NSScreen {
    var displayID: CGDirectDisplayID { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }
    var uuid: String {
        guard let u = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return "display-\(displayID)" }
        return CFUUIDCreateString(nil, u) as String
    }
    var isMain: Bool { displayID == CGMainDisplayID() }
    /// Ανάλυση που δίνεται στο Linux: οι πραγματικές κουκκίδες, εκτός αν είναι πολλές για σχεδίαση χωρίς κάρτα γραφικών.
    var guestSize: (Int, Int) {
        let w = Int(frame.width * backingScaleFactor), h = Int(frame.height * backingScaleFactor)
        return w * h > 2560 * 1600 ? (Int(frame.width), Int(frame.height)) : (w, h)
    }
}
