// mac/DaemonClient.swift
// Σύνδεση της εφαρμογής με την υπηρεσία συσκευών. Ξανασυνδέεται μόνη της.
import Foundation

final class DaemonClient: @unchecked Sendable {
    private let lock = NSLock()
    private var ch: Channel?
    private var assignment: [String: Int] = [:]
    var onInput: (@Sendable (Int, Data) -> Void)?                 // στο νήμα της υπηρεσίας, για ελάχιστη καθυστέρηση
    var onStatus: ((DaemonStatus?) -> Void)?            // στο κύριο νήμα
    var onTouched: ((String) -> Void)?
    var onRescue: (() -> Void)?

    func start() {
        Thread.detachNewThread { [self] in
            Thread.current.qualityOfService = .userInteractive
            while true {
                let s = socket(AF_UNIX, SOCK_STREAM, 0)
                if unixAddress(Paths.inputSocket, { connect(s, $0, $1) }) != 0 { close(s); sleep(1); continue }
                let c = Channel(s)
                lock.lock(); ch = c; let a = assignment; lock.unlock()
                send(a)
                while let (k, d) = c.next() {
                    switch k {
                    case .input: if let s = d.first { onInput?(Int(s), Data(d.dropFirst())) }
                    case .devices: let st = try? JSONDecoder().decode(DaemonStatus.self, from: d); DispatchQueue.main.async { self.onStatus?(st) }
                    case .touched: let id = String(decoding: d, as: UTF8.self); DispatchQueue.main.async { self.onTouched?(id) }
                    case .rescue: DispatchQueue.main.async { self.onRescue?() }
                    default: break
                    }
                }
                lock.lock(); ch = nil; lock.unlock()
                c.close(); DispatchQueue.main.async { self.onStatus?(nil) }
                sleep(1)
            }
        }
    }
    private var current: Channel? { lock.lock(); defer { lock.unlock() }; return ch }
    private func send(_ a: [String: Int]) { if let j = try? JSONEncoder().encode(a) { current?.send(.assign, j) } }
    func assign(_ a: [String: Int]) { lock.lock(); assignment = a; lock.unlock(); send(a) }
    func learn(_ on: Bool) { current?.send(.learn, Data([on ? 1 : 0])) }
    func leds(_ seat: Int, _ mask: UInt8) { current?.send(.leds, Data([UInt8(seat), mask])) }
}
