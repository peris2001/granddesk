// mac/App.swift
// Εφαρμογή στη γραμμή μενού.
import AppKit
import IOKit.hid
import IOKit.hidsystem
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let center = Center.shared
    var item: NSStatusItem!, setup: NSWindow?, server: ControlServer?

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: "GrandDesk")
        let m = NSMenu(); m.delegate = self; item.menu = m
        let main = NSMenu(), edit = NSMenuItem(), sub = NSMenu(title: "Επεξεργασία")     // για επικόλληση στα πεδία
        for (t, s, k) in [("Αποκοπή", #selector(NSText.cut(_:)), "x"), ("Αντιγραφή", #selector(NSText.copy(_:)), "c"), ("Επικόλληση", #selector(NSText.paste(_:)), "v"), ("Επιλογή όλων", #selector(NSText.selectAll(_:)), "a")] { sub.addItem(withTitle: t, action: s, keyEquivalent: k) }
        edit.submenu = sub; main.addItem(NSMenuItem()); main.addItem(edit); NSApp.mainMenu = main
        center.start()
        server = ControlServer(center); server?.start()
        if !center.config.configured && Paths.env["GRANDDESK_QUIET"] == nil {
            openSetup()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted { Self.askInputPermission() } }
        }
    }

    /// Όχι μέσα από την ουρά του κύριου νήματος: το κλείσιμο περιμένει εργασίες της ίδιας ουράς.
    static func quit(after s: Double = 0) {
        Center.shared.lock.unlock()
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: s, inModes: [.common])
    }

    static func askInputPermission() {
        if IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) { return }
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") { NSWorkspace.shared.open(u) }
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ t: String, _ to: NSMenu, _ on: Bool = true, _ f: @escaping () -> Void) {
            let i = NSMenuItem(title: t, action: #selector(run(_:)), keyEquivalent: ""); i.target = self; i.representedObject = Block(f); i.isEnabled = on; to.addItem(i)
        }
        m.autoenablesItems = false
        for s in center.config.seats {
            let v = center.seats[s.id]!, sub = NSMenu(); sub.autoenablesItems = false
            let top = NSMenuItem(title: "\(s.name): \(center.describe(s.id))", action: nil, keyEquivalent: ""); top.submenu = sub; m.addItem(top)
            add("Άνοιγμα", sub, !v.isOn && s.ready) { self.center.startSeat(s.id) }
            add("Κλείσιμο", sub, v.state == .running) { self.center.stopSeat(s.id) }
            let c = center.controlling == s.id
            add(c ? "Τέλος χειρισμού από το Mac" : "Χειρισμός από το Mac", sub, c || v.state == .running) { self.center.control(c ? nil : s.id) }
            sub.addItem(.separator())
            add("Προσωπικός φάκελος", sub) { NSWorkspace.shared.open(Paths.personal(s.id)) }
            let snaps = NSMenuItem(title: "Επιστροφή σε προηγούμενη μέρα", action: nil, keyEquivalent: ""), sm = NSMenu(); sm.autoenablesItems = false; snaps.submenu = sm
            for u in v.snapshots {
                let d = u.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "backup-", with: "")
                add(d, sm, !v.isOn) { self.confirm("Να γυρίσει η «\(s.name)» όπως ήταν στις \(d);", "Τα έγγραφα και ο κοινός φάκελος δεν αλλάζουν.") { try v.restore(u) } }
            }
            snaps.isEnabled = !v.snapshots.isEmpty && !v.isOn; sub.addItem(snaps)
            add("Αναγκαστικό κλείσιμο", sub, v.isOn) { self.confirm("Αναγκαστικό κλείσιμο της «\(s.name)»;", "Ό,τι δεν έχει αποθηκευτεί χάνεται.") { v.kill() } }
            add("Ξαναφτιάξε τη θέση από την αρχή", sub, !v.isOn) {
                self.confirm("Να ξαναφτιαχτεί η «\(s.name)» από την αρχή;", "Τα έγγραφα και ο κοινός φάκελος μένουν. Χάνονται οι ρυθμίσεις και οι αποθηκευμένοι κωδικοί του περιηγητή.") {
                    try v.recreate(); self.center.update(s.id) { $0.ready = false }; self.center.redraw(); self.openSetup()
                }
            }
        }
        m.addItem(.separator())
        add("Κοινός φάκελος", m) { NSWorkspace.shared.open(Paths.shared) }
        add("Κλείδωμα θέσης 1  (Ctrl+Cmd+Q)", m) { self.center.lock.lock() }
        add("Ανανέωση εκτυπωτών", m) { self.center.syncPrinters(force: true) }
        add("Ρυθμίσεις…", m) { self.openSetup() }
        m.addItem(.separator())
        add("Κλείσιμο όλων και έξοδος", m) { NSApp.terminate(nil) }
    }
    final class Block: NSObject { let f: () -> Void; init(_ f: @escaping () -> Void) { self.f = f } }
    @objc func run(_ i: NSMenuItem) { (i.representedObject as? Block)?.f() }

    func confirm(_ t: String, _ d: String, _ f: () throws -> Void) {
        let a = NSAlert(); a.messageText = t; a.informativeText = d; a.addButton(withTitle: "Ναι"); a.addButton(withTitle: "Άκυρο")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        do { try f() } catch { let e = NSAlert(); e.messageText = "Δεν έγινε"; e.informativeText = error.localizedDescription; e.runModal() }
    }

    func openSetup() {
        if setup == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 560), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "GrandDesk"; w.isReleasedWhenClosed = false; w.contentViewController = NSHostingController(rootView: SetupView()); setup = w
        }
        if let s = NSScreen.screens.first(where: { $0.isMain }), let w = setup { w.setFrameOrigin(NSPoint(x: s.frame.midX - w.frame.width / 2, y: s.frame.midY - w.frame.height / 2)) }
        NSApp.activate(ignoringOtherApps: true); setup?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        if !center.seats.values.contains(where: { $0.isOn }) { return .terminateNow }
        Task { await center.shutdown(); a.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

/// Εντολές από το Τερματικό: granddesk status, start 2, stop 3, exec 2 '...'. Μόνο ο ίδιος χρήστης του Mac έχει πρόσβαση.
@MainActor
final class ControlServer {
    let center: Center
    init(_ c: Center) { center = c }
    func start() {
        let p = Paths.control; unlink(p)
        try? FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard unixAddress(p, { bind(s, $0, $1) }) == 0, listen(s, 4) == 0 else { log("control: \(String(cString: strerror(errno)))"); return }
        chmod(p, 0o600)
        Thread.detachNewThread { [self] in
            while true {
                let c = accept(s, nil, nil); if c < 0 { usleep(100_000); continue }
                let ch = Channel(c)
                guard let h = ch.read(4) else { ch.close(); continue }
                let n = h.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
                guard n < 1 << 20, let d = ch.read(n), let a = try? JSONDecoder().decode([String].self, from: d) else { ch.close(); continue }
                Task { @MainActor in
                    var r: [String: Any]
                    do { r = try await self.handle(a) } catch { r = ["error": error.localizedDescription] }
                    let j = (try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
                    DispatchQueue.global().async { ch.write(j); ch.close() }
                }
            }
        }
    }
    func handle(_ a: [String]) async throws -> [String: Any] {
        let id = a.count > 1 ? Int(a[1]) : nil
        func seat() throws -> SeatVM { guard let i = id, let v = center.seats[i] else { throw GuestError("Ποια θέση; 2 ή 3") }; return v }
        switch a.first ?? "status" {
        case "status": return center.status()
        case "start": center.startSeat(try seat().id); return ["ok": true]
        case "stop": try seat().stop(); return ["ok": true]
        case "kill": try seat().kill(); return ["ok": true]
        case "exec":
            guard a.count > 2 else { throw GuestError("granddesk exec 2 'εντολή'") }
            return try await seat().call("exec", ["command": a[2], "timeout": 600], timeout: 620)
        case "password":          // granddesk password 2 : ο κωδικός διαβάζεται κρυφά από το Τερματικό
            guard a.count > 2 else { throw GuestError("Λείπει ο κωδικός") }
            let v = try seat()
            if center.seat(v.id)?.ready == true && v.state == .running { return try await v.call("password", ["password": a[2]]) }
            center.passwords[v.id] = a[2]; center.config.configured = true; center.config.save()
            if v.state == .running { await center.provision(v.id) } else { center.startSeat(v.id) }
            return ["ok": true]
        case "memory":            // granddesk memory 2 3000 : σταθερή μνήμη σε MB, granddesk memory 2 : πάλι αυτόματη
            center.fixedMemory[try seat().id] = a.count > 2 ? Int(a[2]) : nil; center.balance(); return ["ok": true]
        case "home":
            guard a.count > 1 else { throw GuestError("granddesk home https://… 'Τίτλος'") }
            center.config.homeURL = a[1]; if a.count > 2 { center.config.homeTitle = a[2] }; center.config.save(); return ["ok": true]
        case "assign":            // granddesk assign <συσκευή> <θέση>
            guard a.count > 2, let s = Int(a[2]) else { throw GuestError("granddesk assign <συσκευή> <1|2|3>") }
            return ["message": center.assign(a[1], to: s == 1 ? nil : s)]
        case "control": center.control(id == 1 ? nil : id); return ["ok": true]
        case "settings":          // granddesk settings 4 : ανοίγει τις ρυθμίσεις σε συγκεκριμένη καρτέλα
            (NSApp.delegate as? AppDelegate)?.openSetup()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NotificationCenter.default.post(name: .init("granddesk.tab"), object: id ?? 2) }
            return ["ok": true]
        case "lock": center.lock.lock(); return ["ok": true]
        case "arrange":
            return ["result": Int(Displays.arrange([2, 3].compactMap { center.screen($0)?.displayID }).rawValue)]
        case "printers": center.syncPrinters(force: true); return ["ok": true]
        case "restore":
            let v = try seat(); guard let s = v.snapshots.first(where: { a.count < 3 || $0.lastPathComponent.contains(a[2]) }) else { throw GuestError("Δεν βρέθηκε αντίγραφο") }
            try v.restore(s); return ["restored": s.lastPathComponent]
        case "quit": AppDelegate.quit(after: 0.3); return ["ok": true]
        default: throw GuestError("Εντολές: status, start, stop, kill, exec, password, memory, home, assign, control, lock, arrange, printers, restore, quit")
        }
    }
}

enum ControlClient {
    static func run(_ args: [String]) -> Never {
        var a = args
        if a.first == "password", a.count == 2 {
            guard let p = getpass("Νέος κωδικός: "), let first = String(validatingUTF8: p), let q = getpass("Ξανά: "), String(validatingUTF8: q) == first, first.count >= 8
            else { print("Οι κωδικοί δεν ταιριάζουν ή έχουν κάτω από 8 χαρακτήρες."); exit(1) }
            a.append(first)
        }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard unixAddress(Paths.control, { connect(s, $0, $1) }) == 0 else { print("Το GrandDesk δεν τρέχει."); exit(2) }
        let ch = Channel(s), d = try! JSONEncoder().encode(a)
        var n = UInt32(d.count).littleEndian; var out = Data(bytes: &n, count: 4); out.append(d); ch.write(out)
        var r = Data(), b = [UInt8](repeating: 0, count: 65536)
        while true { let k = read(s, &b, b.count); if k <= 0 { break }; r.append(contentsOf: b[0..<k]) }
        if a.first == "exec", let o = try? JSONSerialization.jsonObject(with: r) as? [String: Any], let c = o["code"] as? Int {
            FileHandle.standardOutput.write(Data(((o["out"] as? String) ?? "").utf8)); FileHandle.standardError.write(Data(((o["err"] as? String) ?? "").utf8)); exit(Int32(truncatingIfNeeded: c))
        }
        print(String(decoding: r, as: UTF8.self))
        exit(String(decoding: r, as: UTF8.self).contains("\"error\" :") ? 1 : 0)
    }
}
