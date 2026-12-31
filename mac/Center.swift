// mac/Center.swift
// Ο συντονιστής: θέσεις, οθόνες, συσκευές, μνήμη, εκτυπωτές.
import AppKit
import IOKit.pwr_mgt

@MainActor
final class Center: ObservableObject {
    static let shared = Center()
    @Published var config = Config.load()
    @Published var devices: [Device] = []
    @Published var daemonUp = false
    @Published var permitted = false
    @Published var daemonError: String?
    @Published var learnSeat: Int?
    @Published var message = ""
    @Published var tick = 0
    let seats: [Int: SeatVM] = [2: SeatVM(id: 2), 3: SeatVM(id: 3)]
    var windows: [Int: SeatWindow] = [:]
    let daemon = DaemonClient(), cursor = CursorGuard(), lock = SeatOneLock()
    var controlling: Int?
    var host = HostLoad(physical: Int(ProcessInfo.processInfo.physicalMemory >> 20), macUsed: 4096, pressure: 1)
    var passwords: [Int: String] = [:]                 // μόνο στη μνήμη, ώσπου να δοθούν στο Linux
    private var assertion: IOPMAssertionID = 0
    private var awakeToken: NSObjectProtocol?
    private var lastBusy = Date(), printers = ""
    var quitting = false
    var fixedMemory: [Int: Int] = [:]

    func start() {
        awakeToken = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical, .idleSystemSleepDisabled], reason: "Θέσεις εργασίας")
        for (id, s) in seats {
            s.onChange = { [weak self] in self?.changed(id) }
            s.onLeds = { [weak self] m in self?.daemon.leds(id, m) }
        }
        let pipes = seats.mapValues { $0.input }
        daemon.onInput = { @Sendable [weak self] seat, frame in
            pipes[seat]?.send(frame)
            DispatchQueue.main.async { self?.activity(seat, frame) }
        }
        daemon.onStatus = { [weak self] st in
            self?.daemonUp = st != nil; self?.devices = st?.devices ?? []; self?.permitted = st?.permitted ?? false; self?.daemonError = st?.error
        }
        daemon.onTouched = { [weak self] id in self?.touched(id) }
        daemon.onRescue = { [weak self] in self?.message = "Οι συσκευές γύρισαν στο Mac για 2 λεπτά." }
        daemon.start(); pushDevices()
        cursor.start(); lock.onChange = { [weak self] in self?.tick += 1 }
        if !SeatOneLock.captureLockShortcut({ [weak self] in self?.lock.lock() }) { log("το Ctrl+Cmd+Q δεν δεσμεύτηκε") }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.beat() } }
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.syncPrinters() } }
        autoDisplays(); layout()
        if config.configured && config.autostart { for s in config.seats where s.ready { startSeat(s.id) } }
    }

    func seat(_ id: Int) -> SeatConfig? { config.seats.first { $0.id == id } }
    func update(_ id: Int, _ f: (inout SeatConfig) -> Void) {
        guard let i = config.seats.firstIndex(where: { $0.id == id }) else { return }
        f(&config.seats[i]); config.save()
    }

    // MARK: οθόνες

    func screen(_ id: Int) -> NSScreen? {
        guard let u = seat(id)?.display else { return nil }
        return NSScreen.screens.first { $0.uuid == u && !$0.isMain }
    }
    /// Πρώτη φορά: οι δύο οθόνες που δεν είναι η κύρια, από αριστερά προς τα δεξιά.
    func autoDisplays() {
        let free = NSScreen.screens.filter { !$0.isMain }.sorted { $0.frame.minX < $1.frame.minX }.map(\.uuid)
        for s in config.seats where s.display == nil {
            let used = config.seats.compactMap(\.display)
            if let u = free.first(where: { !used.contains($0) }) { update(s.id) { $0.display = u } }
        }
    }
    func swapDisplays() {
        guard let a = seat(2)?.display, let b = seat(3)?.display else { return }
        update(2) { $0.display = b }; update(3) { $0.display = a }; layout()
    }
    func layout() {
        autoDisplays()
        for s in config.seats {
            let scr = screen(s.id)
            if let w = windows[s.id], scr == nil || w.screenUUID != scr!.uuid || w.window.frame != scr!.frame { w.close(); windows[s.id] = nil }
            if windows[s.id] == nil, let scr { windows[s.id] = SeatWindow(screen: scr) }
        }
        redraw()
    }
    func redraw() {
        for s in config.seats {
            guard let w = windows[s.id], let v = seats[s.id] else { continue }
            let note: String? = !s.ready ? "Η θέση δεν έχει ρυθμιστεί ακόμη. Ανοίξτε τις ρυθμίσεις του GrandDesk στο Mac."
                : s.devices.isEmpty ? "Δεν έχει οριστεί πληκτρολόγιο. Ανοίξτε τις ρυθμίσεις του GrandDesk στο Mac." : nil
            w.show(name: s.name, state: v.state, vm: v.vm, note: note)
        }
        tick += 1
    }

    // MARK: συσκευές

    func pushDevices() {
        var a: [String: Int] = [:]
        for s in config.seats { for d in s.devices { a[d] = s.id } }
        daemon.assign(a)
    }
    func learn(_ seat: Int?) { learnSeat = seat; daemon.learn(seat != nil) }
    private func touched(_ id: String) {
        guard let s = learnSeat else { return }
        message = assign(id, to: s == 1 ? nil : s)
    }
    /// Δεν αφήνει τη θέση 1 χωρίς πληκτρολόγιο ή ποντίκι.
    @discardableResult func assign(_ id: String, to seat: Int?) -> String {
        guard let d = devices.first(where: { $0.id == id }) else { return "" }
        if let seat {
            let rest = devices.filter { x in x.id != id && !config.seats.contains { $0.devices.contains(x.id) } }
            if (d.keyboard && !rest.contains { $0.keyboard }) || (d.mouse && !rest.contains { $0.mouse }) {
                return "Το «\(d.name)» είναι το τελευταίο της θέσης 1 και μένει στο Mac."
            }
            if self.seat(seat)?.devices.contains(id) == true { return "Το «\(d.name)» είναι ήδη στη θέση \(seat)." }
        }
        for s in config.seats { update(s.id) { $0.devices.removeAll { $0 == id } } }
        if let seat { update(seat) { $0.devices.append(id) } }
        pushDevices(); redraw()
        return seat == nil ? "Το «\(d.name)» έμεινε στη θέση 1." : "Το «\(d.name)» ανήκει στη θέση \(seat!)."
    }

    private func activity(_ id: Int, _ frame: Data) {
        guard let v = seats[id] else { return }
        v.lastInput = Date()
        guard !v.isOn, seat(id)?.ready == true, Date().timeIntervalSince(v.stoppedAt) > 3 else { return }
        if frameEvents(frame).contains(where: { ($0.0 == 7 || $0.0 == 9) && $0.2 != 0 }) { wakeDisplays(); startSeat(id) }
    }

    // MARK: θέσεις

    func startSeat(_ id: Int) {
        guard let s = seat(id), let v = seats[id], !v.isOn, !quitting else { return }
        v.start(size: screen(id)?.guestSize ?? (1920, 1080), sound: s.sound)
    }
    func stopSeat(_ id: Int) { seats[id]?.stop() }

    private func changed(_ id: Int) {
        redraw()
        if seats[id]?.state == .running { printers = ""; Task { await provision(id); syncPrinters() } }
    }

    /// Στέλνει στο Linux τον χρήστη της θέσης. Ο κωδικός δεν αποθηκεύεται πουθενά στο Mac.
    func provision(_ id: Int) async {
        guard let s = seat(id), let v = seats[id], s.ready || passwords[id] != nil else { return }
        var a: [String: Any] = ["username": s.username, "fullname": s.name, "uid": Int(getuid()), "hostname": "thesi\(id)", "home_url": config.homeURL, "home_title": config.homeTitle]
        if let p = passwords[id] { a["password"] = p } else if s.ready { return }
        do { _ = try await v.call("setup", a, timeout: 60); passwords[id] = nil; update(id) { $0.ready = true }; message = "Η θέση \(id) είναι έτοιμη."; redraw() }
        catch { message = "Θέση \(id): \(error.localizedDescription)"; log(message) }
    }

    func control(_ id: Int?) {
        if let c = controlling { windows[c]?.control = false }
        controlling = id; cursor.enabled = id == nil
        if let id, let w = windows[id] {
            w.control = true
            if let s = screen(id) { let b = CGDisplayBounds(s.displayID); CGWarpMouseCursorPosition(CGPoint(x: b.midX, y: b.midY)); CGAssociateMouseAndMouseCursorPosition(1) }
        }
        tick += 1
    }

    // MARK: κάθε 2 δευτερόλεπτα

    private func beat() {
        let on = seats.values.filter { $0.isOn }
        on.forEach { $0.refreshStats() }
        balance()
        if !on.isEmpty { lastBusy = Date() }
        keepAwake(Date().timeIntervalSince(lastBusy) < 1800)
        if config.lockMinutes > 0, !lock.locked, !on.isEmpty || seats.values.contains(where: { $0.isOn }) {
            let anyInput = CGEventType(rawValue: ~0)!
            if CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput) > Double(config.lockMinutes * 60) { lock.lock() }
        }
        tick += 1
    }

    func balance() {
        host.pressure = HostMemory.pressure()
        let running = seats.values.filter { $0.state == .running && Date().timeIntervalSince($0.statsAt) < 15 }
        let given = seats.values.filter { $0.isOn }.reduce(0) { $0 + $1.targetMB }
        host.macUsed = max(2048, HostMemory.used() - (HostMemory.guests()?.resident ?? given))
        let ceil = Governor.ceiling(physical: host.physical)
        let loads = running.sorted { $0.id < $1.id }.map { v -> SeatLoad in
            let st = v.stats
            func n(_ k: String) -> Int { (st[k] as? NSNumber)?.intValue ?? 0 }
            return SeatLoad(id: v.id, total: n("total"), available: n("available"), swap: n("swap"), psi: (st["psi"] as? NSNumber)?.doubleValue ?? 0,
                            idle: Date().timeIntervalSince(v.lastInput) > 600, target: v.targetMB == 0 ? ceil : v.targetMB)
        }
        var plan = Governor.plan(loads, host: host)
        for (id, mb) in fixedMemory where plan[id] != nil { plan[id] = max(Governor.floorMB, mb) }
        let goal = seats.values.filter { $0.isOn }.reduce(0) { $0 + (plan[$1.id] ?? $1.targetMB) }
        let extra = max(0, (HostMemory.guests()?.footprint ?? 0) - goal)
        for (id, mb) in plan { seats[id]?.setMemory(mb, touched: extra) }
    }

    private func keepAwake(_ on: Bool) {
        if on, assertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "GrandDesk" as CFString, &assertion)
        } else if !on, assertion != 0 { IOPMAssertionRelease(assertion); assertion = 0 }
    }
    private func wakeDisplays() { var a: IOPMAssertionID = 0; IOPMAssertionDeclareUserActivity("GrandDesk" as CFString, kIOPMUserActiveLocal, &a); lastBusy = Date() }

    // MARK: εκτυπωτές

    func syncPrinters(force: Bool = false) {
        let run = seats.values.filter { $0.state == .running }
        guard !run.isEmpty else { return }
        Task {
            let list = await Task.detached { HostPrinters.list() }.value
            let key = list.queues.map { $0["queue"]! }.joined(separator: ",") + "|" + (list.def ?? "") + "|" + run.map { "\($0.id)" }.sorted().joined()
            if key == printers && !force { return }
            printers = key
            for v in run {
                do {
                    let r = try await v.call("printers", ["printers": list.queues, "default": list.def ?? ""], timeout: 120)
                    if let e = r["errors"] as? [String: String], !e.isEmpty {
                        log("εκτυπωτές θέσης \(v.id): \(e)"); printers = ""
                        // Μισοστημένη ουρά: σβήνεται, ώστε ο επόμενος συγχρονισμός (σε ένα λεπτό) να την φτιάξει σωστά.
                        for q in e.keys {
                            let name = "Mac_" + q.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? String($0) : "_" }.joined()
                            _ = try? await v.call("exec", ["command": "lpadmin -x \(name)"], timeout: 30)
                        }
                    }
                } catch { log("εκτυπωτές θέσης \(v.id): \(error.localizedDescription)"); printers = "" }
            }
        }
    }

    // MARK: κλείσιμο

    func shutdown() async {
        quitting = true
        seats.values.forEach { $0.stop() }
        for _ in 0..<150 { if !seats.values.contains(where: { $0.isOn }) { return }; try? await Task.sleep(nanoseconds: 500_000_000) }
    }

    func status() -> [String: Any] {
        var s: [[String: Any]] = []
        for c in config.seats {
            let v = seats[c.id]!
            s.append(["seat": c.id, "name": c.name, "state": "\(v.state)", "ready": c.ready, "memoryMB": v.targetMB, "guest": v.stats, "input": v.input.connected,
                      "display": c.display ?? "", "displayFound": screen(c.id) != nil, "devices": c.devices])
        }
        return ["seats": s, "mac": ["physicalMB": host.physical, "usedMB": host.macUsed, "guestsMB": HostMemory.guests()?.footprint ?? -1, "guestsResidentMB": HostMemory.guests()?.resident ?? -1, "allUsedMB": HostMemory.used(), "pressure": host.pressure],
                "daemon": daemonUp, "inputPermission": permitted, "daemonError": daemonError ?? "", "locked": lock.locked, "message": message,
                "screens": NSScreen.screens.map { ["uuid": $0.uuid, "name": $0.localizedName, "main": $0.isMain, "size": "\($0.guestSize.0)x\($0.guestSize.1)"] as [String: Any] },
                "deviceList": devices.map { ["id": $0.id, "name": $0.name, "keyboard": $0.keyboard, "mouse": $0.mouse, "held": $0.held, "seat": $0.seat ?? 1] as [String: Any] }]
    }
}

enum HostMemory {
    static func used() -> Int {
        var s = vm_statistics64(), n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &s) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &n) } }
        guard r == KERN_SUCCESS else { return 4096 }
        let pages = UInt64(s.internal_page_count) - min(UInt64(s.internal_page_count), UInt64(s.purgeable_count)) + UInt64(s.wire_count) + UInt64(s.compressor_page_count)
        return Int((pages * UInt64(vm_kernel_page_size)) >> 20)
    }
    static func pressure() -> Int {
        var v: Int32 = 1, n = 4
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &v, &n, nil, 0) == 0 ? Int(v) : 1
    }
    /// Πραγματική μνήμη των εικονικών μηχανών, από τις διεργασίες του Virtualization.
    static func guests() -> (footprint: Int, resident: Int)? {
        var pids = [pid_t](repeating: 0, count: 4096)
        let n = proc_listallpids(&pids, Int32(pids.count * 4)); guard n > 0 else { return nil }
        var sum: UInt64 = 0, res: UInt64 = 0, found = false, name = [CChar](repeating: 0, count: 4096)
        for p in pids.prefix(Int(n)) where proc_pidpath(p, &name, 4096) > 0 && String(cString: name).hasSuffix("com.apple.Virtualization.VirtualMachine") {
            var r = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(p, RUSAGE_INFO_V4, $0) } }
            if ok == 0 { sum += r.ri_phys_footprint; res += r.ri_resident_size; found = true }
        }
        return found ? (Int(sum >> 20), Int(res >> 20)) : nil
    }
}

enum HostPrinters {
    static func run(_ path: String, _ args: [String]) -> String {
        let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        p.environment = ["LANG": "C", "PATH": "/usr/bin:/bin"]
        guard (try? p.run()) != nil else { return "" }
        let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }
    static func list() -> (queues: [[String: String]], def: String?) {
        // Το «lpstat -e» δείχνει και όσους απλώς φαίνονται στο δίκτυο. Για αυτούς το Mac δεν έχει ουρά, οπότε η εκτύπωση από τις θέσεις θα αποτύγχανε.
        let own = run("/usr/bin/lpstat", ["-v"]).split(separator: "\n").map { " " + $0 }
        let q = run("/usr/bin/lpstat", ["-e"]).split(separator: "\n").map(String.init).filter { n in
            !n.isEmpty && own.contains { $0.contains(" \(n): ") } && !run("/usr/bin/lpoptions", ["-p", n]).contains("printer-is-temporary=true")
        }
        let d = run("/usr/bin/lpstat", ["-d"]).split(separator: ":").last.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return (q.map { ["queue": $0, "title": $0.replacingOccurrences(of: "_", with: " ")] }, q.contains(d ?? "") ? d : nil)
    }
}
