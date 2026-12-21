import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum TransitError: LocalizedError {
    case offline, busy, badResponse, server(Int)

    var errorDescription: String? {
        switch self {
        case .offline: return "Keine Internetverbindung. Prüfe dein Netz und versuche es erneut."
        case .busy: return "Der Fahrplandienst ist gerade überlastet. Versuche es in einer Minute erneut."
        case .badResponse: return "Die Antwort des Fahrplandienstes war nicht lesbar."
        case .server(let code): return "Der Fahrplandienst meldet einen Fehler (\(code))."
        }
    }
}

/// Zugriff auf Transitous, siehe https://transitous.org/api/
struct TransitAPI: Sendable {
    static let shared = TransitAPI()
    static let host = "api.transitous.org"

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = parseDate(text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                        debugDescription: "Unbekanntes Datum: \(text)"))
            }
            return date
        }
        return d
    }()

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static func parseDate(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let d = plain.date(from: text) { return d }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fractional.date(from: text) { return d }
        // Form ohne Sekunden, z. B. 2026-12-16T10:00Z
        let short = DateFormatter()
        short.locale = Locale(identifier: "en_US_POSIX")
        short.dateFormat = "yyyy-MM-dd'T'HH:mmXXXXX"
        return short.date(from: text)
    }

    /// Transitous verlangt App-Name, Version und einen Kontakt.
    static let userAgent: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "1.0"
        let repo = info["AabsinRepository"] as? String ?? ""
        let contact = repo.contains("/") ? "https://github.com/\(repo)" : "privat"
        return "Aabsin/\(version) (\(contact))"
    }()

    static func url(_ path: String, _ items: [(String, String?)]) -> URL {
        var c = URLComponents()
        c.scheme = "https"
        c.host = host
        c.path = path
        c.queryItems = items.compactMap { key, value in value.map { URLQueryItem(name: key, value: $0) } }
        // "+" würde der Server als Leerzeichen lesen.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }

    func get<T: Decodable>(_ url: URL, as type: T.Type) async throws -> T {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw error.code == .timedOut ? TransitError.busy : TransitError.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200: break
        case 429, 502, 503, 504: throw TransitError.busy
        default: throw TransitError.server(status)
        }
        do {
            return try Self.decoder.decode(T.self, from: data)
        } catch {
            throw TransitError.badResponse
        }
    }

    static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    // MARK: Abfragen

    static func planURL(from: String, to: String, time: TimeChoice, modes: [String]?, cursor: String?,
                        count: Int, pace: WalkPace = .normal, via: String? = nil, viaStay: Int = 0) -> URL {
        var date: Date?
        var arriveBy = false
        switch time {
        case .now: break
        case .depart(let d): date = d
        case .arrive(let d): date = d; arriveBy = true
        }
        return url("/api/v5/plan", [
            ("fromPlace", from), ("toPlace", to),
            ("time", date.map(iso)),
            ("arriveBy", arriveBy ? "true" : "false"),
            ("numItineraries", String(count)),
            ("transitModes", modes?.joined(separator: ",")),
            ("via", via),
            ("viaMinimumStay", via != nil && viaStay > 0 ? String(viaStay) : nil),
            ("pedestrianSpeed", pace.speed),
            ("additionalTransferTime", pace.extraTransfer),
            ("language", "de"),
            ("pageCursor", cursor)
        ])
    }

    func plan(from: String, to: String, time: TimeChoice = .now, modes: [String]?,
              cursor: String? = nil, count: Int = 6, pace: WalkPace = .normal,
              via: String? = nil, viaStay: Int = 0) async throws -> PlanResponse {
        try await get(Self.planURL(from: from, to: to, time: time, modes: modes,
                                   cursor: cursor, count: count, pace: pace,
                                   via: via, viaStay: viaStay), as: PlanResponse.self)
    }

    func search(_ text: String, near: GeoPoint?, stopsOnly: Bool = false) async throws -> [SavedPlace] {
        let matches = try await get(Self.url("/api/v1/geocode", [
            ("text", text), ("language", "de"),
            ("type", stopsOnly ? "STOP" : nil),
            ("place", near.map { "\($0.lat),\($0.lon)" })
        ]), as: [GeocodeMatch].self)
        var seen = Set<String>()
        return matches.map(\.savedPlace).filter { seen.insert($0.id).inserted }
    }

    func departures(stopId: String, count: Int = 30, includeDeparted: Bool = false) async throws -> [StopTime] {
        let times = try await get(Self.url("/api/v5/stoptimes", [
            ("stopId", stopId), ("n", String(count + 15)), ("time", Self.lookback), ("language", "de")
        ]), as: StopTimesResponse.self).stopTimes
        return await Self.live(times, near: nil, includeDeparted: includeDeparted)
    }

    /// Etwas früher beginnen, sonst fehlen verspätete Busse, deren Planzeit schon vorbei ist.
    private static var lookback: String { iso(Date().addingTimeInterval(-15 * 60)) }

    private static func live(_ times: [StopTime], near point: GeoPoint?, includeDeparted: Bool) async -> [StopTime] {
        let now = Date()
        return await LiveData.enrich(times, near: point, now: now)
            .filter { $0.departure > now.addingTimeInterval(includeDeparted ? -900 : -30) }
            .sorted { $0.departure < $1.departure }
    }

    func departures(around point: GeoPoint, radius: Int, count: Int = 60,
                    includeDeparted: Bool = false) async throws -> [StopTime] {
        do {
            let times = try await get(Self.url("/api/v5/stoptimes", [
                ("center", "\(point.lat),\(point.lon)"), ("radius", String(radius)),
                ("n", String(count + 30)), ("time", Self.lookback), ("language", "de")
            ]), as: StopTimesResponse.self).stopTimes
            return await Self.live(times, near: point, includeDeparted: includeDeparted)
        } catch TransitError.server {
            // Ersatzweg: nächste Haltestellen suchen und einzeln abfragen.
            let stops = try await get(Self.url("/api/v1/reverse-geocode", [
                ("place", "\(point.lat),\(point.lon)"), ("type", "STOP")
            ]), as: [GeocodeMatch].self)
            return try await withThrowingTaskGroup(of: [StopTime].self) { group in
                for stop in stops.prefix(4) {
                    group.addTask { try await departures(stopId: stop.id, count: 12) }
                }
                var all: [StopTime] = []
                for try await part in group { all += part }
                return all
            }
        }
    }

    func trip(_ tripId: String) async throws -> Itinerary {
        try await get(Self.url("/api/v5/trip", [("tripId", tripId), ("language", "de")]), as: Itinerary.self)
    }
}
