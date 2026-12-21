import Foundation

// MARK: - Antworten der MOTIS-Schnittstelle (Transitous)

struct StopPlace: Codable, Hashable, Sendable {
    var name: String
    var stopId: String?
    var lat: Double
    var lon: Double
    var arrival: Date?
    var departure: Date?
    var scheduledArrival: Date?
    var scheduledDeparture: Date?
    var track: String?
    var scheduledTrack: String?
    var cancelled: Bool?
    var alerts: [ServiceAlert]?

    var coordinate: GeoPoint { GeoPoint(lat: lat, lon: lon) }
    var displayTrack: String? { (track ?? scheduledTrack).flatMap { $0.isEmpty ? nil : $0 } }
    var trackChanged: Bool {
        guard let track, let scheduledTrack, !scheduledTrack.isEmpty else { return false }
        return track != scheduledTrack
    }
}

struct ServiceAlert: Codable, Hashable, Sendable {
    var headerText: String?
    var descriptionText: String?
}

struct LegGeometry: Codable, Hashable, Sendable {
    var points: String
    var precision: Int?
}

struct Leg: Codable, Hashable, Sendable {
    var mode: String
    var from: StopPlace
    var to: StopPlace
    var duration: Int
    var startTime: Date
    var endTime: Date
    var scheduledStartTime: Date
    var scheduledEndTime: Date
    var realTime: Bool
    var distance: Double?
    var headsign: String?
    var routeColor: String?
    var routeTextColor: String?
    var agencyName: String?
    var tripId: String?
    var routeShortName: String?
    var displayName: String?
    var cancelled: Bool?
    var intermediateStops: [StopPlace]?
    var alerts: [ServiceAlert]?
    var legGeometry: LegGeometry?

    var transitMode: TransitMode { TransitMode(api: mode) }
    var isTransit: Bool { transitMode != .walk }
    var isCancelled: Bool { cancelled == true || from.cancelled == true || to.cancelled == true }
    var lineName: String { LineText.name(display: displayName, short: routeShortName, mode: transitMode) }
    var departureDelay: Int { Clock.delayMinutes(actual: startTime, planned: scheduledStartTime) }
    var arrivalDelay: Int { Clock.delayMinutes(actual: endTime, planned: scheduledEndTime) }
    /// Alle Halte der Teilstrecke, inklusive Ein- und Ausstieg.
    var allStops: [StopPlace] { [from] + (intermediateStops ?? []) + [to] }
}

struct Itinerary: Codable, Hashable, Sendable {
    var duration: Int
    var startTime: Date
    var endTime: Date
    var transfers: Int
    var legs: [Leg]

    var transitLegs: [Leg] { legs.filter(\.isTransit) }
    var isCancelled: Bool { transitLegs.contains(where: \.isCancelled) }
    var hasRealTime: Bool { transitLegs.contains(where: \.realTime) }
}

struct PlanResponse: Decodable, Sendable {
    var itineraries: [Itinerary]
    var direct: [Itinerary]?
    var previousPageCursor: String?
    var nextPageCursor: String?
}

struct StopTime: Codable, Hashable, Sendable, Identifiable {
    var place: StopPlace
    var mode: String
    var realTime: Bool
    var headsign: String?
    var routeColor: String?
    var routeTextColor: String?
    var tripId: String
    var routeShortName: String?
    var displayName: String?
    var cancelled: Bool?
    var tripCancelled: Bool?

    var transitMode: TransitMode { TransitMode(api: mode) }
    var lineName: String { LineText.name(display: displayName, short: routeShortName, mode: transitMode) }
    var departure: Date { place.departure ?? place.scheduledDeparture ?? .distantPast }
    var planned: Date { place.scheduledDeparture ?? departure }
    var delay: Int { Clock.delayMinutes(actual: departure, planned: planned) }
    var isCancelled: Bool { cancelled == true || tripCancelled == true || place.cancelled == true }
    var id: String { "\(tripId)|\(planned.timeIntervalSince1970)|\(place.stopId ?? place.name)" }
}

struct StopTimesResponse: Decodable, Sendable {
    var stopTimes: [StopTime]
}

struct GeocodeMatch: Decodable, Sendable {
    struct Area: Decodable, Sendable {
        var name: String
        var `default`: Bool?
        var adminLevel: Double?
    }
    var type: String
    var name: String
    var id: String
    var lat: Double
    var lon: Double
    var street: String?
    var houseNumber: String?
    var zip: String?
    var areas: [Area]?

    var savedPlace: SavedPlace {
        let city = (areas?.first { $0.default == true } ?? areas?.first)?.name
        let kind: SavedPlace.Kind = type == "STOP" ? .stop : (type == "ADDRESS" ? .address : .poi)
        var title = name
        if kind == .address, let street, !street.isEmpty {
            title = [street, houseNumber].compactMap { $0 }.joined(separator: " ")
        }
        let town = [zip, city].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        return SavedPlace(name: title, detail: town, lat: lat, lon: lon, kind: kind,
                          stopId: kind == .stop ? id : nil)
    }
}

// MARK: - Eigene Typen

struct GeoPoint: Codable, Hashable, Sendable {
    var lat: Double
    var lon: Double

    func distance(to other: GeoPoint) -> Double {
        let r = 6_371_000.0
        let dLat = (other.lat - lat) * .pi / 180
        let dLon = (other.lon - lon) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(lat * .pi / 180) * cos(other.lat * .pi / 180) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(a)))
    }

    /// Geschätzte Gehzeit in Sekunden (Luftlinie mit Umwegzuschlag, 4,5 km/h).
    func walkingSeconds(to other: GeoPoint) -> TimeInterval { distance(to: other) * 1.3 / 1.25 }
}

struct SavedPlace: Codable, Hashable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable { case stop, address, poi }
    var name: String
    var detail: String
    var lat: Double
    var lon: Double
    var kind: Kind
    var stopId: String?

    var id: String { stopId ?? "\(name)|\(lat),\(lon)" }
    var point: GeoPoint { GeoPoint(lat: lat, lon: lon) }
    var apiValue: String { stopId ?? "\(lat),\(lon)" }
    var symbol: String {
        switch kind {
        case .stop: return "tram.fill"
        case .address: return "mappin.circle.fill"
        case .poi: return "star.circle.fill"
        }
    }
}

enum Endpoint: Codable, Hashable, Sendable {
    case current
    case place(SavedPlace)

    var title: String {
        switch self {
        case .current: return "Aktueller Standort"
        case .place(let p): return p.name
        }
    }
}

struct RouteQuery: Codable, Hashable, Sendable, Identifiable {
    var from: Endpoint
    var to: Endpoint
    /// Optionaler Zwischenhalt, nur Haltestellen.
    var via: SavedPlace? = nil
    /// Mindestaufenthalt am Zwischenhalt in Minuten.
    var viaStay: Int? = nil

    var id: String { "\(from)>\(via?.id ?? "")>\(to)" }
    var title: String { "\(from.title) → \(to.title)" }
    var viaText: String? { via.map { "über \($0.name)" + ((viaStay ?? 0) > 0 ? ", \(viaStay!) min Aufenthalt" : "") } }
}

enum TimeChoice: Hashable, Sendable {
    case now
    case depart(Date)
    case arrive(Date)
}

enum TransitMode: String, Codable, Sendable {
    case walk, bus, tram, subway, suburban, regional, longDistance, ferry, lift, other

    init(api: String) {
        switch api {
        case "WALK", "BIKE", "CAR", "RENTAL", "CAR_PARKING", "CAR_DROPOFF": self = .walk
        case "BUS", "COACH": self = .bus
        case "TRAM", "CABLE_CAR": self = .tram
        case "SUBWAY": self = .subway
        case "SUBURBAN", "METRO": self = .suburban
        case "REGIONAL_RAIL", "REGIONAL_FAST_RAIL", "RAIL": self = .regional
        case "HIGHSPEED_RAIL", "LONG_DISTANCE", "NIGHT_RAIL": self = .longDistance
        case "FERRY": self = .ferry
        case "FUNICULAR", "AERIAL_LIFT", "AREAL_LIFT": self = .lift
        default: self = .other
        }
    }

    var symbol: String {
        switch self {
        case .walk: return "figure.walk"
        case .bus: return "bus.fill"
        case .tram: return "tram.fill"
        case .subway: return "tram.fill.tunnel"
        case .suburban, .regional, .longDistance: return "train.side.front.car"
        case .ferry: return "ferry.fill"
        case .lift: return "cablecar.fill"
        case .other: return "tram.fill"
        }
    }

    /// Farbe, falls der Fahrplan keine Linienfarbe liefert.
    var fallbackHex: String {
        switch self {
        case .walk: return "8A94A0"
        case .bus: return "8E3B9E"
        case .tram: return "D0312D"
        case .subway: return "1F63B5"
        case .suburban: return "2F8F46"
        case .regional: return "5B6572"
        case .longDistance: return "30363D"
        case .ferry: return "1385A8"
        case .lift: return "C4711B"
        case .other: return "5B6572"
        }
    }

    var isRail: Bool { self == .suburban || self == .regional || self == .longDistance }
    func trackLabel(_ track: String) -> String { (isRail ? "Gleis " : "Steig ") + track }

    /// Verkehrsmittel des Nahverkehrs, ohne IC, ICE, Nachtzug und Fernbus.
    static let localModes = ["TRAM", "SUBWAY", "FERRY", "BUS", "REGIONAL_RAIL", "SUBURBAN",
                             "FUNICULAR", "AERIAL_LIFT", "OTHER"]
}

enum LineText {
    static func name(display: String?, short: String?, mode: TransitMode) -> String {
        if mode == .walk { return "Fußweg" }
        for candidate in [display, short] {
            if let c = candidate?.trimmingCharacters(in: .whitespaces), !c.isEmpty { return c }
        }
        switch mode {
        case .bus: return "Bus"
        case .tram: return "Tram"
        case .subway: return "U"
        case .suburban: return "S"
        default: return "Bahn"
        }
    }
}

// MARK: - Zeit

enum Clock {
    static func delayMinutes(actual: Date, planned: Date) -> Int {
        Int((actual.timeIntervalSince(planned) / 60).rounded(.towardZero))
    }

    static func minutes(until date: Date, from now: Date) -> Int {
        Int((date.timeIntervalSince(now) / 60).rounded(.down))
    }

    private static let hm: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.timeZone = TimeZone(identifier: "Europe/Berlin")
        f.dateFormat = "HH:mm"
        return f
    }()

    static func time(_ date: Date) -> String { hm.string(from: date) }

    static func duration(seconds: Int) -> String {
        let m = max(0, Int((Double(seconds) / 60).rounded()))
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
    }

    static func countdown(to date: Date, now: Date) -> String {
        let m = minutes(until: date, from: now)
        if m <= 0 { return "jetzt" }
        return m < 60 ? "\(m) min" : time(date)
    }
}

// MARK: - Streckenverlauf

enum Polyline {
    static func decode(_ text: String, precision: Int) -> [GeoPoint] {
        let bytes = Array(text.utf8)
        let factor = pow(10.0, Double(precision))
        var index = 0
        var lat: Int64 = 0
        var lon: Int64 = 0
        var result: [GeoPoint] = []

        func next() -> Int64? {
            var shift: Int64 = 0
            var value: Int64 = 0
            while index < bytes.count {
                let b = Int64(bytes[index]) - 63
                index += 1
                guard b >= 0, shift < 60 else { return nil }
                value |= (b & 0x1f) << shift
                shift += 5
                if b < 0x20 { return (value & 1) != 0 ? ~(value >> 1) : (value >> 1) }
            }
            return nil
        }

        while index < bytes.count {
            guard let dLat = next(), let dLon = next() else { break }
            lat += dLat
            lon += dLon
            result.append(GeoPoint(lat: Double(lat) / factor, lon: Double(lon) / factor))
        }
        return result
    }
}

extension Leg {
    var path: [GeoPoint] {
        if let g = legGeometry, !g.points.isEmpty {
            let decoded = Polyline.decode(g.points, precision: g.precision ?? 6)
            if decoded.count > 1 { return decoded }
        }
        return allStops.map(\.coordinate)
    }
}

extension Leg {
    var colorHex: String { LineText.color(routeColor) ?? transitMode.fallbackHex }
    var textHex: String? { LineText.color(routeColor) == nil ? nil : LineText.color(routeTextColor) }
}

extension StopTime {
    var colorHex: String { LineText.color(routeColor) ?? transitMode.fallbackHex }
    var textHex: String? { LineText.color(routeColor) == nil ? nil : LineText.color(routeTextColor) }
}

extension LineText {
    /// Liefert sechs Hex-Stellen ohne Raute oder nil.
    static func color(_ raw: String?) -> String? {
        guard let hex = raw?.replacingOccurrences(of: "#", with: "").uppercased(),
              hex.count == 6, UInt32(hex, radix: 16) != nil else { return nil }
        return hex
    }

    static func rgb(_ hex: String) -> (r: Double, g: Double, b: Double) {
        let v = UInt32(hex, radix: 16) ?? 0x5B6572
        return (Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255)
    }

    /// Kontrast nach WCAG.
    static func contrast(_ a: String, _ b: String) -> Double {
        func lum(_ hex: String) -> Double {
            let c = rgb(hex)
            let f = { (x: Double) in x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b)
        }
        let (x, y) = (lum(a), lum(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// Textfarbe laut Fahrplan, sofern lesbar, sonst Schwarz oder Weiß.
    static func readableText(_ wanted: String?, on background: String) -> String {
        if let wanted, contrast(wanted, background) >= 3 { return wanted }
        return contrast("FFFFFF", background) >= 3.2 ? "FFFFFF" : "101418"
    }
}
