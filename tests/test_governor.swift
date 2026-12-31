// tests/test_governor.swift
// Έλεγχοι στο μοίρασμα της μνήμης: swiftc mac/Governor.swift tests/test_governor.swift -o /tmp/g && /tmp/g
import Foundation
@main struct T {
    static var bad = 0
    static func ck(_ n: String, _ ok: Bool, _ i: Any = "") { print(ok ? "OK  " : "FAIL", n, ok ? "" : "-> \(i)"); if !ok { bad += 1 } }
    /// Απλή προσομοίωση: κάθε θέση έχει σταθερή ανάγκη, το σύστημα επαναλαμβάνεται ώσπου να ισορροπήσει.
    static func settle(_ used: [Int: Int], idle: Set<Int> = [], mac: Int, pressure: Int = 1, steps: Int = 60, from: [Int: Int] = [:]) -> [Int: Int] {
        let cap = Governor.ceiling(physical: 16384); var t = Dictionary(uniqueKeysWithValues: used.keys.map { ($0, from[$0] ?? cap) })
        for _ in 0..<steps {
            let l = used.map { id, u in let tot = t[id]!; return SeatLoad(id: id, total: tot, available: max(0, tot - u), swap: max(0, u - tot), psi: u > tot ? 20 : 0, idle: idle.contains(id), target: tot) }.sorted { $0.id < $1.id }
            t.merge(Governor.plan(l, host: HostLoad(physical: 16384, macUsed: mac, pressure: pressure))) { $1 }
        }
        return t
    }
    static func main() {
        let two = settle([2: 1500, 3: 1500], mac: 5000), one = settle([2: 1500], mac: 5000)
        ck("ίδια δουλειά, ίδια μνήμη", abs(two[2]! - two[3]!) < 200, two)
        ck("οι δύο θέσεις χωρούν δίπλα στο Mac", two[2]! + two[3]! <= 16384 - 5000 - 1536, two)
        ck("κλειστή η θέση 3: η θέση 2 παίρνει περισσότερη", one[2]! > two[2]! + 500, (one, two))
        let heavy = settle([2: 5000, 3: 1200], mac: 5000)
        ck("η βαριά δουλειά παίρνει περισσότερη", heavy[2]! >= 6000 && heavy[2]! > heavy[3]! * 2, heavy)
        ck("η ελαφριά έχει πάντα περιθώριο", heavy[3]! >= 1200 + 256, heavy)
        let idle = settle([2: 4000, 3: 1200], idle: [3], mac: 5000)
        ck("θέση που κανείς δεν χρησιμοποιεί δίνει τη μνήμη της", idle[3]! < 2200 && idle[2]! > heavy[3]!, idle)
        let tight = settle([2: 7000, 3: 7000], mac: 7000)
        ck("στριμωγμένα: δεν ξεπερνούν το διαθέσιμο", tight[2]! + tight[3]! <= 14600, tight)
        ck("στριμωγμένα: όχι κάτω από το ελάχιστο", tight.values.allSatisfy { $0 >= Governor.floorMB }, tight)
        let press = settle([2: 1500, 3: 1500], mac: 6000, pressure: 4)
        ck("πίεση στο Mac: οι θέσεις κάνουν χώρο", press[2]! + press[3]! < two[2]! + two[3]!, press)
        ck("ποτέ πάνω από το όριο", settle([2: 20000], mac: 2000)[2]! <= Governor.ceiling(physical: 16384))
        ck("καμία θέση ανοιχτή", Governor.plan([], host: HostLoad(physical: 16384, macUsed: 4000, pressure: 1)).isEmpty)
        let grow = Governor.plan([SeatLoad(id: 2, total: 2048, available: 100, swap: 300, psi: 12, idle: false, target: 2048)], host: HostLoad(physical: 16384, macUsed: 5000, pressure: 1))
        ck("αύξηση αμέσως, χωρίς βήματα", grow[2]! > 4000, grow)
        let shrink = Governor.plan([SeatLoad(id: 2, total: 9000, available: 8000, swap: 0, psi: 0, idle: true, target: 9000)], host: HostLoad(physical: 16384, macUsed: 5000, pressure: 1))
        ck("μείωση σταδιακά", shrink[2]! == 9000 - 512, shrink)
        for m in [8192, 16384, 24576, 32768] { let c = Governor.ceiling(physical: m); ck("όριο για \(m / 1024) GB", c >= 3072 && c < m, c) }
        exit(bad == 0 ? 0 : 1)
    }
}
