import Foundation

// Reine Rechenlogik ohne Oberfläche, damit sie sich einzeln testen lässt.

// MARK: Umstiege

struct TransferCheck: Hashable, Sendable {
    enum Status: Int, Sendable { case ok, tight, missed }
    /// Index der ankommenden und der abfahrenden Teilstrecke in `itinerary.legs`.
    var arrivingLeg: Int
    var departingLeg: Int
    var available: TimeInterval
    var needed: TimeInterval
    var status: Status
    /// Wahr, wenn die Lage schlechter ist als im Fahrplan vorgesehen.
    var worseThanPlanned: Bool

    var needsWarning: Bool { status == .missed || (status == .tight && worseThanPlanned) }
}

extension Itinerary {
    var transferChecks: [TransferCheck] {
        let indices = legs.indices.filter { legs[$0].isTransit }
        return zip(indices, indices.dropFirst()).map { a, b in
            let arriving = legs[a], departing = legs[b]
            let needed = legs[(a + 1)..<b].reduce(0.0) { $0 + Double($1.duration) }
            let available = departing.startTime.timeIntervalSince(arriving.endTime)
            let planned = departing.scheduledStartTime.timeIntervalSince(arriving.scheduledEndTime)
            let status: TransferCheck.Status
            if departing.isCancelled || available < 0 || available < needed * 0.6 {
                status = .missed
            } else if available - needed < 60 {
                status = .tight
            } else {
                status = .ok
            }
            return TransferCheck(arrivingLeg: a, departingLeg: b, available: available, needed: needed,
                                 status: status, worseThanPlanned: available < planned - 30)
        }
    }

    /// Späteste Zeit zum Losgehen, inklusive Puffer. Nil ohne öffentliche Verkehrsmittel.
    func leaveTime(bufferMinutes: Int) -> Date? {
        guard let first = legs.firstIndex(where: \.isTransit) else { return nil }
        let walk = legs[..<first].reduce(0) { $0 + $1.duration }
        guard walk > 0 else { return nil }
        return legs[first].startTime.addingTimeInterval(-Double(walk) - Double(bufferMinutes) * 60)
    }

    var initialWalkSeconds: Int {
        legs.prefix { !$0.isTransit }.reduce(0) { $0 + $1.duration }
    }

    /// Übernimmt neue Echtzeitdaten (je Fahrt-ID) und rückt die Fußwege nach.
    func updated(with trips: [String: Itinerary]) -> Itinerary {
        var copy = self
        for i in copy.legs.indices {
            guard copy.legs[i].isTransit, let id = copy.legs[i].tripId, let trip = trips[id] else { continue }
            copy.legs[i] = copy.legs[i].updated(with: trip)
        }
        if let first = copy.legs.firstIndex(where: \.isTransit) {
            for i in copy.legs.indices.dropFirst(first + 1) where !copy.legs[i].isTransit {
                copy.legs[i].startTime = copy.legs[i - 1].endTime
                copy.legs[i].endTime = copy.legs[i].startTime.addingTimeInterval(Double(copy.legs[i].duration))
            }
            for i in copy.legs.indices.prefix(first).reversed() {
                copy.legs[i].endTime = copy.legs[i + 1].startTime
                copy.legs[i].startTime = copy.legs[i].endTime.addingTimeInterval(-Double(copy.legs[i].duration))
            }
        }
        copy.startTime = copy.legs.first?.startTime ?? startTime
        copy.endTime = copy.legs.last?.endTime ?? endTime
        copy.duration = Int(copy.endTime.timeIntervalSince(copy.startTime))
        return copy
    }

    /// Behält alles bis zur Teilstrecke `legIndex` und hängt die Alternative an.
    func switching(after legIndex: Int?, to alternative: Itinerary) -> Itinerary {
        let kept = legIndex.map { Array(legs[...$0]) } ?? []
        let all = kept + alternative.legs
        guard let first = all.first, let last = all.last else { return alternative }
        return Itinerary(duration: Int(last.endTime.timeIntervalSince(first.startTime)),
                         startTime: first.startTime, endTime: last.endTime,
                         transfers: max(0, all.filter(\.isTransit).count - 1), legs: all)
    }
}

extension Leg {
    func updated(with trip: Itinerary) -> Leg {
        let stops = trip.legs.flatMap(\.allStops)
        guard let start = stops.firstIndex(where: { matches($0, from, departure: true) }),
              let end = stops[(start + 1)...].firstIndex(where: { matches($0, to, departure: false) })
        else { return self }

        var leg = self
        leg.from = stops[start]
        leg.to = stops[end]
        leg.intermediateStops = Array(stops[(start + 1)..<end])
        leg.startTime = stops[start].departure ?? startTime
        leg.endTime = stops[end].arrival ?? endTime
        leg.realTime = trip.legs.contains(where: \.realTime)
        leg.cancelled = trip.legs.allSatisfy { $0.cancelled == true }
        leg.duration = Int(leg.endTime.timeIntervalSince(leg.startTime))
        return leg
    }

    private func matches(_ candidate: StopPlace, _ own: StopPlace, departure: Bool) -> Bool {
        let a = departure ? candidate.scheduledDeparture : candidate.scheduledArrival
        let b = departure ? scheduledStartTime : scheduledEndTime
        // Bei Gleiswechseln ändert sich die Halte-ID, die Planzeit bleibt gleich.
        guard let a else { return candidate.stopId != nil && candidate.stopId == own.stopId }
        return abs(a.timeIntervalSince(b)) < 30
            && (candidate.stopId == own.stopId || candidate.name == own.name
                || candidate.coordinate.distance(to: own.coordinate) < 400)
    }

    /// Nächster Halt nach Fahrplanlage.
    func nextStop(at now: Date) -> StopPlace {
        allStops.dropFirst().first { ($0.arrival ?? $0.departure ?? endTime) > now } ?? to
    }

    func stopsRemaining(at now: Date) -> Int {
        allStops.dropFirst().filter { ($0.arrival ?? $0.departure ?? endTime) > now }.count
    }

    /// Entfernung zum Ausstieg, ab der der Alarm kommt.
    var alightRadius: Double {
        switch transitMode {
        case .regional, .longDistance: return 1800
        case .suburban: return 1000
        default: return 450
        }
    }

    /// Zeitpunkt für den Ausstiegsalarm.
    func alightAlarm(leadMinutes: Int) -> Date {
        max(endTime.addingTimeInterval(-Double(leadMinutes) * 60), startTime.addingTimeInterval(30))
    }
}

// MARK: Reisephase

enum TripPhase: Hashable, Sendable {
    /// Noch zu Hause: Zeitpunkt zum Losgehen.
    case leave(at: Date, leg: Int)
    /// Auf dem Weg zum Halt oder am Halt.
    case board(leg: Int)
    case ride(leg: Int)
    case finalWalk
    case arrived

    var legIndex: Int? {
        switch self {
        case .leave(_, let i), .board(let i), .ride(let i): return i
        case .finalWalk, .arrived: return nil
        }
    }
}

extension Itinerary {
    func phase(at now: Date, bufferMinutes: Int) -> TripPhase {
        for i in legs.indices where legs[i].isTransit {
            if now < legs[i].startTime {
                let isFirst = !legs[..<i].contains(where: \.isTransit)
                if isFirst, let leave = leaveTime(bufferMinutes: bufferMinutes), now < leave {
                    return .leave(at: leave, leg: i)
                }
                return .board(leg: i)
            }
            if now < legs[i].endTime { return .ride(leg: i) }
        }
        return now < endTime ? .finalWalk : .arrived
    }
}

// MARK: Abfahrten gruppieren

struct StopGroup: Identifiable, Hashable, Sendable {
    var name: String
    var stopId: String?
    var point: GeoPoint
    var walkSeconds: TimeInterval
    var departures: [StopTime]
    var id: String { name }

    static func group(_ times: [StopTime], around origin: GeoPoint, now: Date) -> [StopGroup] {
        let upcoming = times.filter { $0.departure > now.addingTimeInterval(-30) }
        return Dictionary(grouping: upcoming, by: \.place.name).map { name, items in
            let nearest = items.min {
                $0.place.coordinate.distance(to: origin) < $1.place.coordinate.distance(to: origin)
            }!.place
            var seen = Set<String>()
            return StopGroup(name: name, stopId: nearest.stopId, point: nearest.coordinate,
                             walkSeconds: origin.walkingSeconds(to: nearest.coordinate),
                             departures: items.sorted { $0.departure < $1.departure }
                                .filter { seen.insert($0.id).inserted })
        }
        .sorted { ($0.walkSeconds, $0.name) < ($1.walkSeconds, $1.name) }
    }
}

// MARK: Einzelne Fahrt ab einer Haltestelle

extension Itinerary {
    /// Alle Halte ab der gewählten Abfahrt.
    func following(_ time: StopTime) -> [StopPlace] {
        let stops = legs.flatMap(\.allStops)
        guard let start = stops.firstIndex(where: {
            guard let planned = $0.scheduledDeparture else { return false }
            return abs(planned.timeIntervalSince(time.planned)) < 30
                && ($0.stopId == time.place.stopId
                    || $0.coordinate.distance(to: time.place.coordinate) < 400)
        }) else { return [] }
        return Array(stops[start...])
    }

    /// Baut aus einer Abfahrt und den Halten bis zum Ausstieg eine Reise, mit Fußweg zum Halt.
    static func single(_ time: StopTime, stops: [StopPlace], from origin: GeoPoint?) -> Itinerary {
        let first = stops[0], last = stops[stops.count - 1]
        let start = first.departure ?? time.departure
        let end = last.arrival ?? last.scheduledArrival ?? start
        let ride = Leg(mode: time.mode, from: first, to: last, duration: Int(end.timeIntervalSince(start)),
                       startTime: start, endTime: end, scheduledStartTime: first.scheduledDeparture ?? start,
                       scheduledEndTime: last.scheduledArrival ?? end, realTime: time.realTime,
                       headsign: time.headsign, routeColor: time.routeColor, routeTextColor: time.routeTextColor,
                       tripId: time.tripId, routeShortName: time.routeShortName, displayName: time.displayName,
                       cancelled: time.isCancelled, intermediateStops: Array(stops.dropFirst().dropLast()))
        var legs = [ride]
        if let origin {
            let distance = origin.distance(to: first.coordinate)
            if distance > 60, distance < 3000 {
                let seconds = Int(origin.walkingSeconds(to: first.coordinate))
                let begin = start.addingTimeInterval(-Double(seconds))
                legs.insert(Leg(mode: "WALK", from: StopPlace(name: "START", lat: origin.lat, lon: origin.lon),
                                to: first, duration: seconds, startTime: begin, endTime: start,
                                scheduledStartTime: begin, scheduledEndTime: start, realTime: false,
                                distance: distance * 1.3), at: 0)
            }
        }
        return Itinerary(duration: Int(end.timeIntervalSince(legs[0].startTime)), startTime: legs[0].startTime,
                         endTime: end, transfers: 0, legs: legs)
    }
}
