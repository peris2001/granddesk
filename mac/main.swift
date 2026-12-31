// mac/main.swift
import AppKit
import IOKit.hid
import IOKit.hidsystem

setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn") }
switch args.first {
case "daemon":
    // Εκκινείται από το launchd ως root: daemon <uid>
    guard geteuid() == 0, args.count >= 2, let uid = UInt32(args[1]) else { log("daemon <uid>, ως root"); exit(1) }
    let test = args.contains("--test")
    InputDaemon(uid: uid, path: test ? "/var/run/granddesk-test.sock" : Wire.socketPath, requireApp: !test).run()
case "check-permission":
    exit(IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted ? 0 : 1)
case nil:
    let mine = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").filter { $0.processIdentifier != getpid() }
    if !mine.isEmpty { log("τρέχει ήδη"); exit(0) }
    signal(SIGPIPE, SIG_IGN)
    MainActor.assumeIsolated {
        let app = NSApplication.shared, d = AppDelegate()
        app.setActivationPolicy(.accessory); app.delegate = d
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main); signal(SIGTERM, SIG_IGN)
        term.setEventHandler { AppDelegate.quit() }; term.resume()
        withExtendedLifetime((d, term)) { app.run() }
    }
default:
    ControlClient.run(args)
}
