// mac/Governor.swift
// Μοίρασμα της μνήμης. Καθαρές συναρτήσεις χωρίς εξάρτηση από το macOS, ώστε να ελέγχονται με δοκιμές.
import Foundation

struct SeatLoad {
    var id: Int
    var total: Int        // MB που βλέπει τώρα το Linux
    var available: Int    // MB διαθέσιμα μέσα στο Linux
    var swap: Int         // MB στη συμπιεσμένη μνήμη
    var psi: Double       // αναμονή για μνήμη τα τελευταία 10 δευτερόλεπτα (%)
    var idle: Bool        // κανείς δεν δουλεύει στη θέση
    var target: Int       // MB που της έχουν δοθεί τώρα
    var used: Int { max(0, total - available) }
}

struct HostLoad {
    var physical: Int     // MB
    var macUsed: Int      // MB που χρησιμοποιεί το ίδιο το Mac, χωρίς τις θέσεις
    var pressure: Int     // 1 κανονική, 2 προειδοποίηση, 4 κρίσιμη
}

enum Governor {
    static let floorMB = 1792          // κάτω από αυτό το Linux δυσκολεύεται
    static let macMinimum = 4096
    static let macHeadroom = 1536

    static func ceiling(physical: Int) -> Int { max(3072, physical * 5 / 8) }

    static func pool(_ h: HostLoad, seats: Int) -> Int {
        let guardMB = h.pressure >= 4 ? 2048 : h.pressure >= 2 ? 1024 : 0
        let mac = max(macMinimum, h.macUsed + macHeadroom + guardMB)
        return max(floorMB * seats, h.physical - mac)
    }

    /// Πόση μνήμη χρειάζεται πραγματικά η θέση με όσα έχει ανοιχτά.
    static func need(_ s: SeatLoad, ceiling: Int) -> Int {
        var head = max(s.idle ? 384 : 896, s.used / (s.idle ? 8 : 4))
        if s.psi > 5 || s.swap > 512 { head += 1024 }
        return min(ceiling, max(floorMB, s.used + min(s.swap, 2048) / 2 + head))
    }

    /// Νέοι στόχοι ανά θέση. Μια κλειστή θέση δεν βρίσκεται στη λίστα, άρα η μνήμη της μοιράζεται στις υπόλοιπες.
    static func plan(_ seats: [SeatLoad], host: HostLoad) -> [Int: Int] {
        guard !seats.isEmpty else { return [:] }
        let cap = ceiling(physical: host.physical), have = pool(host, seats: seats.count)
        let needs = seats.map { need($0, ceiling: cap) }
        let sum = needs.reduce(0, +)
        var want = needs
        if sum <= have {
            // Το περίσσευμα χωρίζεται στις θέσεις που δουλεύουν, με ένα μερίδιο να μένει στο Mac.
            let active = seats.indices.filter { !seats[$0].idle }
            if host.pressure < 2, !active.isEmpty {
                let share = (have - sum) / (active.count + 1)
                for i in active { want[i] = min(cap, needs[i] + share) }
            }
        } else {
            let extra = max(0, have - floorMB * seats.count), over = max(1, sum - floorMB * seats.count)
            want = needs.map { floorMB + ($0 - floorMB) * extra / over }
        }
        let tight = sum > have || host.pressure >= 2
        var out: [Int: Int] = [:]
        for (i, s) in seats.enumerated() {
            var t = want[i]
            if t < s.target {                                   // η μείωση γίνεται σταδιακά
                t = max(t, s.target - (tight ? 1536 : 512))
                t = max(t, min(s.target, max(floorMB, s.used + 256)))
            } else if t - s.target < 128 { t = s.target }       // μικρές αλλαγές αγνοούνται
            out[s.id] = min(cap, max(floorMB, t))
        }
        return out
    }
}
