// mac/Setup.swift
// Το παράθυρο ρυθμίσεων.
import AppKit
import SwiftUI

struct SetupView: View {
    @ObservedObject var c = Center.shared
    @State private var tab = 2
    var body: some View {
        VStack(spacing: 8) {
            Picker("", selection: $tab) {
                Text("Θέση 2").tag(2); Text("Θέση 3").tag(3); Text("Πληκτρολόγια και ποντίκια").tag(4); Text("Γενικά").tag(5)
            }.pickerStyle(.segmented).labelsHidden()
            switch tab {
            case 2: SeatTab(id: 2).id(2)
            case 3: SeatTab(id: 3).id(3)
            case 4: DeviceTab()
            default: GeneralTab()
            }
        }
        .padding(16).frame(width: 660, height: 600)
        .onReceive(NotificationCenter.default.publisher(for: .init("granddesk.tab"))) { if let t = $0.object as? Int { tab = t } }
        .onChange(of: tab) { _, t in if t != 4 && c.learnSeat != nil { c.learn(nil) } }
    }
}

struct SeatTab: View {
    let id: Int
    @ObservedObject var c = Center.shared
    @State private var name = ""
    @State private var user = ""
    @State private var p1 = ""
    @State private var p2 = ""
    @State private var note = ""
    init(id: Int) { self.id = id }
    var seat: SeatConfig { c.seat(id)! }
    var body: some View {
        Form {
            Section("Χρήστης") {
                TextField("Όνομα", text: $name)
                TextField("Όνομα σύνδεσης (λατινικά, πεζά)", text: $user).disabled(seat.ready)
                SecureField(seat.ready ? "Νέος κωδικός (κενό = χωρίς αλλαγή)" : "Κωδικός", text: $p1, prompt: Text("8 χαρακτήρες ή περισσότεροι"))
                SecureField("Ξανά ο κωδικός", text: $p2)
                HStack { Button(seat.ready ? "Αποθήκευση" : "Δημιουργία θέσης") { save() }.keyboardShortcut(.defaultAction); Text(note).foregroundStyle(.secondary) }
            }
            Section("Οθόνη") {
                Picker("Οθόνη", selection: Binding(get: { seat.display ?? "" }, set: { v in c.update(id) { $0.display = v }; c.layout() })) {
                    ForEach(NSScreen.screens.filter { !$0.isMain }, id: \.uuid) { s in Text(verbatim: "\(s.localizedName)  \(s.guestSize.0)x\(s.guestSize.1)").tag(s.uuid) }
                    if c.screen(id) == nil { Text("Δεν βρέθηκε").tag(seat.display ?? "") }
                }
                Button("Οι οθόνες των θέσεων 2 και 3 είναι ανάποδα") { c.swapDisplays() }
            }
            Section("Λειτουργία") {
                Toggle("Ήχος από τα ηχεία του Mac", isOn: Binding(get: { seat.sound }, set: { v in c.update(id) { $0.sound = v } }))
                LabeledContent("Κατάσταση", value: c.describe(id))
            }
            if !c.message.isEmpty { Text(c.message).foregroundStyle(.secondary) }
        }.formStyle(.grouped).onAppear { name = seat.name; user = seat.username }
    }
    func save() {
        note = ""
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { note = "Γράψτε όνομα."; return }
        guard user.range(of: "^[a-z][a-z0-9_-]{1,30}$", options: .regularExpression) != nil, user != "root" else { note = "Το όνομα σύνδεσης θέλει μικρά λατινικά."; return }
        if !p1.isEmpty || !seat.ready {
            guard p1.count >= 8 else { note = "Ο κωδικός θέλει τουλάχιστον 8 χαρακτήρες."; return }
            guard p1 == p2 else { note = "Οι κωδικοί δεν είναι ίδιοι."; return }
            c.passwords[id] = p1
        }
        c.update(id) { $0.name = n; $0.username = user }
        p1 = ""; p2 = ""; c.config.configured = true; c.config.save()
        if c.seats[id]?.state == .running { Task { await c.provision(id) }; note = "Στάλθηκε." }
        else if c.passwords[id] != nil { c.startSeat(id); note = "Ανοίγει ο υπολογιστής…" } else { note = "Αποθηκεύτηκε." }
        c.redraw()
    }
}

struct DeviceTab: View {
    @ObservedObject var c = Center.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !c.daemonUp { Label("Η υπηρεσία συσκευών δεν απαντά. Τρέξτε ξανά την εγκατάσταση.", systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            else if !c.permitted {
                Label("Χρειάζεται άδεια: Παρακολούθηση εισόδου.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Button("Άνοιγμα ρυθμίσεων άδειας") { AppDelegate.askInputPermission() }
            }
            Text("Πατήστε το κουμπί μιας θέσης, και μετά ένα πλήκτρο στο πληκτρολόγιό της και ένα κουμπί στο ποντίκι της.")
            HStack {
                ForEach([2, 3, 1], id: \.self) { s in
                    Button(c.learnSeat == s ? "Τέλος" : s == 1 ? "Επιστροφή στη θέση 1" : "Συσκευές θέσης \(s)") { c.learn(c.learnSeat == s ? nil : s) }
                        .tint(c.learnSeat == s ? .orange : .accentColor).buttonStyle(.borderedProminent)
                }
            }
            if let s = c.learnSeat { Text("Περιμένω: πατήστε στις συσκευές της θέσης \(s).").bold() }
            if !c.message.isEmpty { Text(c.message).foregroundStyle(.secondary) }
            List(c.devices, id: \.id) { d in
                HStack {
                    Image(systemName: d.keyboard ? "keyboard" : "computermouse")
                    Text(d.name); Spacer()
                    if d.seat != nil && !d.held { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
                    Picker("", selection: Binding(get: { d.seat ?? 1 }, set: { c.message = c.assign(d.id, to: $0 == 1 ? nil : $0) })) {
                        Text("Θέση 1 (Mac)").tag(1); Text("Θέση 2").tag(2); Text("Θέση 3").tag(3)
                    }.frame(width: 150).labelsHidden()
                }
            }
            if let e = c.daemonError { Text("Σφάλμα συσκευής: \(e)").font(.caption).foregroundStyle(.secondary) }
            Text("Κάθε συσκευή θυμάται τη θύρα USB της. Αν αλλάξει θύρα, ορίστε την ξανά.\nCtrl+Alt+Shift+F12 σε θέση 2 ή 3: οι συσκευές γυρίζουν στο Mac για 2 λεπτά.").font(.caption).foregroundStyle(.secondary)
        }.padding(8)
    }
}

struct GeneralTab: View {
    @ObservedObject var c = Center.shared
    @State private var url = ""
    @State private var title = ""
    @State private var note = ""
    var body: some View {
        Form {
            Section("Αρχική σελίδα στις θέσεις 2 και 3") {
                TextField("Διεύθυνση", text: $url); TextField("Τίτλος συντόμευσης", text: $title)
                HStack {
                    Button("Αποθήκευση") {
                        guard let u = URL(string: url), ["http", "https"].contains(u.scheme), u.host != nil else { note = "Η διεύθυνση ξεκινά με https://"; return }
                        c.config.homeURL = url; c.config.homeTitle = title.isEmpty ? "Αρχική σελίδα" : title; c.config.save(); note = "Αποθηκεύτηκε."
                        Task { for s in c.seats.values where s.state == .running {
                            let q = c.seat(s.id)!
                            _ = try? await s.call("setup", ["username": q.username, "fullname": q.name, "uid": Int(getuid()), "hostname": "thesi\(s.id)", "home_url": url, "home_title": c.config.homeTitle]) } }
                    }
                    Text(note).foregroundStyle(.secondary)
                }
            }
            Section("Θέση 1") {
                Picker("Αυτόματο κλείδωμα", selection: Binding(get: { c.config.lockMinutes }, set: { c.config.lockMinutes = $0; c.config.save() })) {
                    Text("Ποτέ").tag(0); Text("5 λεπτά").tag(5); Text("10 λεπτά").tag(10); Text("20 λεπτά").tag(20)
                }
                Text("Το Ctrl+Cmd+Q κλειδώνει μόνο τη θέση 1. Οι άλλες δύο συνεχίζουν κανονικά.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Σύστημα") {
                Toggle("Οι θέσεις ανοίγουν μόνες τους με το Mac", isOn: Binding(get: { c.config.autostart }, set: { c.config.autostart = $0; c.config.save() }))
                Button("Τακτοποίηση οθονών, ώστε ο δείκτης να μένει στη θέση 1") {
                    let ids = [2, 3].compactMap { c.screen($0)?.displayID }
                    c.message = Displays.arrange(ids) == .success ? "Έγινε." : "Δεν έγινε η τακτοποίηση."
                }
                LabeledContent("Μνήμη", value: c.memoryLine)
            }
        }.formStyle(.grouped).onAppear { url = c.config.homeURL; title = c.config.homeTitle }
    }
}

extension Center {
    func describe(_ id: Int) -> String {
        guard let v = seats[id] else { return "" }
        let gb = { (mb: Int) in String(format: "%.1f GB", Double(mb) / 1024).replacingOccurrences(of: ".", with: ",") }
        switch v.state {
        case .off: return "κλειστή, δεν κρατά μνήμη"
        case .starting: return "ανοίγει"
        case .running:
            let u = ((v.stats["total"] as? NSNumber)?.intValue ?? 0) - ((v.stats["available"] as? NSNumber)?.intValue ?? 0)
            return "ανοιχτή, χρησιμοποιεί \(gb(u)) από \(gb(v.targetMB))"
        case .stopping: return "κλείνει"
        case .failed(let e): return "σφάλμα: \(e)"
        }
    }
    var memoryLine: String { "Mac \(host.macUsed / 1024) GB,  θέση 2 \(seats[2]!.targetMB / 1024) GB,  θέση 3 \(seats[3]!.targetMB / 1024) GB" }
}
