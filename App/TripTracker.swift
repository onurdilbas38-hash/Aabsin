import ActivityKit
import SwiftUI
import UserNotifications

struct Alternative: Codable, Hashable {
    /// Teilstrecke, nach der umgestiegen wird. Nil bedeutet: ganz neue Verbindung.
    var afterLeg: Int?
    var itinerary: Itinerary
    var reason: String
}

private struct SavedTrip: Codable {
    var trip: Itinerary
    var destination: String
    var alerted: Set<String>
}

/// Begleitet eine laufende Reise: Echtzeitdaten, Live-Aktivität und Hinweise.
@MainActor
@Observable
final class TripTracker {
    static let earliestStart: TimeInterval = 4 * 3600

    private(set) var trip: Itinerary?
    private(set) var destination = ""
    private(set) var alternative: Alternative?
    private(set) var warning: String?
    private(set) var lastUpdate: Date?
    private(set) var updateFailed = false

    @ObservationIgnored private let store: AppStore
    @ObservationIgnored private let location: LocationService
    @ObservationIgnored private var activity: Activity<TripAttributes>?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var alerted: Set<String> = []
    @ObservationIgnored private var lastFetch = Date.distantPast
    @ObservationIgnored private var lastAlternativeSearch = Date.distantPast
    @ObservationIgnored private let key = "aabsin.trip"

    init(store: AppStore, location: LocationService) {
        self.store = store
        self.location = location
        location.onFix = { [weak self] fix in self?.moved(to: fix) }
        RefreshHook.action = { [weak self] in await self?.refreshNow() }
    }

    // MARK: Start und Ende

    func start(_ itinerary: Itinerary, destination: String) async {
        await stop()
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        location.askPermission()
        trip = itinerary
        self.destination = destination
        alerted = []
        lastFetch = .distantPast
        save()
        startActivity()
        beginLoop()
    }

    func stop() async {
        loop?.cancel()
        loop = nil
        location.stopTracking()
        clearAlerts()
        trip = nil
        alternative = nil
        warning = nil
        lastUpdate = nil
        updateFailed = false
        UserDefaults.standard.removeObject(forKey: key)
        activity = nil
        for running in Activity<TripAttributes>.activities {
            await running.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// Setzt eine Reise fort, nachdem iOS die App beendet hatte.
    func resume() {
        guard trip == nil, let raw = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode(SavedTrip.self, from: raw) else { return }
        guard saved.trip.endTime.addingTimeInterval(300) > Date() else {
            Task { await stop() }
            return
        }
        trip = saved.trip
        destination = saved.destination
        alerted = saved.alerted
        activity = Activity<TripAttributes>.activities.first
        if activity == nil { startActivity() }
        beginLoop()
    }

    func refreshSoon() {
        guard trip != nil else { return }
        beginLoop()
    }

    /// Sofort neue Live-Daten holen, aus der App oder der Live-Aktivität.
    func refreshNow() async {
        guard trip != nil else { return }
        lastFetch = Date()
        await fetch()
        guard trip != nil else { return }
        await checkConnections()
        await updateActivity()
        save()
    }

    func useAlternative() async {
        guard let trip, let alternative else { return }
        self.trip = trip.switching(after: alternative.afterLeg, to: alternative.itinerary)
        self.alternative = nil
        warning = nil
        alerted = alerted.filter { !$0.hasPrefix("risk") }
        clearAlerts()
        lastFetch = .distantPast
        save()
        beginLoop()
    }

    /// Nur eigene Hinweise löschen. Erinnerungen an Termine und die letzte Fahrt bleiben.
    private func clearAlerts() {
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: ["leave"] + (0..<40).map { "alight-\($0)" })
    }

    private func save() {
        guard let trip else { return }
        let saved = SavedTrip(trip: trip, destination: destination, alerted: alerted)
        if let raw = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(raw, forKey: key) }
    }

    // MARK: Taktgeber

    private func beginLoop() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.trip != nil else { return }
                await self.tick()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    private func tick() async {
        guard let current = trip else { return }
        let now = Date()
        let phase = current.phase(at: now, bufferMinutes: store.data.leaveBuffer)

        if phase == .arrived, now > current.endTime.addingTimeInterval(120) {
            await finish()
            return
        }

        // Bis kurz vor dem Losgehen reicht ein grober, sparsamer Standort.
        let begin = current.leaveTime(bufferMinutes: store.data.leaveBuffer) ?? current.startTime
        location.startTracking(precise: now > begin.addingTimeInterval(-600))

        let interval: TimeInterval = begin.timeIntervalSince(now) > 3600 ? 300 : 60
        if now.timeIntervalSince(lastFetch) >= interval {
            lastFetch = now
            await fetch()
        }
        guard !Task.isCancelled, trip != nil else { return }
        await checkConnections()
        scheduleAlerts()
        await updateActivity()
        save()
    }

    private func fetch() async {
        guard let snapshot = trip else { return }
        let now = Date()
        let ids = Set(snapshot.transitLegs
            .filter { $0.endTime > now.addingTimeInterval(-600) }
            .compactMap(\.tripId))
        guard !ids.isEmpty else { return }
        var fresh: [String: Itinerary] = [:]
        await withTaskGroup(of: (String, Itinerary?).self) { group in
            for id in ids {
                group.addTask { (id, try? await TransitAPI.shared.trip(id)) }
            }
            for await (id, result) in group { if let result { fresh[id] = result } }
        }
        // Während der Abfrage kann die Reise beendet oder gewechselt worden sein.
        guard !Task.isCancelled, let latest = trip else { return }
        updateFailed = fresh.isEmpty
        guard !fresh.isEmpty else { return }
        let next = await LiveData.enrich(latest.updated(with: fresh)).keepingLive(from: latest)
        guard !Task.isCancelled, trip == latest else { return }
        trip = next
        lastUpdate = Date()
    }

    private func finish() async {
        guard let trip else { return }
        let state = TripSnapshot.make(from: trip, now: Date(), bufferMinutes: 0, warning: nil)
        let running = activity
        activity = nil
        await running?.end(ActivityContent(state: state, staleDate: nil),
                           dismissalPolicy: .after(Date().addingTimeInterval(300)))
        loop?.cancel()
        loop = nil
        location.stopTracking()
        clearAlerts()
        self.trip = nil
        alternative = nil
        warning = nil
        UserDefaults.standard.removeObject(forKey: key)
    }

    // MARK: Anschlüsse

    private func checkConnections() async {
        guard let trip else { return }
        let now = Date()
        var problem: (after: Int?, from: GeoPoint, stopId: String?, time: Date, text: String, id: String)?

        if let first = trip.legs.firstIndex(where: \.isTransit), trip.legs[first].isCancelled,
           trip.legs[first].startTime > now {
            let start = trip.legs[0].from
            problem = (nil, location.fix?.point ?? start.coordinate, nil, now,
                       "\(trip.legs[first].lineName) um \(Clock.time(trip.legs[first].scheduledStartTime)) fällt aus.",
                       "risk-first")
        } else if let check = trip.transferChecks.first(where: {
            $0.needsWarning && trip.legs[$0.departingLeg].startTime > now.addingTimeInterval(-60)
        }) {
            let arriving = trip.legs[check.arrivingLeg]
            let departing = trip.legs[check.departingLeg]
            let text: String
            if departing.isCancelled {
                text = "\(departing.lineName) ab \(departing.from.name) fällt aus."
            } else if check.status == .missed {
                text = "Anschluss \(departing.lineName) um \(Clock.time(departing.startTime)) klappt wohl nicht."
            } else {
                text = "Umstieg in \(departing.lineName) wird knapp: \(Int(check.available / 60)) min."
            }
            problem = (check.arrivingLeg, arriving.to.coordinate, arriving.to.stopId, max(now, arriving.endTime),
                       text, "risk-\(check.departingLeg)-\(check.status.rawValue)")
        }

        guard let problem else {
            warning = nil
            alternative = nil
            return
        }
        warning = problem.text

        let isNew = !alerted.contains(problem.id)
        let outdated = now.timeIntervalSince(lastAlternativeSearch) > 240
        guard isNew || outdated, let goal = trip.legs.last?.to else { return }
        lastAlternativeSearch = now
        let origin = problem.stopId ?? "\(problem.from.lat),\(problem.from.lon)"
        let target = goal.stopId ?? "\(goal.lat),\(goal.lon)"
        let blocked = Set(trip.legs.filter(\.isCancelled).compactMap(\.tripId))
        let found = try? await TransitAPI.shared.plan(from: origin, to: target, time: .depart(problem.time),
                                                      modes: store.data.modes.api, count: 5, pace: store.data.pace)
        guard !Task.isCancelled, self.trip != nil else { return }
        let options = await LiveData.enrich(found?.itineraries ?? [])
        guard !Task.isCancelled, self.trip == trip else { return }
        let best = options
            .filter { option in
                !option.isCancelled && !option.transitLegs.isEmpty
                    && !option.transitLegs.contains { $0.tripId.map(blocked.contains) ?? false }
            }
            .min { $0.endTime < $1.endTime }
        alternative = best.map { Alternative(afterLeg: problem.after, itinerary: $0, reason: problem.text) }

        if isNew {
            alerted.insert(problem.id)
            if store.data.transferAlert {
                var body = problem.text
                if let best, let line = best.transitLegs.first {
                    body += " Alternative: \(line.lineName) um \(Clock.time(line.startTime)), am Ziel \(Clock.time(best.endTime))."
                }
                notify(id: problem.id, title: "Anschluss in Gefahr", body: body, at: nil)
            }
        }
    }

    // MARK: Hinweise

    private func scheduleAlerts() {
        guard let trip else { return }
        let now = Date()
        let center = UNUserNotificationCenter.current()

        if store.data.leaveAlert, !alerted.contains("leave"),
           let leave = trip.leaveTime(bufferMinutes: store.data.leaveBuffer),
           let first = trip.transitLegs.first, !first.isCancelled {
            if leave > now {
                notify(id: "leave", title: "Jetzt losgehen", body: Self.leaveText(first), at: leave)
            } else {
                alerted.insert("leave")
            }
        } else if !store.data.leaveAlert || trip.transitLegs.first?.isCancelled == true {
            center.removePendingNotificationRequests(withIdentifiers: ["leave"])
        }

        for (i, leg) in trip.legs.enumerated() where leg.isTransit {
            let id = "alight-\(i)"
            guard store.data.alightAlert, !leg.isCancelled, leg.endTime > now else {
                center.removePendingNotificationRequests(withIdentifiers: [id])
                continue
            }
            guard !alerted.contains(id) else { continue }
            var date = leg.alightAlarm(leadMinutes: store.data.alightLead)
            // Solange das GPS den Halt noch weit weg sieht, wartet der Zeitalarm.
            if date < now.addingTimeInterval(60), let fix = location.fix,
               now.timeIntervalSince(fix.date) < 45, fix.accuracy < 150,
               fix.point.distance(to: leg.to.coordinate) > leg.alightRadius * 2 {
                date = now.addingTimeInterval(75)
            }
            if date > now {
                notify(id: id, title: "Gleich aussteigen", body: alightText(i), at: date)
            } else if leg.startTime < now {
                // Die geplante Meldung ist bereits erschienen.
                alerted.insert(id)
            }
        }
    }

    private static func leaveText(_ leg: Leg) -> String {
        var text = "\(leg.lineName) fährt um \(Clock.time(leg.startTime)) ab \(leg.from.name)"
        if let track = leg.from.displayTrack { text += ", \(leg.transitMode.trackLabel(track))" }
        return text + "."
    }

    private func alightText(_ index: Int) -> String {
        guard let trip else { return "" }
        var text = "Nächster Ausstieg: \(trip.legs[index].to.name)."
        if let next = trip.legs.dropFirst(index + 1).first(where: \.isTransit) {
            text += " Weiter mit \(next.lineName) um \(Clock.time(next.startTime))"
            if let track = next.from.displayTrack { text += ", \(next.transitMode.trackLabel(track))" }
            text += "."
        }
        return text
    }

    private func moved(to fix: LocationFix) {
        guard store.data.alightAlert, let trip, fix.accuracy < 300 else { return }
        let now = Date()
        guard case .ride(let i) = trip.phase(at: now, bufferMinutes: store.data.leaveBuffer) else { return }
        let id = "alight-\(i)"
        let leg = trip.legs[i]
        // Auf sehr kurzen Strecken liegt der Ausstieg von Anfang an im Umkreis.
        let total = leg.from.coordinate.distance(to: leg.to.coordinate)
        let radius = min(leg.alightRadius, total * 0.5)
        guard !alerted.contains(id), fix.point.distance(to: leg.to.coordinate) < radius,
              now.timeIntervalSince(leg.startTime) > 45 else { return }
        alerted.insert(id)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
        notify(id: id + "-ort", title: "Gleich aussteigen", body: alightText(i), at: nil)
        save()
    }

    private func notify(id: String, title: String, body: String, at date: Date?) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let trigger = date.map {
            UNTimeIntervalNotificationTrigger(timeInterval: max(1, $0.timeIntervalSinceNow), repeats: false)
        }
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    // MARK: Live-Aktivität

    private func content(for trip: Itinerary) -> ActivityContent<TripSnapshot> {
        var state = TripSnapshot.make(from: trip, now: Date(), bufferMinutes: store.data.leaveBuffer, warning: warning)
        state.updated = lastUpdate
        return ActivityContent(state: state, staleDate: Date().addingTimeInterval(300))
    }

    private func startActivity() {
        guard let trip, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        activity = try? Activity.request(attributes: TripAttributes(destination: destination),
                                         content: content(for: trip), pushType: nil)
    }

    private func updateActivity() async {
        guard let trip, let activity else { return }
        await activity.update(content(for: trip))
    }
}
