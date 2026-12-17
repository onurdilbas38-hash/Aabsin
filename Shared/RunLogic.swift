import Foundation

// Verlauf einer ganzen Fahrt, vom ersten bis zum letzten Halt der Linie.

/// Position als Kommazahl: 3,5 heißt „halb zwischen Halt 3 und Halt 4“.
enum RunPosition {
    private static func arrival(_ stop: StopPlace) -> Date? { stop.arrival ?? stop.departure }
    private static func departure(_ stop: StopPlace) -> Date? { stop.departure ?? stop.arrival }

    /// Wo das Fahrzeug laut Fahrplan und Verspätung ist. Nil vor dem Start und nach dem Ende.
    static func vehicle(_ stops: [StopPlace], at now: Date) -> Double? {
        guard stops.count > 1, let start = departure(stops[0]), now >= start,
              let end = arrival(stops[stops.count - 1]), now < end else { return nil }
        for i in 0..<(stops.count - 1) {
            guard let from = departure(stops[i]), let to = arrival(stops[i + 1]), now < to else { continue }
            if now < from || to <= from { return Double(i) }
            let share = now.timeIntervalSince(from) / to.timeIntervalSince(from)
            return Double(i) + min(0.95, max(0.05, share))
        }
        return Double(stops.count - 1)
    }

    /// Abstand eines Punkts zu einer Strecke in Metern und Lage darauf (0 bis 1).
    static func project(_ p: GeoPoint, _ a: GeoPoint, _ b: GeoPoint) -> (distance: Double, share: Double) {
        let scale = cos(p.lat * .pi / 180)
        func xy(_ q: GeoPoint) -> (Double, Double) { ((q.lon - p.lon) * scale * 111_195, (q.lat - p.lat) * 111_195) }
        let (ax, ay) = xy(a), (bx, by) = xy(b)
        let dx = bx - ax, dy = by - ay
        let length = dx * dx + dy * dy
        let t = length > 0 ? min(1, max(0, -(ax * dx + ay * dy) / length)) : 0
        let x = ax + t * dx, y = ay + t * dy
        return ((x * x + y * y).squareRoot(), t)
    }

    /// Wo du selbst auf der Strecke bist. Nil, wenn dein Standort nicht an der Linie liegt.
    static func own(_ point: GeoPoint, accuracy: Double, stops: [StopPlace], path: [GeoPoint],
                    near hint: Double?) -> Double? {
        guard stops.count > 1 else { return nil }
        let line = path.count > 1 ? path : stops.map(\.coordinate)
        let offLine = zip(line, line.dropFirst()).map { project(point, $0, $1).distance }.min() ?? .infinity
        guard offLine <= 150 + min(accuracy, 150) else { return nil }

        // Fährt die Linie eine Straße zweimal, zählt der Abschnitt näher am Fahrzeug.
        var best: (cost: Double, position: Double)?
        for i in 0..<(stops.count - 1) {
            let hit = project(point, stops[i].coordinate, stops[i + 1].coordinate)
            let position = Double(i) + hit.share
            let cost = hit.distance + (hint.map { abs($0 - position) * 60 } ?? 0)
            if best == nil || cost < best!.cost { best = (cost, position) }
        }
        return best?.position
    }

    /// Sitzt du im Fahrzeug, reicht eine Markierung statt zweier.
    static func isAboard(own: Double, vehicle: Double?) -> Bool {
        vehicle.map { abs($0 - own) < 0.7 } ?? false
    }
}

extension Itinerary {
    /// Alle Halte der Fahrt. Teilstrecken, die am selben Halt anschließen, werden verbunden.
    var runStops: [StopPlace] {
        var result: [StopPlace] = []
        for leg in legs where leg.isTransit {
            var stops = leg.allStops
            if let last = result.last, let first = stops.first, last.name == first.name {
                result[result.count - 1].departure = first.departure ?? last.departure
                result[result.count - 1].scheduledDeparture = first.scheduledDeparture ?? last.scheduledDeparture
                stops.removeFirst()
            }
            result += stops
        }
        return result
    }

    var runPath: [GeoPoint] { legs.filter(\.isTransit).flatMap(\.path) }
}

extension Array where Element == StopPlace {
    /// Findet einen Halt wieder, auch wenn die Linie ihn zweimal anfährt.
    func runIndex(of stop: StopPlace?) -> Int? {
        guard let stop else { return nil }
        let wanted = stop.scheduledDeparture ?? stop.scheduledArrival
        return indices.filter {
            self[$0].stopId != nil && self[$0].stopId == stop.stopId || self[$0].name == stop.name
        }
        .min { a, b in
            func gap(_ i: Int) -> Double {
                guard let wanted, let own = self[i].scheduledDeparture ?? self[i].scheduledArrival else { return 0 }
                return abs(own.timeIntervalSince(wanted))
            }
            return gap(a) < gap(b)
        }
    }
}
