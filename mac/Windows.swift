// mac/Windows.swift
// Τα παράθυρα πλήρους οθόνης των θέσεων, ο περιορισμός του δείκτη και το κλείδωμα της θέσης 1.
import AppKit
import Carbon.HIToolbox
import OpenDirectory
import Virtualization

final class FullWindow: NSWindow {
    var keyable = false
    override var canBecomeKey: Bool { keyable }
    override var canBecomeMain: Bool { keyable }
    convenience init(_ s: NSScreen, level: NSWindow.Level) {
        self.init(contentRect: s.frame, styleMask: .borderless, backing: .buffered, defer: false)
        self.level = level; backgroundColor = .black; isOpaque = true; hasShadow = false; isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        animationBehavior = .none
        setFrame(s.frame, display: true)
    }
    override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { r }
}

@MainActor
final class SeatWindow {
    let window: FullWindow, view = VZVirtualMachineView(), screenUUID: String
    private let title = NSTextField(labelWithString: ""), text = NSTextField(labelWithString: "")
    private let box = NSStackView()
    var control = false { didSet { window.ignoresMouseEvents = !control; window.keyable = control; view.capturesSystemKeys = false
        if control { NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil); window.makeFirstResponder(view) } else { NSApp.deactivate() } } }

    init(screen: NSScreen) {
        screenUUID = screen.uuid
        window = FullWindow(screen, level: .screenSaver)
        let root = NSView(frame: NSRect(origin: .zero, size: screen.frame.size)); root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(srgbRed: 0.11, green: 0.15, blue: 0.21, alpha: 1).cgColor
        view.frame = root.bounds; view.autoresizingMask = [.width, .height]; view.automaticallyReconfiguresDisplay = false
        root.addSubview(view)
        title.font = .systemFont(ofSize: 34, weight: .semibold); title.textColor = .white
        text.font = .systemFont(ofSize: 17); text.textColor = NSColor(white: 1, alpha: 0.7); text.alignment = .center
        text.maximumNumberOfLines = 4; text.preferredMaxLayoutWidth = 700
        box.orientation = .vertical; box.spacing = 14; box.addArrangedSubview(title); box.addArrangedSubview(text)
        box.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(box)
        NSLayoutConstraint.activate([box.centerXAnchor.constraint(equalTo: root.centerXAnchor), box.centerYAnchor.constraint(equalTo: root.centerYAnchor)])
        window.contentView = root; window.ignoresMouseEvents = true
        window.orderFrontRegardless()
    }

    func show(name: String, state: SeatVM.State, vm: VZVirtualMachine?, note: String?) {
        if view.virtualMachine !== vm { view.virtualMachine = vm }
        title.stringValue = name
        let running = vm != nil && (state == .running || state == .stopping)
        view.isHidden = !running; box.isHidden = running
        switch state {
        case .off: text.stringValue = note ?? "Πατήστε ένα πλήκτρο για να ανοίξει ο υπολογιστής."
        case .starting: text.stringValue = "Ανοίγει…"
        case .failed(let e): text.stringValue = "Δεν άνοιξε: \(e)\nΠατήστε ένα πλήκτρο για νέα προσπάθεια."
        default: text.stringValue = ""
        }
    }
    func close() { view.virtualMachine = nil; window.orderOut(nil); window.close() }
}

/// Κρατά τον δείκτη της θέσης 1 στην κύρια οθόνη.
@MainActor
final class CursorGuard {
    var enabled = true
    private var monitors: [Any] = [], timer: Timer?
    func start() {
        let types: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: types, handler: { [weak self] _ in MainActor.assumeIsolated { self?.check() } }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: types, handler: { [weak self] e in MainActor.assumeIsolated { self?.check() }; return e }) { monitors.append(m) }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        RunLoop.main.add(t, forMode: .common); timer = t
    }
    static func clamp(_ p: CGPoint, _ b: CGRect) -> CGPoint { CGPoint(x: min(max(p.x, b.minX), b.maxX - 1), y: min(max(p.y, b.minY), b.maxY - 1)) }
    func check() {
        guard enabled, NSScreen.screens.count > 1, let p = CGEvent(source: nil)?.location else { return }
        let b = CGDisplayBounds(CGMainDisplayID()), q = Self.clamp(p, b)
        if abs(p.x - q.x) >= 1 || abs(p.y - q.y) >= 1 { CGWarpMouseCursorPosition(q); CGAssociateMouseAndMouseCursorPosition(1) }
    }
}

enum Displays {
    /// Βάζει τις οθόνες των θέσεων διαγώνια, ώστε να αγγίζουν την κύρια μόνο στη γωνία.
    static func arrange(_ seats: [CGDirectDisplayID]) -> CGError {
        let m = CGDisplayBounds(CGMainDisplayID())
        var c: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&c) == .success else { return .failure }
        for (i, d) in seats.enumerated() where d != CGMainDisplayID() {
            let b = CGDisplayBounds(d)
            CGConfigureDisplayOrigin(c, d, i % 2 == 0 ? Int32(m.maxX) : Int32(m.minX - b.width), Int32(m.minY - b.height))
        }
        return CGCompleteDisplayConfiguration(c, .permanently)
    }
}

/// Κλείδωμα μόνο της θέσης 1. Το κλείδωμα του macOS καλύπτει όλες τις οθόνες και θα σταματούσε και τις άλλες δύο.
@MainActor
final class SeatOneLock: NSObject, NSTextFieldDelegate {
    private(set) var locked = false
    private var window: FullWindow?, field: NSSecureTextField?, info: NSTextField?, tries = 0, timer: Timer?
    private var oldOptions: NSApplication.PresentationOptions = []
    var onChange: (() -> Void)?

    func lock() {
        guard !locked, let s = NSScreen.screens.first(where: { $0.isMain }) else { return }
        locked = true; tries = 0
        let w = FullWindow(s, level: NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))); w.keyable = true
        w.backgroundColor = NSColor(srgbRed: 0.11, green: 0.15, blue: 0.21, alpha: 1)
        let name = NSTextField(labelWithString: NSFullUserName()); name.font = .systemFont(ofSize: 30, weight: .semibold); name.textColor = .white
        let f = NSSecureTextField(); f.placeholderString = "Κωδικός του Mac"; f.font = .systemFont(ofSize: 17); f.target = self; f.action = #selector(tryUnlock)
        f.widthAnchor.constraint(equalToConstant: 280).isActive = true
        let i = NSTextField(labelWithString: "Γράψτε τον κωδικό και πατήστε Enter."); i.textColor = NSColor(white: 1, alpha: 0.7); i.font = .systemFont(ofSize: 14)
        let st = NSStackView(views: [name, f, i]); st.orientation = .vertical; st.spacing = 16; st.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView(frame: NSRect(origin: .zero, size: s.frame.size)); root.addSubview(st)
        NSLayoutConstraint.activate([st.centerXAnchor.constraint(equalTo: root.centerXAnchor), st.centerYAnchor.constraint(equalTo: root.centerYAnchor)])
        w.contentView = root; window = w; field = f; info = i
        oldOptions = NSApp.presentationOptions
        front()
        NSApp.presentationOptions = [.hideDock, .hideMenuBar, .disableProcessSwitching, .disableForceQuit, .disableSessionTermination, .disableHideApplication, .disableAppleMenu]
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.front() } }
        RunLoop.main.add(t, forMode: .common); timer = t
        onChange?()
    }
    private func front() {
        guard locked, let w = window else { return }
        if let s = NSScreen.screens.first(where: { $0.isMain }), w.frame != s.frame { w.setFrame(s.frame, display: true) }
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        if !w.isKeyWindow { w.makeKeyAndOrderFront(nil); w.makeFirstResponder(field) }
    }
    nonisolated static func verify(user: String, password: String) -> Bool {
        guard !password.isEmpty, let node = try? ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeLocalNodes)),
              let rec = try? node.record(withRecordType: kODRecordTypeUsers, name: user, attributes: nil) else { return false }
        do { try rec.verifyPassword(password); return true } catch { return false }
    }
    @objc private func tryUnlock() {
        guard let f = field, f.isEnabled, !f.stringValue.isEmpty else { return }
        let p = f.stringValue; f.stringValue = ""; f.isEnabled = false; info?.stringValue = "Έλεγχος…"
        Task.detached {
            let ok = Self.verify(user: NSUserName(), password: p)
            await MainActor.run {
                if ok { self.unlock(); return }
                self.tries += 1
                let wait = self.tries >= 5 ? 30.0 : 0.6
                self.info?.stringValue = wait > 1 ? "Πολλές λάθος προσπάθειες. Περιμένετε 30 δευτερόλεπτα." : "Λάθος κωδικός. Δοκιμάστε ξανά."
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { f.isEnabled = true; self.window?.makeFirstResponder(f) }
            }
        }
    }
    func unlock() {
        guard locked else { return }
        locked = false; timer?.invalidate(); timer = nil
        NSApp.presentationOptions = oldOptions
        window?.orderOut(nil); window?.close(); window = nil; field = nil; info = nil
        onChange?()
    }

    /// Το Ctrl+Cmd+Q θα κλείδωνε όλες τις οθόνες. Το παίρνει η εφαρμογή και κλειδώνει μόνο τη θέση 1.
    static var hotKey: EventHotKeyRef?
    static func captureLockShortcut(_ action: @escaping () -> Void) -> Bool {
        handler = action
        var t = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in DispatchQueue.main.async { SeatOneLock.handler?() }; return noErr }, 1, &t, nil, nil)
        return RegisterEventHotKey(UInt32(kVK_ANSI_Q), UInt32(controlKey | cmdKey), EventHotKeyID(signature: 0x47444B31, id: 1), GetApplicationEventTarget(), 0, &hotKey) == noErr
    }
    static var handler: (() -> Void)?
}
