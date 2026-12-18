import SwiftUI
import MapKit
import Charts

@main
struct SkiTrackerApp: App {
    @StateObject private var engine = TrackingEngine()
    @StateObject private var skiMap = SkiMapStore()
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(engine)
                .environmentObject(skiMap)
                .task { await skiMap.load() }
        }
    }
}

// MARK: - Ekran główny
struct ContentView: View {
    @EnvironmentObject var engine: TrackingEngine
    @State private var showSummary = false

    var runs: [Segment] { engine.segments.filter { $0.kind == .run } }
    var runsWithCurrent: [Segment] {
        runs + ((engine.current?.kind == .run) ? [engine.current!] : [])
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text(Fmt.kmh(engine.currentSpeed))
                    .font(.system(size: 56, weight: .bold, design: .rounded))
                Text(statusText).foregroundStyle(.secondary)
                HStack {
                    stat("Zjazdy", "\(runs.count)")
                    stat("Dystans", Fmt.km(runsWithCurrent.reduce(0) { $0 + $1.distance }))
                    stat("Vmax", Fmt.kmh(runsWithCurrent.map(\.maxSpeed).max() ?? 0))
                }
                Button(engine.isTracking ? "Zakończ" : "Start") {
                    if engine.isTracking { engine.stop(); showSummary = true } else { engine.start() }
                }
                .buttonStyle(.borderedProminent)
                .tint(engine.isTracking ? .red : .green)
                .controlSize(.large)

                HStack(spacing: 24) {
                    if !engine.isTracking { NavigationLink("Historia") { HistoryView() } }
                    NavigationLink("Mapa ośrodka") { SkiAreaMapView(showTrack: false) }
                    NavigationLink("Mapa z trasą") { SkiAreaMapView(showTrack: true) }
                }
            }
            .padding()
            .navigationTitle("Ski Tracker")
            .navigationDestination(isPresented: $showSummary) {
                SummaryView(segments: SessionStore.all().first?.segments ?? engine.segments,
                            title: "Ostatni dzień")
            }
        }
    }

    var statusText: String {
        switch engine.current?.kind {
        case .run: "⛷️ Zjazd"
        case .lift: "🚡 Wyciąg"
        case nil: engine.isTracking ? "Postój / oczekiwanie" : "Gotowy"
        }
    }

    func stat(_ t: String, _ v: String) -> some View {
        VStack { Text(v).font(.title3.bold()); Text(t).font(.caption).foregroundStyle(.secondary) }
            .frame(maxWidth: .infinity)
    }
}

// MARK: - Historia
struct HistoryView: View {
    @State private var sessions = SessionStore.all()

    var body: some View {
        List {
            if sessions.isEmpty { Text("Brak zapisanych dni.").foregroundStyle(.secondary) }
            ForEach(sessions) { s in
                let title = s.date.formatted(date: .complete, time: .omitted)
                NavigationLink {
                    SummaryView(segments: s.segments, title: title)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).bold()
                        Text("\(s.runs.count) zjazdów · \(Fmt.km(s.runs.reduce(0) { $0 + $1.distance })) · Vmax \(Fmt.kmh(s.runs.map(\.maxSpeed).max() ?? 0))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { idx in
                idx.map { sessions[$0].id }.forEach(SessionStore.delete)
                sessions = SessionStore.all()
            }
        }
        .navigationTitle("Historia")
        .toolbar { EditButton() }
    }
}

// MARK: - Warstwa mapy ośrodka
func difficultyColor(_ d: String) -> Color {
    switch d {
    case "novice": .green
    case "easy": .blue
    case "intermediate": .red
    case "advanced", "expert": .black
    case "snowpark": .orange
    default: .gray
    }
}

/// Numer trasy w kolorze trudności.
struct PisteBadge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
            .frame(minWidth: 16, minHeight: 16)
            .background(color, in: Capsule())
            .overlay(Capsule().stroke(.white, lineWidth: 1))
    }
}

/// Nazwa wyciągu / gondoli.
struct LiftBadge: View {
    let text: String
    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "cablecar.fill").font(.system(size: 8))
            Text(text).font(.system(size: 9, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(.black)
        .padding(.horizontal, 4).padding(.vertical, 1)
        .background(Color.yellow, in: Capsule())
        .overlay(Capsule().stroke(.white, lineWidth: 0.8))
    }
}

/// Trasy i wyciągi ośrodka. span = szerokość widoku w stopniach (im większa, tym bardziej oddalona mapa):
/// linie robią się cieńsze przy oddaleniu, a etykiety pojawiają się dopiero po przybliżeniu.
struct SkiLayers: MapContent {
    let data: SkiMapData
    let span: Double

    private var pisteWidth: CGFloat { span > 0.12 ? 1.2 : span > 0.06 ? 1.8 : span > 0.025 ? 2.6 : 3.5 }
    private var liftWidth: CGFloat { span > 0.12 ? 0.8 : span > 0.06 ? 1.2 : span > 0.025 ? 1.8 : 2.4 }

    private var numbered: [Piste] { data.pistes.filter { $0.label != nil } }
    private var namedLifts: [Lift] { data.lifts.filter { !$0.label.isEmpty } }

    var body: some MapContent {
        ForEach(data.pistes) { p in
            MapPolyline(coordinates: p.coords.map(\.cl))
                .stroke(difficultyColor(p.effectiveDifficulty).opacity(0.85), lineWidth: pisteWidth)
        }
        ForEach(data.lifts) { l in
            MapPolyline(coordinates: l.coords.map(\.cl))
                .stroke(.yellow, style: StrokeStyle(lineWidth: liftWidth, dash: [4, 3]))
        }
        if span < 0.09 {
            ForEach(namedLifts) { l in
                Annotation("", coordinate: l.mid, anchor: .center) { LiftBadge(text: l.label) }
            }
        }
        if span < 0.05 {
            ForEach(numbered) { p in
                Annotation("", coordinate: p.mid, anchor: .center) {
                    PisteBadge(text: p.label ?? "", color: difficultyColor(p.effectiveDifficulty))
                }
            }
        }
    }
}

struct SkiAreaMapView: View {
    @EnvironmentObject var skiMap: SkiMapStore
    @EnvironmentObject var engine: TrackingEngine
    let showTrack: Bool   // false = tylko pozycja i trasy ośrodka, true = także Twoja trasa
    @State private var span: Double = 0.16
    @State private var camera: MapCameraPosition = .userLocation(
        fallback: .region(MKCoordinateRegion(
            center: .init(latitude: 46.27, longitude: 10.84),
            span: .init(latitudeDelta: 0.16, longitudeDelta: 0.2))))

    var body: some View {
        ZStack(alignment: .bottom) {
            Map(position: $camera) {
                UserAnnotation()
                if let d = skiMap.data { SkiLayers(data: d, span: span) }
                if showTrack {   // trasa nagrywana na bieżąco
                    ForEach(engine.segments) { s in
                        MapPolyline(coordinates: s.coords)
                            .stroke(s.kind == .run ? Color.purple : Color.cyan, lineWidth: 4)
                    }
                    if let c = engine.current {
                        MapPolyline(coordinates: c.coords)
                            .stroke(c.kind == .run ? Color.purple : Color.cyan, lineWidth: 5)
                    }
                }
            }
            .mapStyle(.hybrid(elevation: .realistic))
            .mapControls { MapUserLocationButton(); MapCompass(); MapScaleView() }
            .onMapCameraChange(frequency: .onEnd) { ctx in span = ctx.region.span.latitudeDelta }

            VStack(spacing: 4) {
                if skiMap.loading { ProgressView("Pobieram trasy…") }
                if let e = skiMap.error { Text(e).font(.caption).foregroundStyle(.red) }
                if let d = skiMap.data {
                    Text("\(d.pistes.count) tras · \(d.lifts.count) wyciągów · © współtwórcy OpenStreetMap")
                        .font(.caption2)
                }
                Text("kolor = trudność · numer = trasa · żółte = wyciągi (przybliż mapę, by zobaczyć numery i nazwy)")
                    .font(.caption2)
            }
            .padding(8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
            .padding(8)
        }
        .navigationTitle(showTrack ? "Mapa z trasą" : "Mapa ośrodka")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { Task { await skiMap.load(force: true) } } label: { Image(systemName: "arrow.clockwise") }
        }
    }
}

// MARK: - Podsumowanie dnia
struct SummaryView: View {
    @EnvironmentObject var skiMap: SkiMapStore
    let segments: [Segment]
    let title: String
    @State private var showPistes = true
    @State private var gpxURL: URL?
    @State private var span: Double = 0.1

    var runs: [Segment] { segments.filter { $0.kind == .run } }

    var region: MKCoordinateRegion {
        let pts = segments.flatMap(\.points)
        guard let f = pts.first else {
            return MKCoordinateRegion(center: .init(latitude: 46.27, longitude: 10.84),
                                      span: .init(latitudeDelta: 0.1, longitudeDelta: 0.1))
        }
        var minLat = f.lat, maxLat = f.lat, minLon = f.lon, maxLon = f.lon
        for p in pts {
            minLat = min(minLat, p.lat); maxLat = max(maxLat, p.lat)
            minLon = min(minLon, p.lon); maxLon = max(maxLon, p.lon)
        }
        return MKCoordinateRegion(
            center: .init(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
            span: .init(latitudeDelta: max(0.01, (maxLat - minLat) * 1.3),
                        longitudeDelta: max(0.01, (maxLon - minLon) * 1.3)))
    }

    var body: some View {
        VStack(spacing: 0) {
            Map(initialPosition: .region(region)) {
                if showPistes, let d = skiMap.data { SkiLayers(data: d, span: span) }
                ForEach(segments) { s in
                    MapPolyline(coordinates: s.coords)
                        .stroke(s.kind == .run ? Color.purple : Color.cyan,
                                style: StrokeStyle(lineWidth: s.kind == .run ? 5 : 3,
                                                   dash: s.kind == .lift ? [6, 4] : []))
                }
            }
            .mapStyle(.hybrid(elevation: .realistic))
            .onMapCameraChange(frequency: .onEnd) { ctx in span = ctx.region.span.latitudeDelta }
            .frame(height: 320)

            Toggle("Pokaż trasy i wyciągi ośrodka", isOn: $showPistes)
                .font(.caption).padding(.horizontal).padding(.vertical, 6)

            List {
                Section("Podsumowanie") {
                    row("Zjazdy", "\(runs.count)")
                    row("Łączny dystans", Fmt.km(runs.reduce(0) { $0 + $1.distance }))
                    row("Czas zjazdów", Fmt.time(runs.reduce(0) { $0 + $1.duration }))
                    row("Przewyższenie", String(format: "%.0f m", runs.reduce(0) { $0 + $1.verticalDrop }))
                    row("Vmax", Fmt.kmh(runs.map(\.maxSpeed).max() ?? 0))
                }
                Section("Zjazdy") {
                    ForEach(Array(runs.enumerated()), id: \.element.id) { i, r in
                        NavigationLink {
                            RunDetailView(run: r, index: i + 1)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Zjazd \(i + 1)").bold()
                                if let n = Matcher.names(for: r, map: skiMap.data) {
                                    Text(n).font(.subheadline)
                                }
                                Text("\(Fmt.km(r.distance)) · \(Fmt.time(r.duration)) · śr. \(Fmt.kmh(r.avgSpeed)) · max \(Fmt.kmh(r.maxSpeed)) · ↓\(Int(r.verticalDrop)) m")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let gpxURL { ShareLink(item: gpxURL) { Image(systemName: "square.and.arrow.up") } }
        }
        .onAppear { gpxURL = GPX.write(segments: segments, title: title) }
    }

    func row(_ a: String, _ b: String) -> some View {
        HStack { Text(a); Spacer(); Text(b).foregroundStyle(.secondary) }
    }
}

// MARK: - Szczegóły zjazdu z wykresami
struct RunDetailView: View {
    @EnvironmentObject var skiMap: SkiMapStore
    let run: Segment
    let index: Int

    var series: [(t: Double, kmh: Double, alt: Double)] {
        guard let s = run.points.first?.t else { return [] }
        return run.points.map { ($0.t.timeIntervalSince(s), $0.speed * 3.6, $0.alt) }
    }

    var body: some View {
        List {
            if let n = Matcher.names(for: run, map: skiMap.data) {
                Section("Trasa") { Text(n) }
            }
            Section("Statystyki") {
                row("Dystans", Fmt.km(run.distance))
                row("Czas", Fmt.time(run.duration))
                row("Średnia", Fmt.kmh(run.avgSpeed))
                row("Maksymalna", Fmt.kmh(run.maxSpeed))
                row("Przewyższenie", String(format: "%.0f m", run.verticalDrop))
            }
            Section("Prędkość (km/h)") {
                Chart(series, id: \.t) {
                    LineMark(x: .value("s", $0.t), y: .value("km/h", $0.kmh))
                }
                .frame(height: 160)
            }
            Section("Wysokość (m n.p.m.)") {
                Chart(series, id: \.t) {
                    AreaMark(x: .value("s", $0.t), y: .value("m", $0.alt))
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 160)
            }
        }
        .navigationTitle("Zjazd \(index)")
        .navigationBarTitleDisplayMode(.inline)
    }

    func row(_ a: String, _ b: String) -> some View {
        HStack { Text(a); Spacer(); Text(b).foregroundStyle(.secondary) }
    }
}
