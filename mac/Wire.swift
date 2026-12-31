// mac/Wire.swift
// Επικοινωνία ανάμεσα στην εφαρμογή και στην υπηρεσία συσκευών (τοπικό unix socket).
// Μήνυμα: u32 μήκος, u8 είδος, δεδομένα.
import Foundation

enum Wire {
    static let socketPath = "/var/run/granddesk.sock"
    static let appPath = "/Applications/GrandDesk.app/Contents/MacOS/GrandDesk"

    enum Kind: UInt8 {
        case assign = 1       // εφαρμογή -> υπηρεσία: ποια συσκευή ανήκει σε ποια θέση (JSON)
        case learn = 2        // εφαρμογή -> υπηρεσία: 1 = πες μου ποια συσκευή πατιέται
        case leds = 3         // εφαρμογή -> υπηρεσία: θέση, μάσκα λυχνιών
        case devices = 10     // υπηρεσία -> εφαρμογή: συνδεδεμένες συσκευές και κατάσταση (JSON)
        case input = 11       // υπηρεσία -> εφαρμογή: θέση, πλαίσιο γεγονότων
        case touched = 12     // υπηρεσία -> εφαρμογή: αναγνωριστικό συσκευής που πατήθηκε
        case rescue = 13      // υπηρεσία -> εφαρμογή: οι συσκευές γύρισαν προσωρινά στο Mac
    }

    static func pack(_ k: Kind, _ d: Data) -> Data {
        var n = UInt32(d.count + 1).littleEndian
        var out = Data(bytes: &n, count: 4); out.append(k.rawValue); out.append(d)
        return out
    }
}

struct Device: Codable, Hashable {
    var id: String            // κατασκευαστής:προϊόν:σειριακός:θύρα
    var name: String
    var keyboard: Bool
    var mouse: Bool
    var seat: Int?            // σε ποια θέση ανήκει
    var held: Bool            // την κρατά αποκλειστικά η υπηρεσία
}

struct DaemonStatus: Codable {
    var devices: [Device]
    var permitted: Bool       // άδεια «Παρακολούθηση εισόδου»
    var error: String?
}

/// Διαβάζει και γράφει ολόκληρα μηνύματα σε περιγραφέα αρχείου.
final class Channel {
    let fd: Int32
    private let lock = NSLock()
    private var closed = false
    init(_ fd: Int32) {
        self.fd = fd
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    @discardableResult func send(_ k: Wire.Kind, _ d: Data = Data()) -> Bool { write(Wire.pack(k, d)) }

    @discardableResult func write(_ d: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if closed { return false }
        return d.withUnsafeBytes { b in
            var off = 0
            while off < b.count {
                let r = Darwin.write(fd, b.baseAddress! + off, b.count - off)
                if r < 0 && errno == EINTR { continue }
                if r <= 0 { return false }
                off += r
            }
            return true
        }
    }

    func read(_ n: Int) -> Data? {
        if n == 0 { return Data() }
        var d = Data(count: n), off = 0
        while off < n {
            let r = d.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + off, n - off) }
            if r < 0 && errno == EINTR { continue }
            if r <= 0 { return nil }
            off += r
        }
        return d
    }

    func next() -> (Wire.Kind, Data)? {
        while true {
            guard let h = read(4) else { return nil }
            let n = h.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
            guard n >= 1, n < 1 << 20, let b = read(n) else { return nil }
            if let k = Wire.Kind(rawValue: b[b.startIndex]) { return (k, b.dropFirst()) }
        }
    }

    func close() {
        lock.lock(); defer { lock.unlock() }
        if !closed { closed = true; Darwin.close(fd) }
    }
    /// Ξυπνά όποιον διαβάζει, χωρίς να ελευθερώσει ακόμη τον αριθμό του περιγραφέα.
    func shut() { shutdown(fd, SHUT_RDWR) }
}

func unixAddress<T>(_ path: String, _ f: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
    var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &a.sun_path) { p in
        for (i, c) in path.utf8.prefix(p.count - 1).enumerated() { p[i] = c }
    }
    return withUnsafePointer(to: &a) { p in
        p.withMemoryRebound(to: sockaddr.self, capacity: 1) { f($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
}

func log(_ s: String) {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    FileHandle.standardError.write(Data("\(f.string(from: Date())) \(s)\n".utf8))
}

/// Ένα γεγονός 12 byte: σελίδα, χρήση, τιμή (little endian), όπως το διαβάζει το gd-input.
func inputFrame(_ ev: [(UInt32, UInt32, Int32)]) -> Data {
    var d = Data(capacity: 2 + ev.count * 12)
    withUnsafeBytes(of: UInt16(ev.count).littleEndian) { d.append(contentsOf: $0) }
    for e in ev {
        withUnsafeBytes(of: e.0.littleEndian) { d.append(contentsOf: $0) }
        withUnsafeBytes(of: e.1.littleEndian) { d.append(contentsOf: $0) }
        withUnsafeBytes(of: e.2.littleEndian) { d.append(contentsOf: $0) }
    }
    return d
}

func frameEvents(_ d: Data) -> [(UInt32, UInt32, Int32)] {
    let b = [UInt8](d); guard b.count >= 2 else { return [] }
    let n = min(Int(b[0]) | Int(b[1]) << 8, (b.count - 2) / 12)
    func u(_ o: Int) -> UInt32 { UInt32(b[o]) | UInt32(b[o+1]) << 8 | UInt32(b[o+2]) << 16 | UInt32(b[o+3]) << 24 }
    return (0..<n).map { (u(2 + $0*12), u(6 + $0*12), Int32(bitPattern: u(10 + $0*12))) }
}
