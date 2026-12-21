import Foundation

/// Inhalt der Live-Aktivität. Bewusst klein, weil iOS die Größe begrenzt.
struct TripSnapshot: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case leave, board, ride, finalWalk, arrived }

    var kind: Kind
    /// Kurzer Satz, z. B. „Losgehen in“ oder „Ausstieg in“.
    var label: String
    var target: Date
    var place: String
    var line: String
    var mode: TransitMode
    var colorHex: String
    var textHex: String?
    var direction: String
    var track: String?
    var trackChanged: Bool
    var departure: Date
    var delay: Int
    var live: Bool
    var arrival: Date
    var warning: String?
    /// Zeitpunkt der letzten Live-Daten.
    var updated: Date? = nil

    static func make(from trip: Itinerary, now: Date, bufferMinutes: Int, warning: String?) -> TripSnapshot {
        let phase = trip.phase(at: now, bufferMinutes: bufferMinutes)
        let leg = phase.legIndex.map { trip.legs[$0] } ?? trip.transitLegs.last ?? trip.legs[trip.legs.count - 1]
        let riding = { if case .ride = phase { return true } else { return false } }()
        let spot = riding ? leg.to : leg.from

        var snap = TripSnapshot(
            kind: .board, label: "Abfahrt in", target: leg.startTime, place: leg.from.name,
            line: leg.lineName, mode: leg.transitMode, colorHex: leg.colorHex,
            textHex: leg.textHex, direction: leg.headsign ?? leg.to.name,
            track: spot.displayTrack.map { leg.transitMode.trackLabel($0) }, trackChanged: spot.trackChanged,
            departure: leg.startTime, delay: riding ? leg.arrivalDelay : leg.departureDelay,
            live: leg.realTime, arrival: trip.endTime, warning: warning)

        switch phase {
        case .leave(let at, _):
            snap.kind = .leave
            snap.label = "Losgehen in"
            snap.target = at
        case .board:
            break
        case .ride:
            snap.kind = .ride
            snap.label = "Ausstieg in"
            snap.target = leg.endTime
            snap.place = leg.to.name
        case .finalWalk:
            snap.kind = .finalWalk
            snap.label = "Am Ziel in"
            snap.target = trip.endTime
            snap.place = trip.legs.last?.to.name ?? ""
            snap.mode = .walk
            snap.line = "Fußweg"
            snap.track = nil
        case .arrived:
            snap.kind = .arrived
            snap.label = "Angekommen"
            snap.target = trip.endTime
            snap.place = trip.legs.last?.to.name ?? ""
            snap.track = nil
        }
        return snap
    }
}
