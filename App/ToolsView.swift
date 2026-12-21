import SwiftUI
import UserNotifications

/// Einmalige Erinnerungen außerhalb der Reisebegleitung.
enum Reminder {
    static func schedule(id: String, title: String, body: String, at date: Date) async -> Bool {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true,
              date.timeIntervalSinceNow > 1 else { return false }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: date.timeIntervalSinceNow, repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        do {
            try await center.add(request)
            return true
        } catch {
            return false
        }
    }
}

struct ReminderButton: View {
    var id: String
    var title: String
    var message: String
    var date: Date
    @State private var result: Bool?

    var body: some View {
        Button {
            Task { result = await Reminder.schedule(id: id, title: title, body: message, at: date) }
        } label: {
            Label(label, systemImage: result == true ? "checkmark" : "bell.fill")
                .font(.subheadline.weight(.semibold))
        }
        .buttonStyle(.glass)
        .disabled(result == true || date <= Date())
    }

    private var label: String {
        switch result {
        case true: return "Erinnerung um \(Clock.time(date)) gesetzt"
        case false: return "Mitteilungen sind nicht erlaubt"
        default: return "Um \(Clock.time(date)) erinnern"
        }
    }
}

struct ToolGrid: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            tile("In welcher Bahn sitze ich?", "location.viewfinder") { model.showFinder = true }
            tile("Letzte Fahrt nach Hause", "moon.stars.fill") { model.path = [.lastRide] }
            tile("Störungen auf meinen Strecken", "exclamationmark.bubble.fill") { model.path = [.notices] }
            tile("Zu meinen Terminen", "calendar") { model.path = [.appointments] }
        }
    }

    private func tile(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(.tint)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
            }
            .padding(16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

// MARK: In welcher Bahn sitze ich?

struct FinderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LocationService.self) private var location
    @State private var found: [RideCandidate] = []
    @State private var loading = true
    @State private var failure: String?
    @State private var selected: RideCandidate?

    var body: some View {
        NavigationStack {
            Screen {
                if loading { ProgressView("Aabsin sucht Fahrten an deinem Standort").padding(.top, 60) }
                if let failure { ErrorCard(message: failure) { Task { await search() } } }
                if !loading && failure == nil && found.isEmpty {
                    Card {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Hier fährt laut Fahrplan gerade nichts.").font(.headline)
                            Text("Am besten klappt es während der Fahrt und mit freiem Empfang. Im Tunnel fehlt oft der Standort.")
                                .font(.subheadline)
                            Button("Noch einmal suchen") { Task { await search() } }.buttonStyle(.glass)
                        }
                    }
                }
                if !found.isEmpty {
                    Text("Tippe auf deine Bahn. Die wahrscheinlichste steht oben.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(found) { ride in
                        Button { selected = ride } label: {
                            Card {
                                HStack(spacing: 12) {
                                    LineBadge(name: ride.line, mode: ride.mode, colorHex: ride.colorHex, textHex: nil)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("nächster Halt \(ride.to)").font(.headline).lineLimit(2)
                                        Text("von \(ride.from)")
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    Button("Meine Bahn fehlt, neu suchen") { Task { await search() } }.buttonStyle(.glass)
                }
            }
            .navigationTitle("Meine Bahn")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } }
            }
            .sheet(item: $selected) { RunView(request: RunRequest($0)) }
            .task { await search() }
        }
    }

    private func search() async {
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let first = try await location.current(maxAge: 5)
            var point = first
            var course = location.fix?.course
            if course == nil {
                // Zwei Standorte kurz nacheinander verraten die Fahrtrichtung.
                try await Task.sleep(for: .seconds(4))
                point = (try? await location.current(maxAge: 2)) ?? first
                if first.distance(to: point) > 40 { course = RideCandidate.bearing(from: first, to: point) }
            }
            let trips = try await TransitAPI.shared.vehicles(around: point, now: Date())
            let fix = location.fix
            found = RideCandidate.rank(trips, at: point, accuracy: fix?.accuracy ?? 100, course: course, now: Date())
        } catch is CancellationError {
            return
        } catch {
            failure = error.localizedDescription
        }
    }
}

// MARK: Letzte Fahrt

struct LastRideView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppStore.self) private var store
    @Environment(LocationService.self) private var location
    @State private var trips: [Itinerary] = []
    @State private var loading = true
    @State private var failure: String?

    var body: some View {
        Screen {
            if let home = store.data.home {
                if loading && trips.isEmpty { ProgressView().padding(.top, 60) }
                if let failure { ErrorCard(message: failure) { Task { await load(home) } } }
                if !loading && failure == nil && trips.isEmpty {
                    Card { Text("Bis 3:30 Uhr fährt von hier nichts mehr nach \(home.name).") }
                }
                if let last = trips.first { hero(last, home: home) }
                if trips.count > 1 {
                    SectionTitle(text: "Davor")
                    ForEach(Array(trips.dropFirst().enumerated()), id: \.offset) { _, trip in link(trip, home: home) }
                }
                if !trips.isEmpty {
                    Text("Gesucht sind Fahrten ab deinem jetzigen Standort mit Ankunft vor 3:30 Uhr. Am Wochenende fahren oft auch danach noch Züge und Busse.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    DataSource()
                }
            } else {
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Lege zuerst dein Zuhause fest.").font(.headline)
                        Button("Adresse festlegen") { model.setupShortcut = .home }.buttonStyle(.glassProminent)
                    }
                }
            }
        }
        .navigationTitle("Letzte Fahrt")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: store.data.home?.id) { if let home = store.data.home { await load(home) } }
    }

    private func leave(_ trip: Itinerary) -> Date {
        trip.leaveTime(bufferMinutes: store.data.leaveBuffer) ?? trip.startTime
    }

    private func hero(_ trip: Itinerary, home: SavedPlace) -> some View {
        VStack(spacing: 12) {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Spätestens losgehen um").font(.subheadline).foregroundStyle(.secondary)
                    Text(Clock.time(leave(trip)))
                        .font(.system(size: 52, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    ReminderButton(id: "last-ride", title: "Letzte Fahrt nach Hause",
                                   message: "Geh spätestens um \(Clock.time(leave(trip))) los. Die Zeit gilt ab dem Ort, an dem du gesucht hast.",
                                   date: leave(trip).addingTimeInterval(-900))
                }
            }
            link(trip, home: home)
        }
    }

    private func link(_ trip: Itinerary, home: SavedPlace) -> some View {
        NavigationLink(value: RoutePage.journey(trip, RouteQuery(from: .current, to: .place(home)))) {
            JourneyRow(itinerary: trip)
        }
        .buttonStyle(.plain)
    }

    private func load(_ home: SavedPlace) async {
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let point = try await location.current()
            let now = Date()
            let answer = try await TransitAPI.shared.plan(
                from: "\(point.lat),\(point.lon)", to: home.apiValue, time: .arrive(LastRide.deadline(after: now)),
                modes: store.data.modes.api, pace: store.data.pace)
            trips = LastRide.pick(answer.itineraries, now: now)
        } catch is CancellationError {
            return
        } catch {
            failure = error.localizedDescription
        }
    }
}

// MARK: Störungen

struct NoticesView: View {
    private struct Group: Identifiable {
        var title: String
        var notices: [Notice]
        var failed = false
        var id: String { title }
    }

    @Environment(AppStore.self) private var store
    @Environment(LocationService.self) private var location
    @State private var groups: [Group] = []
    @State private var loading = true

    private var routes: [RouteQuery] {
        let own = Shortcut.allCases.compactMap { store.place(for: $0) }
            .map { RouteQuery(from: .current, to: .place($0)) }
        var commute: [RouteQuery] = []
        if let home = store.data.home, let work = store.data.work {
            commute = [RouteQuery(from: .place(home), to: .place(work)), RouteQuery(from: .place(work), to: .place(home))]
        }
        let all = (commute.isEmpty ? own : commute) + store.data.favoriteRoutes
        var seen = Set<RouteQuery>()
        return Array(all.filter { seen.insert($0).inserted }.prefix(6))
    }

    var body: some View {
        Screen {
            if routes.isEmpty && store.data.favoriteStops.isEmpty {
                Card { Text("Speichere Zuhause, Arbeit oder Favoriten. Dann siehst du hier Störungen auf deinen Strecken.") }
            } else {
                if loading { ProgressView().padding(.top, 20) }
                ForEach(groups) { group in
                    SectionTitle(text: group.title)
                    if group.failed {
                        Card { Text("Gerade nicht abrufbar.").foregroundStyle(.secondary) }
                    } else if group.notices.isEmpty {
                        Card { Label("Keine Meldungen", systemImage: "checkmark.circle.fill").foregroundStyle(Color.onTime) }
                    } else {
                        ForEach(group.notices) { NoticeCard(notice: $0) }
                    }
                }
                if !groups.isEmpty { DataSource() }
            }
        }
        .navigationTitle("Störungen")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        var fresh: [Group] = []
        for route in routes {
            guard !Task.isCancelled else { return }
            fresh.append(await check(route))
            if groups.count < fresh.count { groups = fresh }
        }
        for stop in store.data.favoriteStops.prefix(4) {
            guard !Task.isCancelled else { return }
            let point = StopPlace(name: stop.name, stopId: stop.stopId, lat: stop.lat, lon: stop.lon)
            guard let key = VRRLive.queryKey(point) else { continue }
            let board = await VRRLive.shared.board(key: key, from: Date(), count: 40, stops: false)
            fresh.append(Group(title: stop.name, notices: board.map { Notice.collect($0, lines: nil) } ?? [],
                               failed: board == nil))
        }
        groups = fresh
    }

    private func check(_ route: RouteQuery) async -> Group {
        do {
            let from = try await value(route.from), to = try await value(route.to)
            let answer = try await TransitAPI.shared.plan(from: from, to: to, modes: store.data.modes.api,
                                                          count: 4, pace: store.data.pace)
            let trips = await LiveData.enrich(answer.itineraries)
            var notices = Notice.collect(trips)
            let legs = trips.flatMap(\.transitLegs)
            let lines = Set(legs.map { VRRBoard.lineKey($0.lineName) })
            for key in Set(legs.compactMap { VRRLive.queryKey($0.from) }).sorted().prefix(3) {
                if let board = await VRRLive.shared.board(key: key, from: Date(), count: 40, stops: false) {
                    notices += Notice.collect(board, lines: lines)
                }
            }
            return Group(title: route.title, notices: Notice.unique(notices))
        } catch {
            return Group(title: route.title, notices: [], failed: true)
        }
    }

    private func value(_ endpoint: Endpoint) async throws -> String {
        switch endpoint {
        case .place(let place): return place.apiValue
        case .current:
            let point = try await location.current()
            return "\(point.lat),\(point.lon)"
        }
    }
}

struct NoticeCard: View {
    var notice: Notice
    @State private var open = false

    var body: some View {
        Button { withAnimation(.snappy) { open.toggle() } } label: {
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: notice.kind == .info ? "info.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(notice.kind == .info ? Color.accentColor : Color.late)
                        Text(notice.title).font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        if let line = notice.line, notice.kind == .info {
                            Text(line).font(.caption.weight(.bold)).foregroundStyle(.secondary)
                        }
                    }
                    if !notice.text.isEmpty {
                        Text(notice.text)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .lineLimit(open ? nil : 2)
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: Aufzüge

struct LiftSection: View {
    var stopId: String?
    var point: GeoPoint?
    @Environment(AppStore.self) private var store
    @State private var items: [LiftStatus] = []

    var body: some View {
        VStack(spacing: 12) {
            if !items.isEmpty {
                SectionTitle(text: "Aufzüge und Rolltreppen")
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(items) { item in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: symbol(item.condition)).foregroundStyle(color(item.condition))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("\(item.title): \(label(item.condition))").font(.subheadline.weight(.medium))
                                    if !item.detail.isEmpty {
                                        Text(item.detail).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }
        }
        .task(id: stopId) {
            var all: [LiftStatus] = []
            if VRRBoard.stopArea(stopId) != nil {
                do {
                    all = try await LiftService.shared.status(for: stopId, key: store.data.liftKey)
                    store.liftStatus = "verbunden"
                } catch LiftError.keyNeeded {
                    store.liftStatus = "Zugangsschlüssel vom VRR nötig"
                } catch {
                    if !Task.isCancelled { store.liftStatus = "gerade nicht abrufbar" }
                }
            }
            // Bahnhöfe der DB in ganz Deutschland, falls ein DB-Schlüssel eingetragen ist.
            if let point, let db = await DBLive.shared.lifts(around: point) {
                let known = Set(all.map { $0.detail.lowercased() })
                all += db.filter { !known.contains($0.detail.lowercased()) }
            }
            items = all
        }
    }

    private func label(_ c: LiftStatus.Condition) -> String {
        switch c {
        case .working: return "in Betrieb"
        case .broken: return "außer Betrieb"
        case .unknown: return "Zustand unbekannt"
        }
    }

    private func symbol(_ c: LiftStatus.Condition) -> String {
        switch c {
        case .working: return "checkmark.circle.fill"
        case .broken: return "xmark.circle.fill"
        case .unknown: return "questionmark.circle"
        }
    }

    private func color(_ c: LiftStatus.Condition) -> Color {
        switch c {
        case .working: return Color.onTime
        case .broken: return Color.late
        case .unknown: return Color.secondary
        }
    }
}
