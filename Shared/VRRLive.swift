import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Ergänzt Echtzeitdaten aus dem OpenService des VRR, wo Transitous nur den Fahrplan kennt.
// Regeln: https://www.opendata-oepnv.de/ht/de/organisation/verkehrsverbuende/vrr/openvrr/api

// MARK: Antwort der Schnittstelle (EFA, rapidJSON)

struct VRRBoard: Decodable, Sendable {
    struct Location: Decodable, Sendable {
        struct Properties: Decodable, Sendable {
            var platform: String?
            var platformName: String?
            var plannedPlatformName: String?
        }
        var id: String?
        var properties: Properties?
        var name: String?
        var arrivalTimePlanned: Date?
        var arrivalTimeEstimated: Date?
        var departureTimePlanned: Date?
        var departureTimeEstimated: Date?
    }

    struct Destination: Decodable, Sendable { var name: String? }

    struct Transportation: Decodable, Sendable {
        var number: String?
        var name: String?
        var destination: Destination?
    }

    /// Meldungen kommen je nach Server flach oder in `infoLinks` verpackt.
    struct Info: Decodable, Sendable {
        struct Part: Decodable, Sendable {
            var title: String?
            var subtitle: String?
            var urlText: String?
            var content: String?
        }
        var title: String?
        var subtitle: String?
        var urlText: String?
        var content: String?
        var infoLinks: [Part]?

        var parts: [Part] {
            if let infoLinks, !infoLinks.isEmpty { return infoLinks }
            return [Part(title: title, subtitle: subtitle, urlText: urlText, content: content)]
        }
    }

    struct Event: Decodable, Sendable {
        var location: Location?
        var departureTimePlanned: Date
        var departureTimeEstimated: Date?
        var isCancelled: Bool?
        var realtimeStatus: [String]?
        var transportation: Transportation?
        var onwardLocations: [Location]?
        var previousLocations: [Location]?
        var infos: [Info]?
        /// Neues Gleis, nur bei der Deutschen Bahn bekannt.
        var platform: String?
        /// Geplantes Gleis laut DB, auch ohne Live-Daten.
        var plannedPlatform: String? = nil

        var cancelled: Bool {
            isCancelled == true || (realtimeStatus ?? []).contains { $0 == "TRIP_CANCELLED" || $0 == "DEPARTURE_CANCELLED" }
        }
        /// Nil heißt: Auch der VRR hat für diese Fahrt keine Echtzeitdaten.
        var delay: TimeInterval? { departureTimeEstimated?.timeIntervalSince(departureTimePlanned) }
        var hasNews: Bool { cancelled || delay != nil }
    }

    /// Einzelne unlesbare Einträge werden übersprungen.
    private struct Lenient: Decodable {
        var event: Event?
        init(from decoder: Decoder) throws { event = try? Event(from: decoder) }
    }

    private enum CodingKeys: String, CodingKey { case stopEvents }

    var events: [Event]

    init(events: [Event]) { self.events = events }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        events = (try c.decodeIfPresent([Lenient].self, forKey: .stopEvents) ?? []).compactMap(\.event)
    }

    // MARK: Zuordnung

    /// „Bus 683“ und „683“, „S 1“ und „S1“ sind dieselbe Linie.
    static func lineKey(_ text: String) -> String {
        var key = text.uppercased().filter { $0.isLetter || $0.isNumber }
        for prefix in ["OBUS", "BUS", "TRAM", "STR"] where key.hasPrefix(prefix) {
            let rest = key.dropFirst(prefix.count)
            if rest.first?.isNumber == true { key = String(rest) }
        }
        return key
    }

    /// Haltestelle ohne Steig, z. B. „de:05122:1234“ aus „de-DELFI_de:05122:1234:0:2“.
    /// „Gleis 12“, „U-Bahn Gleis 2“ oder „Bstg. 3“ werden zu „12“, „2“, „3“.
    static func cleanPlatform(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        // „Gleis Gl. 1“ hat zwei Vorsilben, deshalb so lange kürzen, bis nichts mehr passt.
        var changed = true
        while changed {
            changed = false
            for word in ["Gleis", "Bussteig", "Bstg.", "Steig", "Bahnsteig", "Platform", "Gl.", "Gl"] {
                if let range = text.range(of: word + " ", options: [.backwards, .caseInsensitive]) {
                    text = String(text[range.upperBound...])
                    changed = true
                }
            }
        }
        text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    static func stopArea(_ id: String?) -> String? {
        platform(id).map { $0.split(separator: ":").prefix(3).joined(separator: ":") }
    }

    private static func platform(_ id: String?) -> String? {
        guard let id, let range = id.range(of: "[a-z]{2}:[0-9]{5}:[0-9]+", options: .regularExpression) else { return nil }
        return String(id[range.lowerBound...])
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 })
    }

    func match(line: String, planned: Date, headsign: String?, stopId: String?) -> Event? {
        let key = Self.lineKey(line)
        let found = events.filter {
            let t = $0.transportation
            return abs($0.departureTimePlanned.timeIntervalSince(planned)) <= 75
                && [t?.number, t?.name].contains { $0.map { Self.lineKey($0) == key } ?? false }
        }
        guard found.count > 1 else { return found.first }

        // Beide Richtungen zur selben Minute: erst das Ziel, dann der Steig entscheidet.
        let target = Self.words(headsign ?? "")
        let own = Self.platform(stopId)
        let scored = found.map { event -> (event: Event, score: Int) in
            let common = Self.words(event.transportation?.destination?.name ?? "").intersection(target).count
            let samePlatform = own != nil && own == Self.platform(event.location?.id)
            return (event, common * 2 + (samePlatform ? 3 : 0))
        }
        let best = scored.map(\.score).max() ?? 0
        let winners = scored.filter { $0.score == best }
        if winners.count == 1 { return winners[0].event }
        // Nicht unterscheidbar: nur übernehmen, wenn alle dasselbe melden.
        let first = winners[0].event
        return winners.allSatisfy { $0.event.delay == first.delay && $0.event.cancelled == first.cancelled } ? first : nil
    }
}

// MARK: Übernahme in die eigenen Daten

extension VRRBoard.Location {
    var track: String? { VRRBoard.cleanPlatform(properties?.platformName ?? properties?.platform) }
    var plannedTrack: String? { VRRBoard.cleanPlatform(properties?.plannedPlatformName) }
}

extension StopPlace {
    /// Übernimmt ein Gleis, falls die eigene Quelle keins kennt.
    func fillingTrack(from place: VRRBoard.Location?) -> StopPlace {
        guard displayTrack == nil, let place, let track = place.track ?? place.plannedTrack else { return self }
        var copy = self
        copy.track = track
        copy.scheduledTrack = place.plannedTrack ?? track
        return copy
    }

    var missesTrack: Bool { displayTrack == nil }
}

extension StopTime {
    func fillingTrack(from event: VRRBoard.Event) -> StopTime {
        var copy = self
        copy.place = place.fillingTrack(from: event.location)
        return copy
    }

    func adding(_ event: VRRBoard.Event) -> StopTime {
        var copy = self
        if event.cancelled { copy.cancelled = true }
        if let delay = event.delay { copy.place.departure = planned.addingTimeInterval(delay) }
        if let platform = event.platform { copy.place.track = platform }
        copy.realTime = true
        return copy
    }
}

extension Leg {
    var missesTracks: Bool { allStops.contains(where: \.missesTrack) }

    /// Gleise aller Halte aus der VRR-Antwort, auch für schon passierte Halte.
    func fillingTracks(from event: VRRBoard.Event, anchor: StopPlace) -> Leg {
        let places = (event.previousLocations ?? []) + [event.location].compactMap { $0 } + (event.onwardLocations ?? [])
        func fill(_ stop: StopPlace) -> StopPlace {
            guard stop.missesTrack else { return stop }
            if stop == anchor, let own = event.location { return stop.fillingTrack(from: own) }
            let hit = places.first { place in
                guard let planned = place.departureTimePlanned ?? place.arrivalTimePlanned,
                      let own = stop.scheduledDeparture ?? stop.scheduledArrival,
                      abs(planned.timeIntervalSince(own)) <= 75 else { return false }
                guard let a = VRRBoard.stopArea(place.id), let b = VRRBoard.stopArea(stop.stopId) else { return true }
                return a == b
            }
            return stop.fillingTrack(from: hit)
        }
        var leg = self
        leg.from = fill(from)
        leg.intermediateStops = intermediateStops?.map(fill)
        leg.to = fill(to)
        return leg
    }

    /// Halt, an dem das Fahrzeug nach Fahrplan als Nächstes abfährt.
    func anchorStop(at now: Date) -> StopPlace? {
        let stops = allStops
        return stops.first { ($0.scheduledDeparture ?? .distantPast) > now.addingTimeInterval(-60) }
            ?? stops.last { $0.scheduledDeparture != nil }
    }

    func adding(_ event: VRRBoard.Event) -> Leg {
        var leg = self
        leg.realTime = true
        if event.cancelled { leg.cancelled = true }
        if let platform = event.platform, leg.from.scheduledDeparture == leg.anchorStop(at: Date())?.scheduledDeparture {
            leg.from.track = platform
        }
        guard let delay = event.delay else { return leg }

        let onward = event.onwardLocations ?? []
        func update(_ stop: StopPlace) -> StopPlace {
            var copy = stop
            // Spätere Halte haben oft eine eigene Prognose, sonst gilt die aktuelle Verspätung.
            let live = onward.first { place in
                guard let planned = place.arrivalTimePlanned ?? place.departureTimePlanned,
                      let own = stop.scheduledArrival ?? stop.scheduledDeparture,
                      abs(planned.timeIntervalSince(own)) <= 75 else { return false }
                guard let a = VRRBoard.stopArea(place.id), let b = VRRBoard.stopArea(stop.stopId) else { return true }
                return a == b
            }
            if let planned = stop.scheduledDeparture {
                copy.departure = live?.departureTimeEstimated ?? planned.addingTimeInterval(delay)
            }
            if let planned = stop.scheduledArrival {
                copy.arrival = live?.arrivalTimeEstimated ?? live?.departureTimeEstimated
                    ?? planned.addingTimeInterval(delay)
            }
            return copy
        }

        leg.from = update(from)
        leg.intermediateStops = intermediateStops?.map(update)
        leg.to = update(to)
        leg.startTime = leg.from.departure ?? scheduledStartTime.addingTimeInterval(delay)
        leg.endTime = max(leg.startTime, leg.to.arrival ?? scheduledEndTime.addingTimeInterval(delay))
        leg.duration = Int(leg.endTime.timeIntervalSince(leg.startTime))
        return leg
    }
}

// MARK: Abfragen

struct VRRLive: Sendable {
    static let shared = VRRLive()
    static let base = "https://openservice-test.vrr.de/openservice/XML_DM_REQUEST"

    /// Grob NRW. Außerhalb wird der VRR nicht gefragt.
    static func covers(_ point: GeoPoint) -> Bool {
        (50.5...52.1).contains(point.lat) && (5.8...8.2).contains(point.lon)
    }

    /// Kennung der Haltestelle für die Anfrage, notfalls über die Koordinate.
    static func queryKey(_ stop: StopPlace) -> String? {
        guard covers(stop.coordinate) else { return nil }
        return VRRBoard.stopArea(stop.stopId)
            ?? String(format: "%.5f:%.5f:WGS84[DD.ddddd]", locale: Locale(identifier: "en_US_POSIX"), stop.lon, stop.lat)
    }

    private static func berlin(_ date: Date, _ format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Europe/Berlin")
        f.dateFormat = format
        return f.string(from: date)
    }

    static func url(key: String, from date: Date, count: Int, stops: Bool) -> URL {
        var c = URLComponents(string: base)!
        c.queryItems = [
            URLQueryItem(name: "outputFormat", value: "rapidJSON"),
            URLQueryItem(name: "language", value: "de"),
            URLQueryItem(name: "mode", value: "direct"),
            URLQueryItem(name: "type_dm", value: key.contains("WGS84") ? "coord" : "any"),
            URLQueryItem(name: "name_dm", value: key),
            URLQueryItem(name: "useRealtime", value: "1"),
            URLQueryItem(name: "itdDate", value: berlin(date, "yyyyMMdd")),
            URLQueryItem(name: "itdTime", value: berlin(date, "HHmm")),
            URLQueryItem(name: "limit", value: String(count))
        ] + (stops ? [URLQueryItem(name: "includeCompleteStopSeq", value: "1")] : [])
        return c.url!
    }

    /// Nil bei Fehlern: Dann bleiben die bisherigen Daten einfach stehen.
    func board(key: String, from date: Date, count: Int, stops: Bool) async -> VRRBoard? {
        var request = URLRequest(url: Self.url(key: key, from: date, count: count, stops: stops),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue(TransitAPI.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request) else {
            if !Task.isCancelled { Self.note("keine Antwort") }
            return nil
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            Self.note("Fehler \(code)")
            return nil
        }
        guard let board = try? TransitAPI.decoder.decode(VRRBoard.self, from: data) else {
            Self.note("Antwort nicht lesbar")
            return nil
        }
        Self.note("\(board.events.count) Fahrten, \(board.events.filter(\.hasNews).count) davon live")
        return board
    }

    // MARK: Status für die Einstellungen

    static let statusKey = "aabsin.vrr.status"
    static let matchKey = "aabsin.vrr.match"

    private static func note(_ text: String) {
        UserDefaults.standard.set("\(Clock.time(Date())): \(text)", forKey: statusKey)
    }

    private func boards(_ wanted: [String: Date], count: Int, stops: Bool) async -> [String: VRRBoard] {
        await withTaskGroup(of: (String, VRRBoard?).self) { group in
            for (key, date) in wanted {
                group.addTask { (key, await board(key: key, from: date, count: count, stops: stops)) }
            }
            var result: [String: VRRBoard] = [:]
            for await (key, board) in group { if let board { result[key] = board } }
            return result
        }
    }

    // MARK: Abfahrten

    func enrich(_ times: [StopTime], near origin: GeoPoint?, now: Date = Date()) async -> [StopTime] {
        var nearest: [String: Double] = [:]
        var wanted: [String: Date] = [:]
        for time in times where !time.realTime || time.place.missesTrack {
            guard let key = Self.queryKey(time.place) else { continue }
            wanted[key] = min(wanted[key] ?? .distantFuture, time.planned.addingTimeInterval(-60))
            let distance = origin.map { $0.distance(to: time.place.coordinate) } ?? 0
            nearest[key] = min(nearest[key] ?? .greatestFiniteMagnitude, distance)
        }
        let keys = wanted.keys.sorted { (nearest[$0]!, $0) < (nearest[$1]!, $1) }.prefix(4)
        let found = await boards(wanted.filter { keys.contains($0.key) }, count: 80, stops: false)
        let merged = Self.merge(times, found)
        let open = times.filter { !$0.realTime }.count
        if !found.isEmpty {
            let added = open - merged.filter { !$0.realTime }.count
            UserDefaults.standard.set("\(added) von \(open) Abfahrten ergänzt", forKey: Self.matchKey)
        }
        return merged
    }

    static func merge(_ times: [StopTime], _ boards: [String: VRRBoard]) -> [StopTime] {
        times.map { time in
            guard !time.realTime || time.place.missesTrack, let key = queryKey(time.place),
                  let event = boards[key]?.match(line: time.lineName, planned: time.planned,
                                                 headsign: time.headsign, stopId: time.place.stopId)
            else { return time }
            let live = !time.realTime && event.hasNews ? time.adding(event) : time
            return live.fillingTrack(from: event)
        }
    }

    // MARK: Verbindungen

    func enrich(_ trips: [Itinerary], now: Date = Date()) async -> [Itinerary] {
        var wanted: [String: Date] = [:]
        for leg in trips.flatMap(\.legs) {
            guard let (key, date) = Self.request(for: leg, now: now) else { continue }
            wanted[key] = min(wanted[key] ?? .distantFuture, date)
        }
        guard !wanted.isEmpty else { return trips }
        let soonest = Set(wanted.sorted { ($0.value, $0.key) < ($1.value, $1.key) }.prefix(8).map(\.key))
        let found = await boards(wanted.filter { soonest.contains($0.key) }, count: 50, stops: true)
        return trips.map { Self.merge($0, found, now: now) }
    }

    func enrich(_ trip: Itinerary, now: Date = Date()) async -> Itinerary {
        await enrich([trip], now: now)[0]
    }

    private static func request(for leg: Leg, now: Date) -> (String, Date)? {
        guard leg.isTransit, !leg.realTime || leg.missesTracks, leg.endTime > now.addingTimeInterval(-900),
              let anchor = leg.anchorStop(at: now), let key = queryKey(anchor),
              let planned = anchor.scheduledDeparture, planned < now.addingTimeInterval(5400) else { return nil }
        return (key, planned.addingTimeInterval(-60))
    }

    static func merge(_ trip: Itinerary, _ boards: [String: VRRBoard], now: Date) -> Itinerary {
        var copy = trip
        for i in copy.legs.indices {
            let leg = copy.legs[i]
            guard let (key, _) = request(for: leg, now: now), let anchor = leg.anchorStop(at: now),
                  let planned = anchor.scheduledDeparture,
                  let event = boards[key]?.match(line: leg.lineName, planned: planned,
                                                 headsign: leg.headsign, stopId: anchor.stopId)
            else { continue }
            let live = !leg.realTime && event.hasNews ? leg.adding(event) : leg
            copy.legs[i] = live.fillingTracks(from: event, anchor: anchor)
        }
        return copy.realigned()
    }
}

extension Itinerary {
    /// Behält die letzte bekannte Prognose, wenn eine Quelle kurz ausfällt.
    func keepingLive(from previous: Itinerary) -> Itinerary {
        guard legs.count == previous.legs.count else { return self }
        var copy = self
        for i in legs.indices where !legs[i].realTime && previous.legs[i].realTime
            && legs[i].tripId == previous.legs[i].tripId {
            copy.legs[i] = previous.legs[i]
        }
        return copy.realigned()
    }
}
