import EventKit
import SwiftUI

/// Liest Termine der nächsten zwei Tage. Gespeichert wird davon nichts.
@MainActor
final class CalendarReader {
    private let store = EKEventStore()

    func appointments() async -> [Appointment]? {
        guard (try? await store.requestFullAccessToEvents()) == true else { return nil }
        let now = Date()
        let range = store.predicateForEvents(withStart: now, end: now.addingTimeInterval(48 * 3600), calendars: nil)
        return store.events(matching: range)
            .filter { !$0.isAllDay && $0.startDate > now }
            .sorted { $0.startDate < $1.startDate }
            .compactMap { event in
                let geo = event.structuredLocation?.geoLocation?.coordinate
                let address = event.location ?? event.structuredLocation?.title ?? ""
                guard geo != nil || Appointment.isPlace(address) else { return nil }
                return Appointment(id: "\(event.eventIdentifier ?? address)|\(event.startDate.timeIntervalSince1970)",
                                   title: event.title ?? "Termin", start: event.startDate, address: address,
                                   point: geo.map { GeoPoint(lat: $0.latitude, lon: $0.longitude) })
            }
    }
}

struct AppointmentsView: View {
    @State private var items: [Appointment] = []
    @State private var denied = false
    @State private var loading = true
    @State private var reader = CalendarReader()

    var body: some View {
        Screen {
            if loading { ProgressView().padding(.top, 60) }
            if denied {
                Card {
                    Text("Aabsin darf deinen Kalender nicht lesen. Erlaube den vollen Zugriff in den iPhone-Einstellungen unter Aabsin.")
                }
            } else if !loading && items.isEmpty {
                Card { Text("In den nächsten zwei Tagen hast du keine Termine mit Adresse.") }
            }
            ForEach(items) { AppointmentCard(item: $0) }
            if !items.isEmpty {
                Text("Für den Routenvorschlag geht nur die Adresse an den Fahrplandienst, nicht der Titel des Termins.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                DataSource()
            }
        }
        .navigationTitle("Termine")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let found = await reader.appointments()
            denied = found == nil
            items = Array((found ?? []).prefix(5))
            loading = false
        }
    }
}

struct AppointmentCard: View {
    var item: Appointment

    @Environment(AppStore.self) private var store
    @Environment(LocationService.self) private var location
    @State private var trip: Itinerary?
    @State private var place: SavedPlace?
    @State private var message: String?

    /// Fünf Minuten vor Beginn da sein.
    private var goal: Date { item.start.addingTimeInterval(-300) }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.headline)
                    Text("\(day) um \(Clock.time(item.start))").font(.subheadline)
                    Text(item.address).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if let trip, let place {
                    JourneyBand(itinerary: trip)
                    Text("Los um \(Clock.time(leave(trip))), da um \(Clock.time(trip.endTime))")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    ReminderButton(id: "event-\(item.id)", title: "Losgehen: \(item.title)",
                                   message: "Um \(Clock.time(leave(trip))) los, dann bist du um \(Clock.time(trip.endTime)) da.",
                                   date: leave(trip).addingTimeInterval(-600))
                    NavigationLink(value: RoutePage.results(RouteQuery(from: .current, to: .place(place)), .arrive(goal))) {
                        Label("Alle Verbindungen", systemImage: "arrow.right")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.tint)
                    }
                } else if let message {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
        }
        .task(id: item.id) { await load() }
    }

    private var day: String {
        Calendar.current.isDateInToday(item.start) ? "Heute"
            : Calendar.current.isDateInTomorrow(item.start) ? "Morgen" : "Übermorgen"
    }

    private func leave(_ trip: Itinerary) -> Date {
        trip.leaveTime(bufferMinutes: store.data.leaveBuffer) ?? trip.startTime
    }

    private func load() async {
        guard trip == nil else { return }
        do {
            let start = try await location.current()
            guard let target = try await resolve(near: start) else {
                message = "Die Adresse wurde nicht gefunden."
                return
            }
            place = target
            let answer = try await TransitAPI.shared.plan(
                from: "\(start.lat),\(start.lon)", to: target.apiValue, time: .arrive(goal),
                localOnly: store.data.localOnly, count: 4, pace: store.data.pace)
            trip = answer.itineraries
                .filter { !$0.transitLegs.isEmpty && !$0.isCancelled && $0.startTime > Date() && $0.endTime <= goal }
                .max { $0.startTime < $1.startTime }
            if trip == nil { message = "Keine Verbindung gefunden, die rechtzeitig ankommt." }
        } catch is CancellationError {
            return
        } catch {
            message = error.localizedDescription
        }
    }

    private func resolve(near start: GeoPoint) async throws -> SavedPlace? {
        let name = item.address.split(whereSeparator: \.isNewline).first.map(String.init) ?? item.title
        if let point = item.point {
            return SavedPlace(name: name, detail: "", lat: point.lat, lon: point.lon, kind: .address)
        }
        for text in Appointment.searches(item.address) {
            if let hit = try await TransitAPI.shared.search(text, near: start).first { return hit }
        }
        return nil
    }
}
