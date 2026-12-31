// mac/SeatVM.swift
// Μία θέση: η εικονική μηχανή Linux, οι φάκελοί της, η μνήμη της και τα κανάλια επικοινωνίας.
import AppKit
import Virtualization

struct GuestError: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

@MainActor
final class SeatVM: NSObject, VZVirtualMachineDelegate {
    enum State: Equatable { case off, starting, running, stopping, failed(String) }
    let id: Int
    private(set) var state: State = .off { didSet { if state != oldValue { log("θέση \(id): \(state)"); onChange?() } } }
    private(set) var vm: VZVirtualMachine?
    var onChange: (() -> Void)?
    var onLeds: ((UInt8) -> Void)?
    var stats: [String: Any] = [:]
    var statsAt = Date.distantPast
    var targetMB = 0
    var lastInput = Date()
    var stoppedAt = Date.distantPast
    let input = InputPipe()
    private var agent: Agent?
    private var printProxy: PrintProxy?
    private var generation = 0

    init(id: Int) { self.id = id }
    var isOn: Bool { state == .starting || state == .running || state == .stopping }
    private var dir: URL { Paths.vm(id) }
    private var disk: URL { dir.appendingPathComponent("disk.img") }
    static let diskBytes: UInt64 = 80 << 30        // αραιό αρχείο: πιάνει μόνο ό,τι γράφεται

    // MARK: δίσκος

    func prepareDisk() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for u in [Paths.shared, Paths.personal(id)] { try fm.createDirectory(at: u, withIntermediateDirectories: true) }
        if !fm.fileExists(atPath: disk.path) {
            guard fm.fileExists(atPath: Paths.base.path) else { throw GuestError("Λείπει η εικόνα Linux. Τρέξτε ξανά την εγκατάσταση.") }
            let tmp = dir.appendingPathComponent("disk.new")
            try? fm.removeItem(at: tmp)
            try fm.copyItem(at: Paths.base, to: tmp)       // στο APFS είναι στιγμιαίο και δεν πιάνει χώρο
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
            guard truncate(tmp.path, off_t(Self.diskBytes)) == 0 else { throw GuestError("Δεν μεγάλωσε ο δίσκος της θέσης.") }
            try fm.moveItem(at: tmp, to: disk)
            var u = disk; var v = URLResourceValues(); v.isExcludedFromBackup = true; try? u.setResourceValues(v)
        }
    }

    var snapshots: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("backup-") }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Ένα αντίγραφο την ημέρα πριν από την εκκίνηση, κρατάμε τα τρία τελευταία.
    private func snapshotDaily() {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        let u = dir.appendingPathComponent("backup-\(f.string(from: Date())).img")
        guard !FileManager.default.fileExists(atPath: u.path) else { return }
        if clonefile(disk.path, u.path, 0) != 0 { log("θέση \(id): χωρίς ημερήσιο αντίγραφο (\(String(cString: strerror(errno))))"); return }
        var x = u; var v = URLResourceValues(); v.isExcludedFromBackup = true; try? x.setResourceValues(v)
        for old in snapshots.dropFirst(3) { try? FileManager.default.removeItem(at: old) }
    }

    func restore(_ snap: URL) throws {
        guard !isOn else { throw GuestError("Κλείστε πρώτα τη θέση.") }
        let keep = dir.appendingPathComponent("disk.old"), fm = FileManager.default
        try? fm.removeItem(at: keep)
        try fm.moveItem(at: disk, to: keep)
        do { try fm.copyItem(at: snap, to: disk) } catch { try? fm.moveItem(at: keep, to: disk); throw error }
    }

    /// Ξαναφτιάχνει τη θέση από την αρχή. Τα έγγραφα μένουν, γιατί βρίσκονται στο Mac.
    func recreate() throws {
        guard !isOn else { throw GuestError("Κλείστε πρώτα τη θέση.") }
        let keep = dir.appendingPathComponent("disk.old"), fm = FileManager.default
        try? fm.removeItem(at: keep)
        if fm.fileExists(atPath: disk.path) { try fm.moveItem(at: disk, to: keep) }
        try? fm.removeItem(at: dir.appendingPathComponent("efi.vars"))
        try prepareDisk()
    }

    // MARK: ρύθμιση μηχανής

    private func stored(_ name: String, _ make: () -> Data) throws -> Data {
        let u = dir.appendingPathComponent(name)
        if let d = try? Data(contentsOf: u), !d.isEmpty { return d }
        let d = make(); try d.write(to: u, options: .atomic); return d
    }

    func configuration(size: (Int, Int), sound: Bool) throws -> VZVirtualMachineConfiguration {
        let c = VZVirtualMachineConfiguration()
        let platform = VZGenericPlatformConfiguration()
        let mid = try stored("machine.id") { VZGenericMachineIdentifier().dataRepresentation }
        if let m = VZGenericMachineIdentifier(dataRepresentation: mid) { platform.machineIdentifier = m }
        c.platform = platform
        let boot = VZEFIBootLoader(), vars = dir.appendingPathComponent("efi.vars")
        boot.variableStore = FileManager.default.fileExists(atPath: vars.path) ? VZEFIVariableStore(url: vars) : try VZEFIVariableStore(creatingVariableStoreAt: vars)
        c.bootLoader = boot

        let phys = Int(ProcessInfo.processInfo.physicalMemory >> 20)
        let mb = UInt64(Governor.ceiling(physical: phys)) << 20
        c.memorySize = min(max(mb, VZVirtualMachineConfiguration.minimumAllowedMemorySize), VZVirtualMachineConfiguration.maximumAllowedMemorySize)
        c.cpuCount = min(max(2, ProcessInfo.processInfo.processorCount * 6 / 10), VZVirtualMachineConfiguration.maximumAllowedCPUCount)
        c.memoryBalloonDevices = [VZVirtioTraditionalMemoryBalloonDeviceConfiguration()]
        c.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        c.socketDevices = [VZVirtioSocketDeviceConfiguration()]

        let att = try VZDiskImageStorageDeviceAttachment(url: disk, readOnly: false, cachingMode: .cached, synchronizationMode: .fsync)
        c.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: att)]

        let net = VZVirtioNetworkDeviceConfiguration(); net.attachment = VZNATNetworkDeviceAttachment()
        let mac = String(decoding: try stored("mac.txt") { Data(VZMACAddress.randomLocallyAdministered().string.utf8) }, as: UTF8.self)
        if let m = VZMACAddress(string: mac) { net.macAddress = m }
        c.networkDevices = [net]

        let gpu = VZVirtioGraphicsDeviceConfiguration()
        gpu.scanouts = [VZVirtioGraphicsScanoutConfiguration(widthInPixels: size.0, heightInPixels: size.1)]
        c.graphicsDevices = [gpu]
        // Μόνο για τον χειρισμό της θέσης από το Mac· οι θέσεις χρησιμοποιούν το κανάλι του InputPipe.
        c.keyboards = [VZUSBKeyboardConfiguration()]
        c.pointingDevices = [VZUSBScreenCoordinatePointingDeviceConfiguration()]

        c.directorySharingDevices = [("koinos", Paths.shared), ("prosopika", Paths.personal(id))].map {
            let f = VZVirtioFileSystemDeviceConfiguration(tag: $0.0)
            f.share = VZSingleDirectoryShare(directory: VZSharedDirectory(url: $0.1, readOnly: false))
            return f
        }
        if sound {
            let s = VZVirtioSoundDeviceConfiguration(), o = VZVirtioSoundDeviceOutputStreamConfiguration()
            o.sink = VZHostAudioOutputStreamSink(); s.streams = [o]; c.audioDevices = [s]
        }
        let logURL = dir.appendingPathComponent("console.log")
        try? FileManager.default.removeItem(at: logURL)
        let serial = VZVirtioConsoleDeviceSerialPortConfiguration()
        serial.attachment = try VZFileSerialPortAttachment(url: logURL, append: false)
        c.serialPorts = [serial]
        try c.validate()
        return c
    }

    // MARK: κύκλος ζωής

    func start(size: (Int, Int), sound: Bool) {
        guard !isOn else { return }
        generation += 1; let gen = generation
        state = .starting
        do {
            try prepareDisk(); snapshotDaily()
            let m = VZVirtualMachine(configuration: try configuration(size: size, sound: sound))
            m.delegate = self; vm = m; stats = [:]; lastInput = Date()
            targetMB = Governor.ceiling(physical: Int(ProcessInfo.processInfo.physicalMemory >> 20))
            m.start { [weak self] r in
                MainActor.assumeIsolated {
                    guard let self, self.generation == gen else { return }
                    switch r {
                    case .success: self.connect(gen)
                    case .failure(let e): self.ended(.failed(e.localizedDescription))
                    }
                }
            }
        } catch { ended(.failed(error.localizedDescription)) }
    }

    private func connect(_ gen: Int) {
        guard let sock = vm?.socketDevices.first as? VZVirtioSocketDevice else { return }
        let p = PrintProxy(); printProxy = p
        let l = VZVirtioSocketListener(); l.delegate = p; sock.setSocketListener(l, forPort: 5003)
        Task { @MainActor in
            while generation == gen, state == .starting || state == .running {
                if !input.connected, let c = try? await sock.connect(toPort: 5001) {
                    input.attach(c) { [weak self] m in DispatchQueue.main.async { self?.onLeds?(m) } }
                }
                if agent == nil, let c = try? await sock.connect(toPort: 5002) {
                    let a = Agent(c); agent = a
                    a.onClose = { [weak self] in DispatchQueue.main.async { if self?.agent === a { self?.agent = nil } } }
                    if state == .starting { state = .running }
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    func call(_ cmd: String, _ args: [String: Any] = [:], timeout: Double = 30) async throws -> [String: Any] {
        guard let a = agent else { throw GuestError("Η θέση \(id) δεν είναι ανοιχτή.") }
        return try await a.call(cmd, args, timeout: timeout)
    }

    func refreshStats() {
        guard state == .running else { return }
        Task { if let s = try? await call("stats", timeout: 5) { stats = s; statsAt = Date() } }
    }

    private var shrinking = false

    /// touched: πόση μνήμη έχουν πραγματικά αγγίξει οι θέσεις πέρα από τους νέους στόχους.
    /// Πριν από κάθε μείωση το Linux μηδενίζει όσα θα δώσει πίσω, αλλιώς το macOS θα έπρεπε να τα γράψει στον δίσκο.
    func setMemory(_ mb: Int, touched: Int) {
        if targetMB > 0, targetMB - mb >= 128, touched >= 128, state == .running {
            if shrinking { return }
            shrinking = true; let gen = generation, give = min(targetMB - mb, touched)
            Task { @MainActor in
                _ = try? await call("scrub", ["mb": give], timeout: 60)
                shrinking = false
                if gen == generation { applyMemory(mb) }
            }
        } else { applyMemory(mb) }
    }

    private func applyMemory(_ mb: Int) {
        guard let b = vm?.memoryBalloonDevices.first as? VZVirtioTraditionalMemoryBalloonDevice else { return }
        let bytes = min(UInt64(mb) << 20, vm.map { _ in UInt64(Governor.ceiling(physical: Int(ProcessInfo.processInfo.physicalMemory >> 20))) << 20 } ?? 0)
        if b.targetVirtualMachineMemorySize != bytes { b.targetVirtualMachineMemorySize = bytes }
        targetMB = Int(bytes >> 20)
    }

    /// Κανονικό κλείσιμο. Αν το Linux δεν ανταποκριθεί, κλείνει αναγκαστικά μετά από 60 δευτερόλεπτα.
    func stop() {
        guard state == .running || state == .starting else { return }
        let gen = generation, m = vm; state = .stopping
        Task { @MainActor in
            if (try? await call("shutdown", timeout: 5)) == nil, m?.canRequestStop == true { try? m?.requestStop() }
            for _ in 0..<120 { try? await Task.sleep(nanoseconds: 500_000_000); if generation != gen || !isOn { return } }
            log("θέση \(id): αναγκαστικό κλείσιμο"); kill()
        }
    }

    func kill() {
        guard let m = vm, m.canStop else { ended(.off); return }
        m.stop { [weak self] _ in MainActor.assumeIsolated { self?.ended(.off) } }
    }

    private func ended(_ s: State) {
        generation += 1
        input.detach(); agent?.close(); agent = nil; printProxy = nil
        vm = nil; stats = [:]; targetMB = 0; shrinking = false; stoppedAt = Date()
        state = s
    }

    nonisolated func guestDidStop(_ m: VZVirtualMachine) { MainActor.assumeIsolated { if m === vm { ended(.off) } } }
    nonisolated func virtualMachine(_ m: VZVirtualMachine, didStopWithError e: Error) {
        MainActor.assumeIsolated { if m === vm { ended(.failed(e.localizedDescription)) } }
    }
}

/// Μεταφέρει τα πλήκτρα και το ποντίκι στο Linux. Γράφεται απευθείας από το νήμα της υπηρεσίας, χωρίς να περνά από την οθόνη.
final class InputPipe: @unchecked Sendable {
    private let lock = NSLock()
    private var conn: VZVirtioSocketConnection?, ch: Channel?
    var connected: Bool { lock.lock(); defer { lock.unlock() }; return ch != nil }

    func attach(_ c: VZVirtioSocketConnection, leds: @escaping @Sendable (UInt8) -> Void) {
        let n = Channel(dup(c.fileDescriptor))
        lock.lock(); conn = c; ch = n; lock.unlock()
        Thread.detachNewThread { [weak self] in
            while let d = n.read(1) { leds(d[d.startIndex]) }
            self?.lock.lock(); if self?.ch === n { self?.ch = nil; self?.conn = nil }; self?.lock.unlock()
            n.close()
        }
    }
    func send(_ frame: Data) { lock.lock(); let c = ch; lock.unlock(); c?.write(frame) }
    func detach() { lock.lock(); let c = ch; ch = nil; conn = nil; lock.unlock(); c?.shut() }
}

/// Εντολές προς την υπηρεσία gd-agent, μία γραμμή JSON τη φορά.
final class Agent: @unchecked Sendable {
    private let conn: VZVirtioSocketConnection, ch: Channel, lock = NSLock()
    private var next = 1
    private var waiting: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private var dead = false
    var onClose: (@Sendable () -> Void)?

    init(_ c: VZVirtioSocketConnection) {
        conn = c; ch = Channel(dup(c.fileDescriptor))
        Thread.detachNewThread { [self] in
            var buf = Data(), chunk = [UInt8](repeating: 0, count: 65536)
            while true {
                let r = Darwin.read(ch.fd, &chunk, chunk.count)
                if r < 0 && errno == EINTR { continue }
                if r <= 0 { break }
                buf.append(contentsOf: chunk[0..<r])
                while let nl = buf.firstIndex(of: 10) {
                    let line = buf[buf.startIndex..<nl]; buf = Data(buf[(nl + 1)...])
                    guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let id = o["id"] as? Int else { continue }
                    if o["ok"] as? Bool == true { finish(id, .success(o["result"] as? [String: Any] ?? [:])) }
                    else { finish(id, .failure(GuestError(o["error"] as? String ?? "άγνωστο σφάλμα"))) }
                }
            }
            lock.lock(); dead = true; let w = waiting; waiting = [:]; lock.unlock()
            w.values.forEach { $0.resume(throwing: GuestError("Η σύνδεση με τη θέση έκλεισε.")) }
            ch.close(); onClose?()
        }
    }

    private func finish(_ id: Int, _ r: Result<[String: Any], Error>) {
        lock.lock(); let w = waiting.removeValue(forKey: id); lock.unlock()
        w?.resume(with: r)
    }

    func call(_ cmd: String, _ args: [String: Any], timeout: Double) async throws -> [String: Any] {
        let argData = try JSONSerialization.data(withJSONObject: args)
        return try await withCheckedThrowingContinuation { k in
            lock.lock()
            if dead { lock.unlock(); k.resume(throwing: GuestError("Η σύνδεση με τη θέση έκλεισε.")); return }
            let id = next; next += 1; waiting[id] = k
            lock.unlock()
            var d = Data("{\"id\":\(id),\"cmd\":\"\(cmd)\",\"args\":".utf8); d.append(argData); d.append(Data("}\n".utf8))
            DispatchQueue.global().async { if !self.ch.write(d) { self.finish(id, .failure(GuestError("Η θέση δεν απαντά."))) } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { self.finish(id, .failure(GuestError("Η θέση άργησε να απαντήσει."))) }
        }
    }
    func close() { ch.shut() }
}

/// Δίνει στο Linux πρόσβαση μόνο στους εκτυπωτές του Mac (CUPS στο 127.0.0.1:631), χωρίς να ανοίγει θύρα στο δίκτυο.
final class PrintProxy: NSObject, VZVirtioSocketListenerDelegate {
    func listener(_ l: VZVirtioSocketListener, shouldAcceptNewConnection c: VZVirtioSocketConnection, from d: VZVirtioSocketDevice) -> Bool {
        let g = dup(c.fileDescriptor), s = socket(AF_INET, SOCK_STREAM, 0)
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = UInt16(631).bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
        guard ok else { close(g); close(s); return false }
        let group = DispatchGroup()
        for (from, to) in [(g, s), (s, g)] {
            var on: Int32 = 1; setsockopt(to, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
            group.enter()
            Thread.detachNewThread {
                var b = [UInt8](repeating: 0, count: 65536)
                pump: while true {
                    let r = read(from, &b, b.count)
                    if r < 0 && errno == EINTR { continue }
                    if r <= 0 { break }
                    var o = 0
                    while o < r { let w = b.withUnsafeBytes { write(to, $0.baseAddress! + o, r - o) }; if w <= 0 { break pump }; o += w }
                }
                shutdown(to, SHUT_WR); group.leave()
            }
        }
        group.notify(queue: .global()) { close(g); close(s); _ = c }     // κρατά τη σύνδεση ζωντανή ως το τέλος
        return true
    }
}
