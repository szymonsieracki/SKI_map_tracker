import Foundation
import CoreLocation

/// Trasy i wyciągi z OpenStreetMap (Overpass API) dla Madonna di Campiglio + Folgarida-Marilleva.
struct Coord: Codable {
    var lat: Double
    var lon: Double
    var cl: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
}

/// Środek linii (do umieszczenia etykiety).
func midCoord(_ c: [Coord]) -> CLLocationCoordinate2D { c[c.count / 2].cl }

struct Piste: Identifiable, Codable {
    var id: Int
    var name: String
    var ref: String?         // numer trasy z OpenStreetMap, np. "25"
    var difficulty: String   // novice, easy, intermediate, advanced, expert
    var coords: [Coord]

    /// Oficjalna trasa z planu ośrodka dopasowana po nazwie (i długości).
    var official: OfficialPiste? { Resort.piste(id: id, name: name, ref: ref, coords: coords) }

    /// Krótka etykieta na mapie: oficjalny numer trasy, a gdy brak dopasowania – `ref` z OpenStreetMap.
    var label: String? {
        if let o = official { return o.num }
        guard let r = ref?.trimmingCharacters(in: .whitespaces), !r.isEmpty else { return nil }
        return String(r.prefix(5))
    }

    /// Trudność jak na planie ośrodka (niebieska / czerwona / czarna), a bez dopasowania – z OSM.
    var effectiveDifficulty: String {
        guard let o = official else { return difficulty }
        switch o.color {
        case "k": return "advanced"
        case "r": return "intermediate"
        case "o": return "snowpark"
        default: return "easy"
        }
    }

    /// Nazwa do wyświetlania, np. "70 Spinale Direttissima".
    var displayName: String { official.map { "\($0.num) \($0.name)" } ?? name }
    var mid: CLLocationCoordinate2D { midCoord(coords) }
}

struct Lift: Identifiable, Codable {
    var id: Int
    var name: String
    var ref: String?
    var kind: String
    var coords: [Coord]

    var official: OfficialLift? { Resort.lift(id: id, name: name, ref: ref, coords: coords) }

    var displayName: String { official.map { "\($0.num) \($0.name)" } ?? name }

    /// Etykieta na mapie: "31 Pradalago" (oficjalny numer + nazwa bez "Express"),
    /// a bez dopasowania – nazwa z OSM bez przedrostka typu ("Cabinovia Grostè" -> "Grostè").
    var label: String {
        if let o = official { return "\(o.num) " + o.name.replacingOccurrences(of: " Express", with: "") }
        var n = name == "Bez nazwy" ? (ref ?? "") : name
        for pre in ["Cabinovia ", "Telecabina ", "Seggiovia ", "Telemix ", "Ovovia ", "Funivia ", "Skilift ", "Sciovia ", "Tapis roulant ", "Tapis "] {
            if n.lowercased().hasPrefix(pre.lowercased()) { n = String(n.dropFirst(pre.count)); break }
        }
        return n.trimmingCharacters(in: .whitespaces)
    }
    var mid: CLLocationCoordinate2D { midCoord(coords) }
}

struct SkiMapData: Codable {
    var pistes: [Piste]
    var lifts: [Lift]
    var fetched: Date
    var version: Int?        // 2 = zawiera numery tras (ref)
}

@MainActor
final class SkiMapStore: ObservableObject {
    @Published var data: SkiMapData? {
        didSet { if let d = data { Resort.resolveAmbiguous(pistes: d.pistes, lifts: d.lifts) } }
    }
    @Published var loading = false
    @Published var error: String?

    // Obszar: Madonna di Campiglio, Pinzolo, Folgarida, Marilleva (z zapasem)
    private let bbox = "46.15,10.70,46.40,10.95"   // south,west,north,east

    private var cacheURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("skimap.json")
    }

    /// Dane wbudowane w aplikację podczas budowania (plik overpass.json z OpenStreetMap) – działają bez internetu.
    private func loadBundled() -> SkiMapData? {
        guard let url = Bundle.main.url(forResource: "overpass", withExtension: "json"),
              let d = try? Data(contentsOf: url),
              let r = try? JSONDecoder().decode(Resp.self, from: d) else { return nil }
        let m = build(r.elements)
        return m.pistes.isEmpty && m.lifts.isEmpty ? nil : m
    }

    func load(force: Bool = false) async {
        // 1) dane wbudowane w aplikację, 2) zapis z poprzedniego pobrania
        if data == nil, let b = loadBundled() { data = b }
        if data == nil, let d = try? Data(contentsOf: cacheURL),
           let cached = try? JSONDecoder().decode(SkiMapData.self, from: d) {
            data = cached
        }
        // jeśli dane są (wbudowane lub zapisane), nie pobieramy sami – chyba że użytkownik wciśnie ↻
        let hasBundled = Bundle.main.url(forResource: "overpass", withExtension: "json") != nil
        let stale = data.map { !hasBundled && (Date().timeIntervalSince($0.fetched) > 30 * 86400 || $0.version != 2) } ?? true
        guard force || stale else { return }
        loading = true; error = nil
        defer { loading = false }
        do {
            let fresh = try await fetch()
            data = fresh
            try? JSONEncoder().encode(fresh).write(to: cacheURL, options: .atomic)
        } catch {
            // przy porażce zostają dane wbudowane/zapisane, jeśli są
            self.error = data == nil
                ? "Nie udało się pobrać mapy tras (serwer map jest przeciążony?). Spróbuj ponownie za chwilę przyciskiem ↻."
                : "Nie udało się odświeżyć – pokazuję zapisane dane."
        }
    }

    private struct Resp: Decodable {
        struct El: Decodable {
            struct Pt: Decodable { let lat: Double; let lon: Double }
            let id: Int
            let tags: [String: String]?
            let geometry: [Pt]?
        }
        let elements: [El]
    }

    private func fetch() async throws -> SkiMapData {
        let lifts = "chair_lift|gondola|cable_car|mixed_lift|drag_lift|t-bar|j-bar|platter|magic_carpet|rope_tow"
        let query = """
        [out:json][timeout:60];
        (
          way["piste:type"="downhill"](\(bbox));
          way["aerialway"~"^(\(lifts))$"](\(bbox));
        );
        out tags geom;
        """
        // publiczne serwery Overpass bywają przeciążone (HTTP 502/429) – próbujemy kolejno kilku
        let endpoints = ["https://overpass-api.de/api/interpreter",
                         "https://overpass.private.coffee/api/interpreter",
                         "https://overpass.kumi.systems/api/interpreter",
                         "https://maps.mail.ru/osm/tools/overpass/api/interpreter"]
        let enc = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        var received: Data?
        var lastError: Error = URLError(.badServerResponse)
        outer: for ep in endpoints {
            for attempt in 1...2 {
                var req = URLRequest(url: URL(string: ep)!)
                req.httpMethod = "POST"
                req.timeoutInterval = 80
                req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                req.setValue("SkiTracker/1.0", forHTTPHeaderField: "User-Agent")
                req.httpBody = "data=\(enc)".data(using: .utf8)
                do {
                    let (data, resp) = try await URLSession.shared.data(for: req)
                    guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                    // przeciążony serwer bywa odpowiada 200 z komunikatem błędu zamiast danych – wtedy próbujemy następny
                    guard let r = try? JSONDecoder().decode(Resp.self, from: data), !r.elements.isEmpty else {
                        throw URLError(.cannotParseResponse)
                    }
                    received = data
                    break outer
                } catch {
                    lastError = error
                    if attempt == 1 { try? await Task.sleep(nanoseconds: 2_000_000_000) }
                }
            }
        }
        guard let d = received else { throw lastError }
        let r = try JSONDecoder().decode(Resp.self, from: d)
        return build(r.elements)
    }

    private func build(_ elements: [Resp.El]) -> SkiMapData {

        var pistes: [Piste] = [], liftList: [Lift] = []
        for e in elements {
            guard let g = e.geometry, g.count > 1, let t = e.tags else { continue }
            let coords = g.map { Coord(lat: $0.lat, lon: $0.lon) }
            let name = t["name"] ?? t["piste:name"] ?? t["ref"] ?? "Bez nazwy"
            if t["piste:type"] == "downhill" {
                pistes.append(Piste(id: e.id, name: name, ref: t["piste:ref"] ?? t["ref"],
                                    difficulty: t["piste:difficulty"] ?? "unknown", coords: coords))
            } else if let k = t["aerialway"] {
                liftList.append(Lift(id: e.id, name: t["name"] ?? "Bez nazwy", ref: t["ref"], kind: k, coords: coords))
            }
        }
        return SkiMapData(pistes: pistes, lifts: liftList, fetched: Date(), version: 2)
    }
}

// MARK: - Dopasowanie przejazdów do nazw tras i wyciągów
enum Matcher {
    /// Odległość punktu od odcinka w metrach (przybliżenie płaskie, wystarczające na skali stoku).
    private static func dist(_ p: Coord, _ a: Coord, _ b: Coord) -> Double {
        let k = cos(p.lat * .pi / 180) * 111_320, m = 110_540.0
        let px = p.lon * k, py = p.lat * m
        let ax = a.lon * k, ay = a.lat * m, bx = b.lon * k, by = b.lat * m
        let dx = bx - ax, dy = by - ay
        let len2 = dx * dx + dy * dy
        let t = len2 == 0 ? 0 : max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / len2))
        let cx = ax + t * dx, cy = ay + t * dy
        return hypot(px - cx, py - cy)
    }

    private static func nearest(_ p: Coord, lines: [(String, [Coord])], limit: Double) -> String? {
        var best: (String, Double)?
        for (name, c) in lines {
            for i in 0..<(c.count - 1) {
                let d = dist(p, c[i], c[i + 1])
                if d < limit, d < (best?.1 ?? .infinity) { best = (name, d) }
            }
        }
        return best?.0
    }

    /// Zwraca nazwy tras/wyciągów w kolejności przejazdu, np. "Genziana → Boch".
    static func names(for seg: Segment, map: SkiMapData?) -> String? {
        guard let map, seg.points.count > 2 else { return nil }
        let lines: [(String, [Coord])] = seg.kind == .run
            ? map.pistes.map { ($0.displayName, $0.coords) }
            : map.lifts.map { ($0.displayName, $0.coords) }
        let limit = seg.kind == .run ? 35.0 : 50.0
        let step = max(1, seg.points.count / 15)
        let samples = stride(from: 0, to: seg.points.count, by: step).map { seg.points[$0] }

        var order: [String] = [], count: [String: Int] = [:], n = 0
        for p in samples {
            n += 1
            if let name = nearest(Coord(lat: p.lat, lon: p.lon), lines: lines, limit: limit) {
                if count[name] == nil { order.append(name) }
                count[name, default: 0] += 1
            }
        }
        let found = order.filter { Double(count[$0] ?? 0) / Double(n) >= 0.25 }
        return found.isEmpty ? nil : found.joined(separator: " → ")
    }
}
