import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: Umsteigezeit

enum WalkPace: String, Codable, CaseIterable, Identifiable, Sendable {
    case relaxed, normal, fast
    var id: String { rawValue }
    var title: String {
        switch self {
        case .relaxed: return "Gemütlich"
        case .normal: return "Normal"
        case .fast: return "Schnell"
        }
    }
    /// Gehtempo in Metern pro Sekunde.
    var speed: String? {
        switch self {
        case .relaxed: return "1.0"
        case .normal: return nil
        case .fast: return "1.6"
        }
    }
    /// Zusätzliche Minuten je Umstieg.
    var extraTransfer: String? { self == .relaxed ? "3" : nil }
}

// MARK: In welcher Bahn sitze ich?

/// Fahrt zwischen zwei Halten, wie sie die Kartenabfrage liefert.
struct MapTrip: Decodable, Sendable {
    struct Info: Decodable, Sendable {
        var tripId: String
        var routeShortName: String?
        var displayName: String?
    }
    var trips: [Info]
    var routeColor: String?
    var mode: String
    var from: StopPlace
    var to: StopPlace
    var departure: Date
    var arrival: Date
    var scheduledDeparture: Date?
    var scheduledArrival: Date?
    var realTime: Bool
    var polyline: String
}

struct RideCandidate: Identifiable, Hashable, Sendable {
    var tripId: String
    var line: String
    var mode: TransitMode
    var colorHex: String
    var from: String
    var to: String
    var score: Double
    var id: String { tripId }

    /// Sucht Fahrten, die gerade an deinem Standort sein müssten, die wahrscheinlichste zuerst.
    /// `course` ist deine Bewegungsrichtung in Grad, falls bekannt.
    static func rank(_ trips: [MapTrip], at point: GeoPoint, accuracy: Double, course: Double?,
                     now: Date) -> [RideCandidate] {
        var best: [String: RideCandidate] = [:]
        for trip in trips {
            guard let info = trip.trips.first else { continue }
            let mode = TransitMode(api: trip.mode)
            let decoded = Polyline.decode(trip.polyline, precision: 5)
            let path = decoded.count > 1 ? decoded : [trip.from.coordinate, trip.to.coordinate]
            guard mode != .walk, let spot = locate(point, on: path),
                  spot.distance <= 120 + min(accuracy, 150) else { continue }
            // Wer in die Gegenrichtung fährt, sitzt nicht in diesem Fahrzeug.
            if let course, turn(course, spot.bearing) > 100 { continue }

            let ride = max(1, trip.arrival.timeIntervalSince(trip.departure))
            let expected = trip.departure.addingTimeInterval(spot.share * ride)
            let late = now.timeIntervalSince(expected)
            // Ohne Live-Daten kann das Fahrzeug verspätet sein, aber kaum zu früh.
            guard trip.realTime ? abs(late) <= 240 : (-120...900).contains(late) else { continue }

            let candidate = RideCandidate(
                tripId: info.tripId,
                line: LineText.name(display: info.displayName, short: info.routeShortName, mode: mode),
                mode: mode, colorHex: LineText.color(trip.routeColor) ?? mode.fallbackHex,
                from: trip.from.name, to: trip.to.name,
                score: spot.distance + abs(late) * (trip.realTime ? 0.8 : 0.4))
            if candidate.score < best[info.tripId]?.score ?? .infinity { best[info.tripId] = candidate }
        }
        return Array(best.values.sorted { ($0.score, $0.tripId) < ($1.score, $1.tripId) }.prefix(6))
    }

    /// Nächster Punkt auf dem Weg: Abstand, Anteil der Strecke und Fahrtrichtung dort.
    static func locate(_ p: GeoPoint, on path: [GeoPoint]) -> (distance: Double, share: Double, bearing: Double)? {
        guard path.count > 1 else { return nil }
        var total = 0.0
        var best: (distance: Double, along: Double, bearing: Double)?
        for (a, b) in zip(path, path.dropFirst()) {
            let length = a.distance(to: b)
            let hit = RunPosition.project(p, a, b)
            if length > 0, hit.distance < best?.distance ?? .infinity {
                best = (hit.distance, total + hit.share * length, bearing(from: a, to: b))
            }
            total += length
        }
        return best.map { ($0.distance, total > 0 ? $0.along / total : 0, $0.bearing) }
    }

    static func bearing(from a: GeoPoint, to b: GeoPoint) -> Double {
        let dx = (b.lon - a.lon) * cos(a.lat * .pi / 180), dy = b.lat - a.lat
        return (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    static func turn(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(d, 360 - d)
    }
}

extension Itinerary {
    /// Macht aus einem Halt der Fahrt eine Abfahrt, um die Begleitung von dort zu starten.
    func stopTime(at stop: StopPlace) -> StopTime? {
        guard let leg = transitLegs.first(where: { $0.allStops.contains(stop) }) ?? transitLegs.first,
              let id = leg.tripId else { return nil }
        return StopTime(place: stop, mode: leg.mode, realTime: leg.realTime, headsign: leg.headsign,
                        routeColor: leg.routeColor, routeTextColor: leg.routeTextColor, tripId: id,
                        routeShortName: leg.routeShortName, displayName: leg.displayName, cancelled: leg.cancelled)
    }
}

// MARK: Letzte Fahrt

enum LastRide {
    /// Nächstes 3:30 Uhr: Später beginnt an Werktagen schon wieder der Frühverkehr.
    static func deadline(after now: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar.nextDate(after: now, matching: DateComponents(hour: 3, minute: 30),
                                 matchingPolicy: .nextTime) ?? now.addingTimeInterval(43_200)
    }

    /// Späteste Verbindungen zuerst.
    static func pick(_ trips: [Itinerary], now: Date) -> [Itinerary] {
        Array(trips.filter { !$0.transitLegs.isEmpty && !$0.isCancelled && $0.startTime > now }
            .sorted { $0.startTime > $1.startTime }.prefix(3))
    }
}

// MARK: Ankunft teilen

extension Itinerary {
    func shareText(to destination: String, now: Date) -> String {
        let arrival = Clock.time(endTime)
        guard let last = transitLegs.last else { return "Ich bin um \(arrival) da (\(destination))." }
        var text = now < startTime
            ? "Ich fahre um \(Clock.time(startTime)) los und bin voraussichtlich um \(arrival) da: \(destination)."
            : "Ich bin unterwegs und voraussichtlich um \(arrival) da: \(destination)."
        if last.realTime && last.arrivalDelay > 0 {
            text += " \(last.lineName) hat \(last.arrivalDelay) min Verspätung."
        }
        return text
    }
}

// MARK: Störungen

struct Notice: Identifiable, Hashable, Sendable {
    enum Kind: Int, Sendable { case cancelled, delay, info }
    var kind: Kind
    var title: String
    var text: String
    var line: String?
    var id: String { "\(kind.rawValue)|\(line ?? "")|\(title)" }

    static func collect(_ trips: [Itinerary]) -> [Notice] {
        var all: [Notice] = []
        for leg in trips.flatMap(\.transitLegs) {
            let start = "\(leg.lineName) um \(Clock.time(leg.scheduledStartTime)) ab \(leg.from.name)"
            if leg.isCancelled {
                all.append(Notice(kind: .cancelled, title: "\(start) fällt aus", text: "", line: leg.lineName))
            } else if leg.realTime && leg.departureDelay >= 10 {
                all.append(Notice(kind: .delay, title: "\(start): \(leg.departureDelay) min später", text: "",
                                  line: leg.lineName))
            }
            for alert in (leg.alerts ?? []) + (leg.from.alerts ?? []) + (leg.to.alerts ?? []) {
                let title = plain(alert.headerText ?? "")
                guard !title.isEmpty else { continue }
                all.append(Notice(kind: .info, title: title, text: plain(alert.descriptionText ?? ""),
                                  line: leg.lineName))
            }
        }
        return unique(all)
    }

    /// Meldungen des VRR, auf Wunsch nur für bestimmte Linien.
    static func collect(_ board: VRRBoard, lines: Set<String>?) -> [Notice] {
        var all: [Notice] = []
        for event in board.events {
            let line = event.transportation?.number ?? event.transportation?.name ?? ""
            if let lines, !lines.contains(VRRBoard.lineKey(line)) { continue }
            for info in event.infos ?? [] {
                for part in info.parts {
                    let title = plain(part.title ?? part.subtitle ?? part.urlText ?? "")
                    guard !title.isEmpty else { continue }
                    all.append(Notice(kind: .info, title: title, text: plain(part.content ?? ""), line: line))
                }
            }
        }
        return unique(all)
    }

    /// Dieselbe Meldung gilt oft für viele Fahrten, sie erscheint nur einmal.
    static func unique(_ all: [Notice]) -> [Notice] {
        var seen = Set<String>()
        return all.filter { seen.insert($0.kind == .info ? $0.title : $0.id).inserted }
            .sorted { $0.kind.rawValue < $1.kind.rawValue }
    }

    /// Entfernt HTML aus den Meldungstexten.
    static func plain(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "<(br|/p|/li|/div)[^>]*>", with: "\n",
                                             options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (code, sign) in [("&nbsp;", " "), ("&auml;", "ä"), ("&ouml;", "ö"), ("&uuml;", "ü"), ("&Auml;", "Ä"),
                             ("&Ouml;", "Ö"), ("&Uuml;", "Ü"), ("&szlig;", "ß"), ("&ndash;", "–"), ("&quot;", "\""),
                             ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: code, with: sign)
        }
        return text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

// MARK: Offline-Ansicht

struct CachedSearch: Codable, Sendable {
    var query: RouteQuery
    var items: [Itinerary]
    var date: Date
}

/// Merkt sich die letzten Suchergebnisse für Strecken ohne Netz.
enum ResultCache {
    private static var file: URL? {
        guard let folder = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                        appropriateFor: nil, create: true) else { return nil }
        return folder.appendingPathComponent("suchen.json")
    }

    static func adding(_ new: CachedSearch, to old: [CachedSearch]) -> [CachedSearch] {
        var slim = new
        for i in slim.items.indices {
            for j in slim.items[i].legs.indices { slim.items[i].legs[j].legGeometry = nil }
        }
        return Array(([slim] + old.filter { $0.query != new.query }).prefix(6))
    }

    static func load() -> [CachedSearch] {
        guard let file, let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([CachedSearch].self, from: data)) ?? []
    }

    static func save(_ query: RouteQuery, _ items: [Itinerary], now: Date = Date()) {
        guard !items.isEmpty, let file else { return }
        let all = adding(CachedSearch(query: query, items: items, date: now), to: load())
        if let data = try? JSONEncoder().encode(all) { try? data.write(to: file, options: .atomic) }
    }

    /// Nur Verbindungen, die noch nicht vorbei sind.
    static func find(_ query: RouteQuery, now: Date = Date()) -> CachedSearch? {
        guard var hit = load().first(where: { $0.query == query }) else { return nil }
        hit.items = hit.items.filter { $0.endTime > now }
        return hit.items.isEmpty ? nil : hit
    }
}

// MARK: Aufzüge und Rolltreppen (VRR, Mobilitäts- und Infrastrukturplattform)

struct LiftStop: Decodable, Sendable {
    struct Item: Decodable, Sendable {
        struct State: Decodable, Sendable {
            var timestamp: String?
            var state: String?
            var description: String?
        }
        var resourceId: String?
        var type: String?
        var name: String?
        var description: String?
        var state: State?
    }
    var ifopt: String
    var name: String?
    var infrastructure: [Item]?
}

struct LiftStatus: Identifiable, Hashable, Sendable {
    enum Condition: Sendable { case working, broken, unknown }
    var id: String
    var title: String
    var detail: String
    var condition: Condition
    var isLift: Bool

    /// Die Doku nennt keine festen Statuswerte, deshalb wird der Text gedeutet. Unbekanntes bleibt unbekannt.
    static func condition(_ text: String?) -> Condition {
        guard let t = text?.lowercased(), !t.isEmpty else { return .unknown }
        for word in ["inactive", "inaktiv", "not ", "nicht", "out", "außer", "ausser", "defe", "stör", "stoer", "fault",
                     "broken", "unavailable", "gesperrt", "wartung", "maintenance"] where t.contains(word) { return .broken }
        for word in ["active", "aktiv", "available", "verfügbar", "ok", "in betrieb", "working", "in_service", "in service",
                     "normal"] where t.contains(word) { return .working }
        return .unknown
    }

    static func list(_ stops: [LiftStop], for stopId: String?) -> [LiftStatus] {
        guard let area = VRRBoard.stopArea(stopId) else { return [] }
        return stops.filter { VRRBoard.stopArea($0.ifopt) == area }.flatMap { $0.infrastructure ?? [] }
            .enumerated().compactMap { i, item in
                let kind = (item.type ?? item.name ?? "").lowercased()
                let isLift = kind.contains("aufzug") || kind.contains("lift") || kind.contains("elevator")
                guard isLift || kind.contains("treppe") || kind.contains("escalator") else { return nil }
                let label = [item.description, item.name].compactMap { $0 }.first { !$0.isEmpty }
                return LiftStatus(id: item.resourceId ?? "\(i)", title: isLift ? "Aufzug" : "Rolltreppe",
                                  detail: label ?? "", condition: condition(item.state?.state), isLift: isLift)
            }
            .sorted { ($0.isLift ? 0 : 1, $0.detail) < ($1.isLift ? 0 : 1, $1.detail) }
    }
}

enum LiftError: Error { case keyNeeded, failed }

actor LiftService {
    static let shared = LiftService()
    private var stops: [LiftStop] = []
    private var loaded = Date.distantPast

    func status(for stopId: String?, key: String) async throws -> [LiftStatus] {
        if Date().timeIntervalSince(loaded) > 300 {
            var request = URLRequest(url: URL(string: "https://mip.vrr.de/vrr-api/rest/stop/all/infrastructure")!,
                                     cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.setValue(TransitAPI.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "x-api-key") }
            guard let (data, response) = try? await URLSession.shared.data(for: request) else { throw LiftError.failed }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 || code == 403 { throw LiftError.keyNeeded }
            guard code == 200, let found = try? JSONDecoder().decode([LiftStop].self, from: data) else {
                throw LiftError.failed
            }
            stops = found
            loaded = Date()
        }
        return LiftStatus.list(stops, for: stopId)
    }

    func reset() { loaded = .distantPast }
}

// MARK: Kalender

struct Appointment: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var start: Date
    var address: String
    var point: GeoPoint?

    /// Online-Termine haben oft einen Link statt einer Adresse.
    static func isPlace(_ text: String) -> Bool {
        let t = text.lowercased()
        let online = ["http", "www.", "teams", "zoom", "webex", "online", "google meet", "telefon"]
        return t.count >= 4 && !online.contains { t.contains($0) }
    }

    /// Suchtexte, der genaueste zuerst: „Praxis Dr. X, Straße 5, Ort“ und danach nur die letzte Zeile.
    static func searches(_ address: String) -> [String] {
        let lines = address.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let full = lines.joined(separator: " ")
        return lines.count > 1 ? [lines.dropFirst().joined(separator: " "), full] : [full]
    }
}

// MARK: Zusätzliche Abfragen

extension TransitAPI {
    private static func corners(_ p: GeoPoint, lat: Double, lon: Double) -> (min: String, max: String) {
        ("\(p.lat - lat),\(p.lon + lon)", "\(p.lat + lat),\(p.lon - lon)")
    }

    func vehicles(around point: GeoPoint, now: Date) async throws -> [MapTrip] {
        let box = Self.corners(point, lat: 0.012, lon: 0.019)
        return try await get(Self.url("/api/v5/map/trips", [
            ("zoom", "18"), ("min", box.min), ("max", box.max), ("precision", "5"), ("language", "de"),
            ("startTime", Self.iso(now.addingTimeInterval(-900))), ("endTime", Self.iso(now.addingTimeInterval(120)))
        ]), as: [MapTrip].self)
    }

    func liveTrips(center: GeoPoint, latitudeDelta: Double, longitudeDelta: Double, now: Date) async throws -> [MapTrip] {
        let box = Self.corners(center, lat: latitudeDelta / 2, lon: longitudeDelta / 2)
        return try await get(Self.url("/api/v5/map/trips", [
            ("zoom", String(LiveMap.zoom(latitudeDelta: latitudeDelta))), ("min", box.min), ("max", box.max),
            ("precision", "5"), ("language", "de"),
            ("startTime", Self.iso(now.addingTimeInterval(-60))), ("endTime", Self.iso(now.addingTimeInterval(120)))
        ]), as: [MapTrip].self)
    }

    func stops(around center: GeoPoint, lat: Double, lon: Double) async throws -> [SavedPlace] {
        let box = Self.corners(center, lat: lat, lon: lon)
        let found = try await get(Self.url("/api/v1/map/stops", [("min", box.min), ("max", box.max)]),
                                  as: [StopPlace].self)
        return Self.grouped(found)
    }

    /// Steige derselben Haltestelle werden ein Punkt.
    static func grouped(_ stops: [StopPlace]) -> [SavedPlace] {
        var seen = Set<String>()
        return stops.compactMap { stop in
            guard stop.stopId != nil, seen.insert(VRRBoard.stopArea(stop.stopId) ?? stop.name).inserted else { return nil }
            return SavedPlace(name: stop.name, detail: "", lat: stop.lat, lon: stop.lon, kind: .stop, stopId: stop.stopId)
        }
    }
}
