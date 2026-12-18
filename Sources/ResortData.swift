import Foundation
import CoreLocation

// Oficjalna numeracja wyciągów i tras – Skiarea Campiglio Dolomiti di Brenta
// (Folgarida–Marilleva, Madonna di Campiglio, Pinzolo), przepisana z planu ośrodka.
// Służy do podpisywania obiektów z OpenStreetMap numerami zgodnymi z planem.

struct OfficialLift {
    let num: String
    let name: String
    let length: Int      // m
    let drop: Int        // m
    let tokens: [String]
}

struct OfficialPiste {
    let num: String      // "70" albo litera dla "piste cult" (A–F)
    let name: String
    let color: Character // b = niebieska (łatwa), r = czerwona, k = czarna, o = snowpark
    let length: Int      // m
    let tokens: [String]
}

enum Resort {
    // MARK: dopasowanie nazw
    private static let stop: Set<String> = [
        "pista", "seggiovia", "cabinovia", "telecabina", "funivia", "skilift", "sciovia",
        "telemix", "ovovia", "express", "di", "del", "della", "dei", "da", "dal", "d", "la", "il", "lo"
    ]

    static func key(_ s: String) -> [String] {
        let f = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        let cleaned = String(f.map { $0.isLetter || $0.isNumber ? $0 : " " })
        return cleaned.split(separator: " ").map(String.init).filter { !stop.contains($0) }
    }

    private static func pick<T>(_ name: String, _ table: [T], tokens: (T) -> [String],
                                num: (T) -> String, ref: String?,
                                length: (T) -> Int, geom: Double) -> T? {
        let k = key(name)
        var variants = [k]
        if k.count > 1, let f = k.first, f.allSatisfy({ $0.isNumber }) { variants.append(Array(k.dropFirst())) }

        // 1) dokładna zgodność nazw; przy kilku kandydatach decyduje długość geometrii
        for v in variants where !v.isEmpty {
            let exact = table.filter { tokens($0) == v }
            // ta sama nazwa w różnych częściach ośrodka (np. "Belvedere" = trasa 3 w Folgaridzie i 55 w Campiglio):
            // gdy OpenStreetMap podaje numer trasy (ref), on rozstrzyga; długość geometrii bywa myląca,
            // bo jedna trasa jest w OSM podzielona na kilka odcinków
            if exact.count > 1, let r = ref?.trimmingCharacters(in: .whitespaces), !r.isEmpty,
               let byRef = exact.first(where: { num($0) == r }) {
                return byRef
            }
            if let best = exact.min(by: { abs(Double(length($0)) - geom) < abs(Double(length($1)) - geom) }) {
                return best
            }
        }
        // 2) nazwa z OSM zawiera pełną nazwę oficjalną (tylko gdy wynik jest jednoznaczny)
        for v in variants where !v.isEmpty {
            let sub = table.filter { t in
                let tk = tokens(t)
                return !tk.isEmpty && tk.joined(separator: " ").count >= 5 && tk.allSatisfy { v.contains($0) }
            }
            if let best = sub.max(by: { tokens($0).count < tokens($1).count }),
               sub.filter({ tokens($0).count == tokens(best).count }).count == 1 {
                return best
            }
        }
        return nil
    }

    static func pathLength(_ c: [Coord]) -> Double {
        var d = 0.0
        for i in 1..<max(1, c.count) {
            d += CLLocation(latitude: c[i - 1].lat, longitude: c[i - 1].lon)
                .distance(from: CLLocation(latitude: c[i].lat, longitude: c[i].lon))
        }
        return d
    }

    private static var liftCache: [Int: OfficialLift] = [:]
    private static var liftMiss: Set<Int> = []
    private static var pisteCache: [Int: OfficialPiste] = [:]
    private static var pisteMiss: Set<Int> = []

    // MARK: rozstrzyganie nazw występujących w tabeli więcej niż raz (np. "Belvedere" = trasa 3 i 55)
    // Gdy OpenStreetMap nie podaje numeru trasy, bierzemy ten numer oficjalny, który jest najbliższy
    // numerom jednoznacznie rozpoznanych tras i wyciągów leżących obok (Folgarida 1–40, Campiglio 45–99, Pinzolo 100+).
    private static var pisteOverride: [Int: OfficialPiste] = [:]
    private static var liftOverride: [Int: OfficialLift] = [:]

    private static func centroid(_ c: [Coord]) -> Coord {
        guard !c.isEmpty else { return Coord(lat: 0, lon: 0) }
        let lat = c.reduce(0.0) { $0 + $1.lat } / Double(c.count)
        let lon = c.reduce(0.0) { $0 + $1.lon } / Double(c.count)
        return Coord(lat: lat, lon: lon)
    }

    private static func approxDist(_ a: Coord, _ b: Coord) -> Double {
        let dy = (a.lat - b.lat) * 110_540
        let dx = (a.lon - b.lon) * cos(a.lat * .pi / 180) * 111_320
        return (dx * dx + dy * dy).squareRoot()
    }

    private static func resolve<T>(_ items: [(id: Int, name: String, ref: String?, coords: [Coord])],
                                   table: [T], tokens: @escaping (T) -> [String],
                                   num: @escaping (T) -> String) -> [Int: T] {
        var anchors: [(c: Coord, n: Int)] = []
        var ambiguous: [(id: Int, ref: String?, c: Coord, cands: [T])] = []
        for it in items {
            let k = key(it.name)
            if k.isEmpty { continue }
            let cands = table.filter { tokens($0) == k }
            let c = centroid(it.coords)
            if cands.count == 1, let n = Int(num(cands[0])) {
                anchors.append((c: c, n: n))
            } else if cands.count > 1 {
                ambiguous.append((id: it.id, ref: it.ref, c: c, cands: cands))
            }
        }
        var out: [Int: T] = [:]
        for a in ambiguous {
            if let r = a.ref?.trimmingCharacters(in: .whitespaces), !r.isEmpty,
               let byRef = a.cands.first(where: { num($0) == r }) {
                out[a.id] = byRef
                continue
            }
            let near = Array(anchors.sorted { approxDist($0.c, a.c) < approxDist($1.c, a.c) }.prefix(5))
            if near.isEmpty { continue }
            let score: (T) -> Double = { t in
                guard let n = Int(num(t)) else { return Double.infinity }
                return near.reduce(0.0) { $0 + abs(Double(n - $1.n)) }
            }
            if let best = a.cands.min(by: { score($0) < score($1) }) { out[a.id] = best }
        }
        return out
    }

    /// Wywoływane po każdym załadowaniu danych z OpenStreetMap.
    static func resolveAmbiguous(pistes ps: [Piste], lifts ls: [Lift]) {
        pisteOverride = resolve(ps.map { (id: $0.id, name: $0.name, ref: $0.ref, coords: $0.coords) },
                                table: pistes, tokens: { $0.tokens }, num: { $0.num })
        liftOverride = resolve(ls.map { (id: $0.id, name: $0.name, ref: $0.ref, coords: $0.coords) },
                               table: lifts, tokens: { $0.tokens }, num: { $0.num })
        pisteCache = [:]; pisteMiss = []
        liftCache = [:]; liftMiss = []
    }

    static func lift(id: Int, name: String, ref: String? = nil, coords: [Coord]) -> OfficialLift? {
        if let o = liftOverride[id] { return o }
        if let c = liftCache[id] { return c }
        if liftMiss.contains(id) { return nil }
        if let m = pick(name, lifts, tokens: { $0.tokens }, num: { $0.num }, ref: ref,
                        length: { $0.length }, geom: pathLength(coords)) {
            liftCache[id] = m; return m
        }
        liftMiss.insert(id); return nil
    }

    static func piste(id: Int, name: String, ref: String? = nil, coords: [Coord]) -> OfficialPiste? {
        if let o = pisteOverride[id] { return o }
        if let c = pisteCache[id] { return c }
        if pisteMiss.contains(id) { return nil }
        if let m = pick(name, pistes, tokens: { $0.tokens }, num: { $0.num }, ref: ref,
                        length: { $0.length }, geom: pathLength(coords)) {
            pisteCache[id] = m; return m
        }
        pisteMiss.insert(id); return nil
    }

    // MARK: wyciągi (numer, nazwa, długość m, przewyższenie m)
    private static let liftRows: [(String, String, Int, Int)] = [
        // Folgarida – Marilleva
        ("1", "Folgarida", 1608, 554), ("2", "Belvedere", 1555, 495), ("3", "Spolverino", 1200, 244),
        ("4", "Brenzi", 767, 235), ("5", "Vigo", 843, 204), ("6", "Malghette", 1231, 387),
        ("7", "Orso Bruno", 1473, 318), ("8", "Bamby", 357, 27), ("9", "Malghet Aut 1", 305, 51),
        ("10", "Malghet Aut 2", 305, 51), ("12", "Marilleva 900", 1510, 544), ("13", "Ometto", 1523, 274),
        ("14", "Albarè", 269, 82), ("15", "Biancaneve", 341, 61), ("16", "Marilleva", 1333, 444),
        ("18", "Doss della Pesa", 1199, 360), ("19", "Doss della Pesa", 368, 87), ("20", "Panciana", 1937, 438),
        ("21", "Sghirlat", 472, 86), ("22", "Mastellina", 908, 197), ("23", "Bassetta", 543, 130),
        ("24", "Ottava", 352, 99), ("25", "Daolasa 1", 1852, 562), ("26", "Daolasa 2", 2557, 667),
        // Madonna di Campiglio
        ("31", "Pradalago Express", 1845, 566), ("32", "Fortini Express", 2432, 456), ("33", "Larici", 437, 78),
        ("34", "Zeledria Express", 970, 155), ("35", "Genziana Express", 1570, 384), ("37", "Spinale Express", 1665, 589),
        ("38", "Spinale 2", 1057, 367), ("39", "Nube d'Argento", 875, 151), ("40", "Nube d'Oro Express", 1413, 336),
        ("41", "Boch Express", 635, 113), ("42", "Carlo Magno", 304, 25), ("45", "Grostè 1 Express", 3325, 434),
        ("46", "Grostè 2 Express", 2273, 360), ("47", "Grostè Express", 1361, 258), ("48", "Rododendro Express", 2307, 384),
        ("49", "Vagliana", 786, 185), ("55", "5 Laghi Express", 2006, 542), ("56", "Miramonti", 465, 183),
        ("57", "Patascoss Express", 1780, 450), ("58", "Pancugolo", 447, 212),
        // Pinzolo
        ("60", "Tulot - Malga Cioca", 2453, 877), ("61", "Pinzolo - Prà Rodont", 1755, 717),
        ("62", "Prà Rodont - Doss del Sabion", 1634, 591), ("63", "Fiocco di Neve", 123, 15),
        ("64", "Fossadei - Malga Cioca", 913, 274), ("65", "Malga Cioca - Zapel", 1041, 397),
        ("66", "Grual - Zapel", 365, 79), ("67", "Malga Grual - Doss del Sabion", 1312, 317),
        ("68", "Grual - Monte Grual", 360, 75), ("69", "Puza dai Fò - Monte Grual", 1365, 303),
        ("70", "Pinzolo - Campiglio Express I", 1223, 524), ("71", "Pinzolo - Campiglio Express II", 2353, 372),
        ("72", "Pinzolo - Campiglio Express III", 1151, 241), ("73", "Biancaneve", 87, 10)
    ]

    // MARK: trasy (numer, nazwa, kolor b/r/k/o, długość m)
    private static let pisteRows: [(String, String, Character, Int)] = [
        // Folgarida – Marilleva
        ("1", "Nera Folgarida", "k", 1850), ("2", "Azzurra", "b", 3000), ("3", "Belvedere", "b", 3000),
        ("4", "Spolverino", "r", 1600), ("5", "Provetti", "k", 1300), ("6", "Malghetto", "b", 1800),
        ("7", "Panoramica", "b", 1500), ("8", "Brenzi", "r", 1200), ("9", "Delle Rocce", "b", 1500),
        ("10", "Malghette", "r", 2000), ("11", "Orso Bruno", "b", 2200), ("12", "Busa del Vigo", "r", 1400),
        ("13", "Skiweg Brenzi", "b", 170), ("14", "Malghet Aut 1", "b", 350), ("15", "Malghet Aut 2", "b", 350),("16", "Mastellina", "b", 1100),
        ("18", "Skiweg Malghet Aut", "b", 1800), ("20", "Doss della Pesa", "r", 1700),
        ("21", "Doss della Pesa Facile", "b", 500), ("22", "Sghirlat", "b", 700), ("23", "Panciana", "r", 2500),
        ("24", "Skiweg Panciana", "b", 500), ("25", "Orti", "k", 700), ("26", "Nera Marilleva", "k", 1800),
        ("27", "Biancaneve", "b", 320), ("28", "Skiweg Albarè", "b", 600), ("29", "Ometto 1", "b", 1020),
        ("30", "Ometto 2", "b", 992), ("31", "Campo Primi Passi", "b", 220), ("32", "Mastellissima", "r", 3100),
        ("33", "Stadio Slalom Ill.", "k", 400), ("34", "Bamby", "b", 400), ("35", "Skiweg Orti", "k", 1100),
        ("36", "Skiweg Mastellissima", "r", 2650), ("37", "Little Grizzly", "k", 810),
        ("38", "Snowpark Marilleva", "o", 200), ("39", "Skiweg Malghetto", "r", 305), ("40", "Funpark Marilleva", "o", 200),
        ("A", "Doss della Pesa-Orti 1400m", "k", 3200), ("B", "M. Vigo-Marilleva 1400m", "r", 4800),
        ("C", "M. Vigo-Mastellissima", "r", 4000), ("D", "M. Spolverino-Folgarida", "k", 3150),
        // Madonna di Campiglio
        ("45", "Genziana", "r", 1780), ("46", "Genziana Bassa", "r", 970), ("47", "Variante Genziana", "r", 540),
        ("48", "Fiocco di Neve", "r", 1480), ("49", "Zeledria", "b", 1310), ("50", "Pradalago Facile", "b", 3740),
        ("51", "Larici", "b", 570), ("52", "Pradalago Provetti", "r", 1150), ("53", "Pradalago Diretta", "r", 1500),
        ("54", "Malga Zeledria-Fortini", "b", 1360), ("55", "Belvedere", "b", 1160), ("56", "Skiweg Campiglio", "b", 2200),
        ("57", "Amazzonia", "k", 1600), ("60", "Graffer", "b", 4830), ("61", "Corna Rossa", "r", 1760),
        ("62", "Ursus Snowpark", "o", 1200), ("63", "Cima Grostè", "r", 1550), ("64", "Lame", "r", 1020),
        ("65", "Vagliana", "r", 1150), ("66", "Pozza Vecia", "b", 3250), ("70", "Spinale Direttissima", "k", 2400),
        ("71", "Boch", "b", 1350), ("72", "Variante Boch", "r", 460), ("73", "Spinale Diretta", "r", 3500),
        ("74", "Nube d'Oro", "k", 1200), ("75", "Variante Marchi", "k", 550), ("76", "Nube d'Argento", "b", 1280),
        ("77", "Fortini", "r", 640), ("78", "Skiweg Fortini", "b", 890), ("79", "Grotte", "b", 1250),
        ("80", "Gendarme", "b", 760), ("81", "Montagnoli", "b", 300), ("85", "5 Laghi", "b", 3620),
        ("86", "5 Laghi Variante 1", "k", 440), ("87", "Canalino 5 Laghi", "k", 120), ("88", "F.I.S. 3-Tre", "r", 2360),
        ("89", "Nambino", "r", 1800), ("90", "Pancugolo", "k", 490), ("91", "Miramonti", "k", 610),
        ("92", "Skiweg Patascoss", "b", 150), ("93", "Centenario", "r", 550), ("94", "Patascoss", "r", 460),
        // Pinzolo
        ("100", "Tulot", "k", 2600), ("101", "Rododendro", "r", 3100), ("102", "Competition", "k", 1300),
        ("103", "Grual Nera", "k", 600), ("104", "Grual Rossa", "r", 2100), ("105", "Valagola", "r", 1200),
        ("106", "Mandrel", "r", 500), ("107", "Cioca 1", "r", 1800), ("108", "Cioca 2", "r", 1700),
        ("109", "Fossadei", "b", 1900), ("110", "Campo Prà Rodont", "b", 200), ("111", "Clump", "b", 700),
        ("112", "Brenta", "r", 1500), ("113", "Variante Rododendro-Cioca 2", "k", 300),
        ("114", "Skiweg Fossadei-Rododendro", "b", 200), ("115", "Variante Rododendro-Fossadei", "b", 300),
        ("116", "Brenta Snowpark", "o", 400), ("117", "Variante Tulot", "k", 800),
        ("118", "Skiweg Fossadei-Cioca 2", "b", 200), ("119", "Campo Primi Passi", "b", 180),
        ("E", "Dolomitica Tour", "k", 5750), ("F", "Dolomitica Star", "k", 3455)
    ]

    static let lifts: [OfficialLift] = liftRows.map {
        OfficialLift(num: $0.0, name: $0.1, length: $0.2, drop: $0.3, tokens: key($0.1))
    }
    static let pistes: [OfficialPiste] = pisteRows.map {
        OfficialPiste(num: $0.0, name: $0.1, color: $0.2, length: $0.3, tokens: key($0.1))
    }
}
