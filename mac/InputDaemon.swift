// mac/InputDaemon.swift
// Υπηρεσία συστήματος (root). Κρατά αποκλειστικά τα πληκτρολόγια και τα ποντίκια των θέσεων 2 και 3,
// ώστε να μη φτάνουν ποτέ στο Mac, και στέλνει τα γεγονότα στην εφαρμογή. Δεν γράφει τίποτα από όσα πατιούνται.
import Foundation
import IOKit
import IOKit.hid
import IOKit.hidsystem

final class InputDaemon {
    final class Item {
        let entry: UInt64
        let ref: IOHIDDevice, id: String, keyboard: Bool, mouse: Bool, name: String
        var open: IOOptionBits?       // πώς είναι ανοιχτή τώρα
        var error: IOReturn = kIOReturnSuccess
        var buffer = [UInt8](repeating: 0, count: 8)
        init(_ r: IOHIDDevice) {
            func p<T>(_ k: String) -> T? { IOHIDDeviceGetProperty(r, k as CFString) as? T }
            ref = r; entry = InputDaemon.entry(r)
            let v: Int = p(kIOHIDVendorIDKey) ?? 0, d: Int = p(kIOHIDProductIDKey) ?? 0, l: Int = p(kIOHIDLocationIDKey) ?? 0
            let s: String = p(kIOHIDSerialNumberKey) ?? ""
            id = String(format: "%04x:%04x:%@:%08x", v, d, s, l)
            keyboard = IOHIDDeviceConformsTo(r, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Keyboard))
            mouse = IOHIDDeviceConformsTo(r, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Mouse))
            let maker: String = p(kIOHIDManufacturerKey) ?? "", product: String = p(kIOHIDProductKey) ?? "Συσκευή USB"
            name = (product.hasPrefix(maker) || maker.isEmpty ? product : "\(maker) \(product)").trimmingCharacters(in: .whitespaces)
        }
    }

    let allowedUID: uid_t, path: String, requireApp: Bool
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    var items: [Item] = []
    var seats: [String: Int] = [:]            // συσκευή -> θέση
    var learning = false
    var client: Channel?
    var pending: [Int: [(UInt32, UInt32, Int32)]] = [:]
    var frameTime: [Int: UInt64] = [:]
    var held: [Int: Set<UInt32>] = [:]        // πατημένα πλήκτρα ανά θέση, για τον συνδυασμό διάσωσης
    var rescueUntil = Date.distantPast
    var lastTouched = ""

    init(uid: uid_t, path: String, requireApp: Bool) { allowedUID = uid; self.path = path; self.requireApp = requireApp }

    func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        let pages: [(Int, Int)] = [(1, 6), (1, 7), (1, 2), (1, 0x80), (0x0C, 1)]
        IOHIDManagerSetDeviceMatchingMultiple(manager, pages.map {
            [kIOHIDDeviceUsagePageKey: $0.0, kIOHIDDeviceUsageKey: $0.1] as CFDictionary
        } as CFArray)
        let me = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { c, _, _, d in
            Unmanaged<InputDaemon>.fromOpaque(c!).takeUnretainedValue().added(d)
        }, me)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { c, _, _, d in
            Unmanaged<InputDaemon>.fromOpaque(c!).takeUnretainedValue().removed(d)
        }, me)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)

        // Τα γεγονότα μιας αναφοράς φεύγουν μαζί, μόλις αδειάσει η ουρά.
        let obs = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [unowned self] _, _ in self.flush() }
        CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes)
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [unowned self] _ in self.apply() }
        if !permitted {
            // Η άδεια διαβάζεται μόνο στην εκκίνηση. Μόλις τη δώσει ο χρήστης, το launchd ξεκινά ξανά την υπηρεσία.
            Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
                let p = Process(); p.executableURL = Bundle.main.executableURL; p.arguments = ["check-permission"]
                p.terminationHandler = { if $0.terminationStatus == 0 { log("δόθηκε άδεια, νέα εκκίνηση"); exit(0) } }
                try? p.run()
            }
        }
        listen()
        log("υπηρεσία συσκευών έτοιμη, άδεια: \(permitted)")
        RunLoop.main.run()
        exit(0)
    }

    var permitted: Bool { IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted }

    // MARK: συσκευές

    static func entry(_ d: IOHIDDevice) -> UInt64 {
        var id: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(d), &id) == KERN_SUCCESS ? id : 0
    }

    func added(_ d: IOHIDDevice) {
        // Μια συσκευή με πολλές λειτουργίες μπορεί να αναγγελθεί περισσότερες φορές, με διαφορετική αναφορά (macOS 27).
        // Μετρά μόνο η πρώτη, αλλιώς η δεύτερη βρίσκει τη συσκευή πιασμένη από εμάς τους ίδιους.
        let e = Self.entry(d)
        if items.contains(where: { $0.ref == d || (e != 0 && $0.entry == e) }) { return }
        items.append(Item(d)); apply(); report()
    }

    func removed(_ d: IOHIDDevice) {
        let e = Self.entry(d)
        guard let i = items.firstIndex(where: { $0.ref == d || (e != 0 && $0.entry == e) }) else { return }
        let it = items.remove(at: i)
        if let s = seats[it.id] { releaseKeys(s) }
        it.open = nil
        report()
    }

    /// Φέρνει κάθε συσκευή στην κατάσταση που πρέπει: αποκλειστική για θέση, ακρόαση για ανάθεση, αλλιώς ελεύθερη.
    func apply() {
        var changed = false
        let rescue = Date() < rescueUntil
        for it in items {
            let want: IOOptionBits? = client == nil || rescue ? nil
                : seats[it.id] != nil ? IOOptionBits(kIOHIDOptionsTypeSeizeDevice)
                : learning ? IOOptionBits(kIOHIDOptionsTypeNone) : nil
            if it.open == want { continue }
            if let o = it.open {
                IOHIDDeviceRegisterInputValueCallback(it.ref, nil, nil)
                IOHIDDeviceUnscheduleFromRunLoop(it.ref, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
                IOHIDDeviceClose(it.ref, o); it.open = nil; changed = true
            }
            guard let w = want else { it.error = kIOReturnSuccess; continue }
            let r = IOHIDDeviceOpen(it.ref, w)
            if r != kIOReturnSuccess {
                if it.error != r { it.error = r; changed = true; log("άνοιγμα \(it.name): 0x\(String(UInt32(bitPattern: r), radix: 16))") }
                continue
            }
            it.open = w; it.error = kIOReturnSuccess; changed = true
            IOHIDDeviceRegisterInputValueCallback(it.ref, { c, _, sender, v in
                Unmanaged<InputDaemon>.fromOpaque(c!).takeUnretainedValue().value(v, sender)
            }, Unmanaged.passUnretained(self).toOpaque())
            IOHIDDeviceScheduleWithRunLoop(it.ref, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        }
        if changed { report() }
    }

    func value(_ v: IOHIDValue, _ sender: UnsafeMutableRawPointer?) {
        let el = IOHIDValueGetElement(v)
        let dev = IOHIDElementGetDevice(el)
        guard let it = items.first(where: { $0.ref == dev }) else { return }
        let page = IOHIDElementGetUsagePage(el), usage = IOHIDElementGetUsage(el)
        if IOHIDValueGetLength(v) > 4 { return }
        let n = Int32(clamping: IOHIDValueGetIntegerValue(v))
        if page == 7 && (usage < 4 || usage > 231) { return }
        if usage == 0xFFFF_FFFF { return }
        if learning {
            let press = (page == 7 || page == 9) && n != 0
            let move = page == 1 && (usage == 0x30 || usage == 0x31) && abs(n) > 3
            if press || (move && lastTouched != it.id) { lastTouched = it.id; client?.send(.touched, Data(it.id.utf8)) }
            return
        }
        guard it.open == IOOptionBits(kIOHIDOptionsTypeSeizeDevice), let seat = seats[it.id] else { return }
        guard page == 7 || page == 9 || page == 1 || page == 0x0C else { return }
        if page == 1 && !(usage == 0x30 || usage == 0x31 || usage == 0x38) { return }
        let t = IOHIDValueGetTimeStamp(v)
        if frameTime[seat] != t { flush(); frameTime[seat] = t }
        pending[seat, default: []].append((page, usage, n))
        if page == 7 {
            if n != 0 { held[seat, default: []].insert(usage) } else { held[seat]?.remove(usage) }
            // Ctrl + Alt + Shift + F12: όλες οι συσκευές γυρίζουν στο Mac για 2 λεπτά.
            if let h = held[seat], h.contains(0x45), !h.isDisjoint(with: [0xE0, 0xE4]), !h.isDisjoint(with: [0xE2, 0xE6]), !h.isDisjoint(with: [0xE1, 0xE5]) { rescue() }
        }
    }

    func flush() {
        for (s, ev) in pending where !ev.isEmpty {
            var d = Data([UInt8(s)]); d.append(inputFrame(Array(ev.prefix(500))))
            client?.send(.input, d)
        }
        pending.removeAll(keepingCapacity: true)
    }

    func releaseKeys(_ seat: Int) {
        held[seat] = []
        var d = Data([UInt8(seat)]); d.append(inputFrame([(0xFFFF, 1, 0)]))
        client?.send(.input, d)
    }

    func rescue() {
        log("διάσωση: οι συσκευές γυρίζουν στο Mac για 2 λεπτά")
        rescueUntil = Date().addingTimeInterval(120)
        flush(); Set(seats.values).forEach(releaseKeys)
        DispatchQueue.main.async { self.apply(); self.client?.send(.rescue) }
    }

    func setLeds(_ seat: Int, _ mask: UInt8) {
        for it in items where seats[it.id] == seat && it.keyboard && it.open != nil {
            let match = [kIOHIDElementUsagePageKey: kHIDPage_LEDs] as CFDictionary
            for el in (IOHIDDeviceCopyMatchingElements(it.ref, match, 0) as? [IOHIDElement]) ?? [] {
                let u = IOHIDElementGetUsage(el)
                guard u >= 1 && u <= 3 else { continue }
                let on = CFIndex((mask >> (u - 1)) & 1)
                let v = IOHIDValueCreateWithIntegerValue(nil, el, mach_absolute_time(), on)
                IOHIDDeviceSetValue(it.ref, el, v)
            }
        }
    }

    func report() {
        guard let c = client else { return }
        var by: [String: Device] = [:]
        for it in items where !it.id.hasPrefix("0000:0000:") || seats[it.id] != nil {
            var d = by[it.id] ?? Device(id: it.id, name: it.name, keyboard: false, mouse: false, seat: seats[it.id], held: true)
            d.keyboard = d.keyboard || it.keyboard; d.mouse = d.mouse || it.mouse
            d.held = d.held && it.open == IOOptionBits(kIOHIDOptionsTypeSeizeDevice)
            by[it.id] = d
        }
        let bad = items.first { $0.error != kIOReturnSuccess }
        let st = DaemonStatus(devices: by.values.filter { $0.keyboard || $0.mouse }.sorted { $0.id < $1.id }, permitted: permitted,
                              error: bad.map { "\($0.name): 0x\(String(UInt32(bitPattern: $0.error), radix: 16))" })
        if let j = try? JSONEncoder().encode(st) { c.send(.devices, j) }
    }

    // MARK: σύνδεση με την εφαρμογή

    func listen() {
        unlink(path)
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        let old = umask(0o177)
        guard unixAddress(path, { bind(s, $0, $1) }) == 0, Darwin.listen(s, 4) == 0 else { log("socket: \(String(cString: strerror(errno)))"); exit(1) }
        umask(old); chown(path, allowedUID, 0); chmod(path, 0o600)
        Thread.detachNewThread { [unowned self] in
            while true {
                let c = accept(s, nil, nil)
                if c < 0 { usleep(100_000); continue }
                guard self.trusted(c) else { log("απορρίφθηκε σύνδεση"); Darwin.close(c); continue }
                self.serve(Channel(c))
            }
        }
    }

    /// Μόνο ο χρήστης του Mac, και μόνο μέσα από την ίδια την εγκατεστημένη εφαρμογή.
    func trusted(_ c: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0, pid: pid_t = 0, n = socklen_t(MemoryLayout<pid_t>.size)
        guard getpeereid(c, &uid, &gid) == 0, uid == allowedUID else { return false }
        if !requireApp { return true }
        guard getsockopt(c, SOL_LOCAL, LOCAL_PEERPID, &pid, &n) == 0 else { return false }
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return false }
        return String(cString: buf) == Wire.appPath
    }

    func serve(_ ch: Channel) {
        DispatchQueue.main.sync { client?.shut(); client = ch; learning = false; report() }
        while let (k, d) = ch.next() {
            DispatchQueue.main.sync {
                switch k {
                case .assign:
                    guard let m = try? JSONDecoder().decode([String: Int].self, from: d) else { return }
                    Set(seats.values).forEach(releaseKeys)
                    seats = m; rescueUntil = .distantPast; apply(); report()
                case .learn:
                    learning = d.first == 1; lastTouched = ""
                    // Για την ανάθεση όλες οι συσκευές ανοίγουν για απλή ακρόαση.
                    apply(); report()
                case .leds:
                    let b = [UInt8](d); if b.count == 2 { setLeds(Int(b[0]), b[1]) }
                default: break
                }
            }
        }
        DispatchQueue.main.sync {
            if client === ch { client = nil; learning = false; held = [:]; pending = [:]; apply(); log("η εφαρμογή έκλεισε, οι συσκευές γύρισαν στο Mac") }
        }
        ch.close()
    }
}
