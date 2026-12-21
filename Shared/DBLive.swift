import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Echtzeit der Deutschen Bahn über OpenBoards (DB API Marketplace, kostenlos).
// Braucht eine Client-ID und einen API-Schlüssel. Haltestellen werden über ihre DELFI-Kennung gefunden.

// MARK: Antwort von OpenBoards (nur die Felder, die Aabsin braucht)

struct OpenBoard: Decodable, Sendable {
    struct Platform: Decodable, Sendable { var name: String? }
    struct Line: Decodable, Sendable { var name: String? }
    struct Transport: Decodable, Sendable {
        var category: String?
        var journeyNumber: Int?
        var label: String?
        var line: Line?
    }
    struct Departure: Decodable, Sendable {
        var cancelled: Bool?
        var time: Date?
        var timeSchedule: Date?
        var timeType: String?
        var platform: Platform?
        var platformSchedule: Platform?
        var transport: Transport?
    }

    private struct Lenient: Decodable {
        var item: Departure?
        init(from decoder: Decoder) throws { item = try? Departure(from: decoder) }
    }
    private enum CodingKeys: String, CodingKey { case departures, arrivals }

    var departures: [Departure]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let list = try c.decodeIfPresent([Lenient].self, forKey: .departures)
            ?? c.decodeIfPresent([Lenient].self, forKey: .arrivals) ?? []
        departures = list.compactMap(\.item)
    }

    /// Im selben Format wie die VRR-Abfahrten, damit dieselbe Zuordnung greift.
    var board: VRRBoard {
        VRRBoard(events: departures.compactMap { d in
            guard let planned = d.timeSchedule ?? d.time else { return nil }
            let live = d.timeType.map { $0.uppercased() != "SCHEDULE" } ?? false
            let t = d.transport
            let byLine = t?.line?.name ?? t?.label ?? ""
            let byNumber = (t?.category ?? "") + (t?.journeyNumber.map(String.init) ?? "")
            let now = VRRBoard.cleanPlatform(d.platform?.name)
            let plan = VRRBoard.cleanPlatform(d.platformSchedule?.name) ?? now
            return VRRBoard.Event(
                location: nil, departureTimePlanned: planned,
                departureTimeEstimated: live ? d.time : nil, isCancelled: d.cancelled,
                realtimeStatus: nil,
                transportation: .init(number: VRRBoard.lineKey(byLine.isEmpty ? byNumber : byLine),
                                      name: VRRBoard.lineKey(byNumber), destination: nil),
                onwardLocations: nil, infos: nil, platform: live ? now : nil, plannedPlatform: plan)
        })
    }

    /// Wie `VRRBoard.match`, mit Rückfall: Fährt zur Minute nur ein Zug, ist er es.
    static func match(_ board: VRRBoard, line: String, planned: Date) -> VRRBoard.Event? {
        if let hit = board.match(line: line, planned: planned, headsign: nil, stopId: nil) { return hit }
        let sameTime = board.events.filter { abs($0.departureTimePlanned.timeIntervalSince(planned)) <= 60 }
        return sameTime.count == 1 ? sameTime[0] : nil
    }

    static func body(dhid: String, from start: Date, to end: Date) -> Data {
        let iso = ISO8601DateFormatter()
        let json: [String: Any] = [
            "stopPlaceOrStation": ["dhids": [dhid]],
            "timeWindow": ["timeStart": iso.string(from: start), "timeEnd": iso.string(from: end)],
            "maxViaStops": 0, "maxEntriesPerTransportType": 25, "languages": ["deu"],
            "includeLineColours": false, "includePlatformAccessibility": false
        ]
        return (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
    }
}

actor DBLive {
    static let shared = DBLive()
    static let url = URL(string: "https://apis.deutschebahn.com/db-api-marketplace/apis/open-boards/v1/departures")!
    static let arrivalsURL = URL(string: "https://apis.deutschebahn.com/db-api-marketplace/apis/open-boards/v1/arrivals")!
    static let idKey = "aabsin.db.id"
    static let secretKey = "aabsin.db.key"
    static let statusKey = "aabsin.db.status"
    static let acceptKey = "aabsin.db.accept"
    static let formats = ["application/vnd.de.db.ris+json", "application/json", "application/vnd.de.db.ris+json, application/json", "*/*"]

    private var cache: [String: (VRRBoard, Date)] = [:]

    private static var credentials: (id: String, key: String)? {
        let d = UserDefaults.standard
        guard let id = d.string(forKey: idKey)?.trimmingCharacters(in: .whitespaces), !id.isEmpty,
              let key = d.string(forKey: secretKey)?.trimmingCharacters(in: .whitespaces), !key.isEmpty else { return nil }
        return (id, key)
    }

    static var isConfigured: Bool { credentials != nil }

    private static func note(_ text: String) {
        UserDefaults.standard.set("\(Clock.time(Date())): \(text)", forKey: statusKey)
    }

    /// Abfahrten einer Haltestelle in einem Zeitfenster. Zwischengespeichert für 30 Sekunden.
    func board(stopId: String?, from start: Date, to end: Date, arrivals: Bool = false) async -> VRRBoard? {
        guard let auth = Self.credentials, let dhid = VRRBoard.stopArea(stopId) else { return nil }
        let key = "\(dhid)|\(Int(start.timeIntervalSince1970 / 1800))|\(arrivals)"
        if let (board, date) = cache[key], Date().timeIntervalSince(date) < 30 { return board }
        let body = OpenBoard.body(dhid: dhid, from: start, to: end)
        // Welches Antwortformat der Server will, ist nicht sicher dokumentiert: nacheinander probieren.
        let remembered = UserDefaults.standard.string(forKey: Self.acceptKey)
        let formats = ([remembered] + Self.formats.map { Optional($0) }).compactMap { $0 }
        var data = Data()
        var code = 0
        for format in Array(NSOrderedSet(array: formats)) as? [String] ?? formats {
            var request = URLRequest(url: arrivals ? Self.arrivalsURL : Self.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.httpMethod = "POST"
            request.setValue(auth.id, forHTTPHeaderField: "DB-Client-ID")
            request.setValue(auth.key, forHTTPHeaderField: "DB-Api-Key")
            request.setValue(format, forHTTPHeaderField: "Accept")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            guard let (answer, response) = try? await URLSession.shared.data(for: request) else {
                Self.note("keine Antwort")
                return nil
            }
            data = answer
            code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 { UserDefaults.standard.set(format, forKey: Self.acceptKey) }
            if code != 406 && code != 415 { break }
        }
        guard code == 200 else {
            let detail = String(decoding: data.prefix(160), as: UTF8.self)
                .replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            switch code {
            case 401, 403: Self.note("Client-ID oder Schlüssel falsch, oder OpenBoards nicht abonniert")
            case 429: Self.note("zu viele Abfragen, kurz warten")
            default: Self.note("Fehler \(code)" + (detail.isEmpty ? "" : ": \(detail)"))
            }
            return nil
        }
        guard let parsed = try? TransitAPI.decoder.decode(OpenBoard.self, from: data) else {
            Self.note("Antwort nicht lesbar")
            return nil
        }
        let board = parsed.board
        Self.note("\(board.events.count) Fahrten, \(board.events.filter(\.hasNews).count) davon live")
        cache[key] = (board, Date())
        return board
    }

    // MARK: Ergänzen

    func enrich(_ times: [StopTime]) async -> [StopTime] {
        guard Self.isConfigured else { return times }
        var result = times
        var boards: [String: VRRBoard] = [:]
        let now = Date()
        for (i, time) in times.enumerated() where !time.realTime && time.transitMode.isRail {
            guard let area = VRRBoard.stopArea(time.place.stopId) else { continue }
            if boards[area] == nil {
                guard boards.count < 3, let board = await board(stopId: area, from: now.addingTimeInterval(-1200),
                                                                to: now.addingTimeInterval(7200)) else { continue }
                boards[area] = board
            }
            if let event = boards[area].flatMap({ OpenBoard.match($0, line: time.lineName, planned: time.planned) }),
               event.hasNews {
                result[i] = time.adding(event)
            }
        }
        return result
    }

    func enrich(_ trips: [Itinerary], now: Date = Date()) async -> [Itinerary] {
        guard Self.isConfigured else { return trips }
        var boards: [String: VRRBoard] = [:]
        var result = trips
        for t in result.indices {
            for i in result[t].legs.indices {
                let leg = result[t].legs[i]
                guard leg.isTransit, leg.transitMode.isRail, !leg.realTime,
                      leg.endTime > now.addingTimeInterval(-900), let anchor = leg.anchorStop(at: now),
                      let planned = anchor.scheduledDeparture, planned < now.addingTimeInterval(5400),
                      let area = VRRBoard.stopArea(anchor.stopId) else { continue }
                let slot = "\(area)|\(Int(planned.timeIntervalSince1970 / 1800))"
                if boards[slot] == nil {
                    guard boards.count < 5, let board = await board(stopId: area, from: planned.addingTimeInterval(-900),
                                                                    to: planned.addingTimeInterval(2700)) else { continue }
                    boards[slot] = board
                }
                if let event = boards[slot].flatMap({ OpenBoard.match($0, line: leg.lineName, planned: planned) }),
                   event.hasNews {
                    result[t].legs[i] = leg.adding(event)
                }
            }
            result[t] = result[t].realigned()
        }
        return result
    }
}

extension DBLive {
    /// Holt fehlende Gleise einer Zugfahrt Halt für Halt bei der DB. Höchstens 20 Abfragen.
    func fillTracks(_ trip: Itinerary) async -> Itinerary {
        guard Self.isConfigured else { return trip }
        var copy = trip
        var asked = 0
        for i in copy.legs.indices where copy.legs[i].isTransit && copy.legs[i].transitMode.isRail {
            let leg = copy.legs[i]
            func fill(_ stop: StopPlace, last: Bool) async -> StopPlace {
                guard stop.missesTrack, asked < 20,
                      let planned = last ? stop.scheduledArrival ?? stop.scheduledDeparture
                                         : stop.scheduledDeparture ?? stop.scheduledArrival else { return stop }
                asked += 1
                guard let board = await board(stopId: stop.stopId, from: planned.addingTimeInterval(-600),
                                              to: planned.addingTimeInterval(1800), arrivals: last),
                      let event = OpenBoard.match(board, line: leg.lineName, planned: planned),
                      let track = event.platform ?? event.plannedPlatform else { return stop }
                var filled = stop
                filled.track = track
                filled.scheduledTrack = event.plannedPlatform ?? track
                return filled
            }
            copy.legs[i].from = await fill(leg.from, last: false)
            var middle: [StopPlace] = []
            for stop in leg.intermediateStops ?? [] { middle.append(await fill(stop, last: false)) }
            copy.legs[i].intermediateStops = leg.intermediateStops == nil ? nil : middle
            copy.legs[i].to = await fill(leg.to, last: true)
        }
        return copy
    }
}

/// Alle Echtzeit-Ergänzungen nacheinander: erst VRR, dann Deutsche Bahn.
enum LiveData {
    static func enrich(_ trips: [Itinerary], now: Date = Date()) async -> [Itinerary] {
        await DBLive.shared.enrich(await VRRLive.shared.enrich(trips, now: now), now: now)
    }

    static func enrich(_ trip: Itinerary) async -> Itinerary { await enrich([trip])[0] }

    /// Wie `enrich`, holt aber zusätzlich alle fehlenden Gleise. Für den Fahrtverlauf.
    static func enrichFully(_ trip: Itinerary) async -> Itinerary {
        await DBLive.shared.fillTracks(await enrich(trip))
    }

    static func enrich(_ times: [StopTime], near point: GeoPoint?, now: Date = Date()) async -> [StopTime] {
        await DBLive.shared.enrich(await VRRLive.shared.enrich(times, near: point, now: now))
    }
}

// MARK: Aufzüge und Rolltreppen an DB-Bahnhöfen (FaSta, kostenlos)

struct FaStaFacility: Decodable, Sendable {
    var equipmentnumber: Int?
    var type: String?
    var description: String?
    var geocoordX: Double?
    var geocoordY: Double?
    var state: String?
    var stateExplanation: String?

    var status: LiftStatus {
        let isLift = type == "ELEVATOR"
        let condition: LiftStatus.Condition
        switch state {
        case "ACTIVE": condition = .working
        case "INACTIVE": condition = .broken
        default: condition = .unknown
        }
        var detail = description ?? ""
        if condition == .broken, let why = stateExplanation, !why.isEmpty, why != detail {
            detail += detail.isEmpty ? why : " (\(why))"
        }
        return LiftStatus(id: "db-\(equipmentnumber ?? 0)", title: isLift ? "Aufzug" : "Rolltreppe",
                          detail: detail, condition: condition, isLift: isLift)
    }

    /// Rechteck um einen Punkt: Länge West, Breite Süd, Länge Ost, Breite Nord.
    static func url(around p: GeoPoint) -> URL {
        let f = { (v: Double) in String(format: "%.5f", locale: Locale(identifier: "en_US_POSIX"), v) }
        let area = [f(p.lon - 0.005), f(p.lat - 0.003), f(p.lon + 0.005), f(p.lat + 0.003)].joined(separator: ",")
        var c = URLComponents(string: "https://apis.deutschebahn.com/db-api-marketplace/apis/fasta/v2/facilities")!
        c.queryItems = [URLQueryItem(name: "area", value: area)]
        return c.url!
    }
}

extension DBLive {
    static let liftStatusKey = "aabsin.db.lifts"

    /// Nil, wenn kein Schlüssel eingetragen ist oder die Abfrage scheitert.
    func lifts(around point: GeoPoint) async -> [LiftStatus]? {
        let d = UserDefaults.standard
        guard let id = d.string(forKey: Self.idKey), !id.isEmpty,
              let key = d.string(forKey: Self.secretKey), !key.isEmpty else { return nil }
        var request = URLRequest(url: FaStaFacility.url(around: point), cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 10)
        request.setValue(id.trimmingCharacters(in: .whitespaces), forHTTPHeaderField: "DB-Client-Id")
        request.setValue(key.trimmingCharacters(in: .whitespaces), forHTTPHeaderField: "DB-Api-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let note = { (text: String) in d.set("\(Clock.time(Date())): \(text)", forKey: Self.liftStatusKey) }
        guard let (data, response) = try? await URLSession.shared.data(for: request) else {
            note("keine Antwort")
            return nil
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            note(code == 401 || code == 403 ? "FaSta nicht abonniert oder Schlüssel falsch" : "Fehler \(code)")
            return nil
        }
        guard let found = try? JSONDecoder().decode([FaStaFacility].self, from: data) else {
            note("Antwort nicht lesbar")
            return nil
        }
        note("verbunden, \(found.count) Anlagen in der Nähe")
        return found.map(\.status).sorted { ($0.isLift ? 0 : 1, $0.detail) < ($1.isLift ? 0 : 1, $1.detail) }
    }
}
