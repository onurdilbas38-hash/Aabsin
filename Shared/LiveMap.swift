import Foundation

// Fahrzeuge auf der Live-Karte: Lage berechnet aus Fahrplan und Verspätung.

struct LiveSegment: Sendable {
    var tripId: String
    var line: String
    var mode: TransitMode
    var colorHex: String
    var path: [GeoPoint]
    /// Strecke bis zu jedem Punkt in Metern.
    var along: [Double]
    var departure: Date
    var arrival: Date
    var delay: Int?
    var to: String
}

struct LiveVehicle: Identifiable, Hashable, Sendable {
    var id: String
    var point: GeoPoint
    var line: String
    var mode: TransitMode
    var colorHex: String
    var delay: Int?
    var next: String
}

enum LiveMap {
    static func segments(_ trips: [MapTrip]) -> [LiveSegment] {
        trips.compactMap { trip in
            guard let info = trip.trips.first else { return nil }
            let mode = TransitMode(api: trip.mode)
            guard mode != .walk else { return nil }
            let decoded = Polyline.decode(trip.polyline, precision: 5)
            let path = decoded.count > 1 ? decoded : [trip.from.coordinate, trip.to.coordinate]
            var along = [0.0]
            for (a, b) in zip(path, path.dropFirst()) { along.append(along[along.count - 1] + a.distance(to: b)) }
            let delay = trip.realTime ? trip.scheduledDeparture.map { Clock.delayMinutes(actual: trip.departure, planned: $0) } : nil
            return LiveSegment(tripId: info.tripId,
                               line: LineText.name(display: info.displayName, short: info.routeShortName, mode: mode),
                               mode: mode, colorHex: LineText.color(trip.routeColor) ?? mode.fallbackHex, path: path,
                               along: along, departure: trip.departure, arrival: trip.arrival, delay: delay,
                               to: trip.to.name)
        }
    }

    static func point(_ s: LiveSegment, share: Double) -> GeoPoint {
        guard let total = s.along.last, total > 0 else { return s.path[0] }
        let target = total * min(1, max(0, share))
        guard let i = s.along.firstIndex(where: { $0 >= target }), i > 0 else { return s.path[0] }
        let span = s.along[i] - s.along[i - 1]
        let t = span > 0 ? (target - s.along[i - 1]) / span : 0
        let a = s.path[i - 1], b = s.path[i]
        return GeoPoint(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t)
    }

    /// Ein Fahrzeug pro Fahrt: fährt es, wartet es am Halt oder ist es gerade angekommen.
    static func vehicles(_ segments: [LiveSegment], at now: Date) -> [LiveVehicle] {
        Dictionary(grouping: segments, by: \.tripId).compactMap { id, parts in
            let sorted = parts.sorted { $0.departure < $1.departure }
            var spot: (LiveSegment, GeoPoint)?
            if let moving = sorted.first(where: { $0.departure <= now && now < $0.arrival }) {
                let share = now.timeIntervalSince(moving.departure) / moving.arrival.timeIntervalSince(moving.departure)
                spot = (moving, point(moving, share: share))
            } else if let waiting = sorted.first(where: { $0.departure > now && $0.departure.timeIntervalSince(now) < 180 }) {
                spot = (waiting, waiting.path[0])
            } else if let arrived = sorted.last(where: { $0.arrival <= now && now.timeIntervalSince($0.arrival) < 60 }) {
                spot = (arrived, arrived.path[arrived.path.count - 1])
            }
            guard let (s, p) = spot else { return nil }
            return LiveVehicle(id: id, point: p, line: s.line, mode: s.mode, colorHex: s.colorHex, delay: s.delay,
                               next: s.to)
        }
    }

    /// Zoomstufe wie bei Webkarten, aus der Höhe des Ausschnitts.
    static func zoom(latitudeDelta: Double) -> Int {
        Int(max(4, min(20, (log2(180 / max(latitudeDelta, 0.0001))).rounded())))
    }

    enum Punctuality: Int, CaseIterable, Sendable { case onTime, slightly, late, unknown }

    static func punctuality(_ delay: Int?) -> Punctuality {
        guard let delay else { return .unknown }
        return delay <= 1 ? .onTime : delay <= 5 ? .slightly : .late
    }
}

// MARK: Verkehrsmittel

struct ModeFilter: Codable, Hashable, Sendable {
    var bus = true
    var local = true
    var longDistance = false

    static let busModes = ["BUS"]
    static let localModes = ["TRAM", "SUBWAY", "METRO", "SUBURBAN", "REGIONAL_RAIL", "REGIONAL_FAST_RAIL", "FERRY",
                             "FUNICULAR", "AERIAL_LIFT", "CABLE_CAR", "OTHER"]
    static let longModes = ["HIGHSPEED_RAIL", "LONG_DISTANCE", "NIGHT_RAIL", "COACH"]

    /// Nil heißt: alles erlaubt.
    var api: [String]? {
        if bus && local && longDistance { return nil }
        let modes = (bus ? Self.busModes : []) + (local ? Self.localModes : []) + (longDistance ? Self.longModes : [])
        return modes.isEmpty ? nil : modes
    }
}
