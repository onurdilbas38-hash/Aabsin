import SwiftUI

struct DeparturesView: View {
    @Environment(AppStore.self) private var store
    @Environment(LocationService.self) private var location
    @State private var groups: [StopGroup] = []
    @State private var failure: String?
    @State private var loading = true
    @State private var searching = false
    @State private var path: [SavedPlace] = []

    var body: some View {
        NavigationStack(path: $path) {
            Screen {
                if !store.data.favoriteStops.isEmpty {
                    SectionTitle(text: "Favoriten")
                    Card {
                        VStack(spacing: 0) {
                            ForEach(store.data.favoriteStops) { stop in
                                if stop != store.data.favoriteStops.first { Divider() }
                                HStack {
                                    NavigationLink(value: stop) {
                                        HStack {
                                            Text(stop.name).font(.body.weight(.medium)).lineLimit(1)
                                            Spacer()
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    FavoriteButton(isOn: true) { store.toggle(stop: stop) }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                }
                SectionTitle(text: "In der Nähe")
                if let failure { ErrorCard(message: failure) { Task { await load() } } }
                if loading && groups.isEmpty && failure == nil { ProgressView().padding(.top, 40) }
                if !loading && groups.isEmpty && failure == nil {
                    Card { Text("Im Umkreis von 700 Metern fährt gerade nichts. Suche oben nach einer Haltestelle.") }
                }
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    LazyVStack(spacing: 12) {
                        ForEach(groups) { group in
                            NavigationLink(value: group.place) { NearbyCard(group: group, now: context.date) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                if !groups.isEmpty { DataSource() }
            }
            .navigationTitle("Abfahrten")
            .navigationDestination(for: SavedPlace.self) { StationView(stop: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { searching = true } label: { Image(systemName: "magnifyingglass") }
                        .accessibilityLabel(Text("Haltestelle suchen"))
                }
            }
            .sheet(isPresented: $searching) {
                PlacePicker(title: "Haltestelle", allowCurrent: false, stopsOnly: true) { endpoint in
                    if case .place(let stop) = endpoint { path = [stop] }
                }
            }
            .refreshable { await load() }
            .task {
                while !Task.isCancelled {
                    await load()
                    try? await Task.sleep(for: .seconds(45))
                }
            }
        }
    }

    private func load() async {
        do {
            let point = try await location.current()
            let times = try await TransitAPI.shared.departures(around: point, radius: 700)
            groups = StopGroup.group(times, around: point, now: Date())
            failure = nil
        } catch is CancellationError {
            return
        } catch {
            failure = error.localizedDescription
        }
        loading = false
    }
}

extension StopGroup {
    var place: SavedPlace {
        SavedPlace(name: name, detail: "", lat: point.lat, lon: point.lon, kind: .stop, stopId: stopId)
    }
}

struct NearbyCard: View {
    var group: StopGroup
    var now: Date

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(group.name).font(.headline)
                    Spacer(minLength: 8)
                    Label("\(max(1, Int((group.walkSeconds / 60).rounded(.up)))) min", systemImage: "figure.walk")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                ForEach(group.departures.filter { $0.departure > now.addingTimeInterval(-30) }.prefix(5), id: \.id) {
                    DepartureRow(time: $0, now: now, walkSeconds: group.walkSeconds)
                }
            }
        }
    }
}

struct DepartureRow: View {
    var time: StopTime
    var now: Date
    var walkSeconds: TimeInterval?

    private var leaveIn: Int? {
        walkSeconds.map { Int((time.departure.timeIntervalSince(now) - $0) / 60) }
    }
    private var reachable: Bool {
        walkSeconds.map { time.departure.timeIntervalSince(now) >= $0 } ?? true
    }

    var body: some View {
        HStack(spacing: 10) {
            LineBadge(time, compact: true).frame(width: 58, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(time.headsign ?? "")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .strikethrough(time.isCancelled)
                HStack(spacing: 6) {
                    if let track = time.place.displayTrack {
                        Text(time.transitMode.trackLabel(track))
                            .foregroundStyle(time.place.trackChanged ? Color.late : Color.secondary)
                    }
                    if !time.isCancelled, let leaveIn {
                        Text(!reachable ? "zu Fuß zu knapp" : leaveIn <= 0 ? "jetzt los" : "los in \(leaveIn) min")
                            .foregroundStyle(reachable && leaveIn <= 1 ? Color.accentColor : Color.secondary)
                    }
                }
                .font(.caption)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 1) {
                Text(Clock.countdown(to: time.departure, now: now))
                    .font(.headline)
                    .strikethrough(time.isCancelled)
                DelayLabel(minutes: time.delay, live: time.realTime, cancelled: time.isCancelled).font(.caption)
            }
            .monospacedDigit()
            .fixedSize()
        }
        .opacity(reachable ? 1 : 0.5)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

struct StationView: View {
    var stop: SavedPlace

    @Environment(AppStore.self) private var store
    @Environment(LocationService.self) private var location
    @State private var times: [StopTime] = []
    @State private var failure: String?
    @State private var loading = true
    @State private var selected: StopTime?

    private var walk: TimeInterval? {
        guard let fix = location.fix else { return nil }
        let seconds = fix.point.walkingSeconds(to: stop.point)
        return seconds < 2400 ? seconds : nil
    }

    var body: some View {
        Screen {
            if let failure { ErrorCard(message: failure) { Task { await load() } } }
            if loading && times.isEmpty && failure == nil { ProgressView().padding(.top, 40) }
            if !loading && times.isEmpty && failure == nil {
                Card { Text("Hier fährt in nächster Zeit nichts.") }
            }
            if !times.isEmpty {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    Card {
                        LazyVStack(spacing: 0) {
                            ForEach(times.filter { $0.departure > context.date.addingTimeInterval(-30) }, id: \.id) { time in
                                Button { selected = time } label: {
                                    DepartureRow(time: time, now: context.date, walkSeconds: walk)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Divider()
                            }
                        }
                    }
                }
                DataSource()
            }
        }
        .navigationTitle(stop.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                FavoriteButton(isOn: store.isFavorite(stop: stop)) { store.toggle(stop: stop) }
            }
        }
        .sheet(item: $selected) { DepartureDetail(time: $0, stop: stop) }
        .refreshable { await load() }
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func load() async {
        do {
            if let id = stop.stopId {
                times = try await TransitAPI.shared.departures(stopId: id)
            } else {
                times = try await TransitAPI.shared.departures(around: stop.point, radius: 150, count: 30)
            }
            failure = nil
        } catch is CancellationError {
            return
        } catch {
            failure = error.localizedDescription
        }
        loading = false
    }
}

/// Verlauf einer Fahrt. Ein Tipp auf einen Halt startet die Begleitung bis dorthin.
struct DepartureDetail: View {
    var time: StopTime
    var stop: SavedPlace

    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @Environment(TripTracker.self) private var tracker
    @Environment(LocationService.self) private var location
    @State private var trip: Itinerary?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Screen {
                HStack(spacing: 10) {
                    LineBadge(time)
                    Text(time.headsign ?? "").font(.headline)
                    Spacer()
                }
                .padding(.vertical, 8)
                if let failure { ErrorCard(message: failure) { Task { await load() } } }
                if trip == nil && failure == nil { ProgressView().padding(.top, 40) }
                if let trip {
                    let stops = trip.following(time)
                    if stops.count > 1 {
                        Text("Tippe auf deinen Ausstieg. Aabsin begleitet dich bis dorthin.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Card {
                            VStack(spacing: 0) {
                                ForEach(Array(stops.enumerated()), id: \.offset) { i, item in
                                    if i > 0 { Divider() }
                                    Button { begin(stops, until: i) } label: {
                                        HStack {
                                            Text(item.name)
                                                .fontWeight(i == 0 ? .semibold : .regular)
                                                .strikethrough(item.cancelled == true)
                                            Spacer()
                                            if let t = i == 0 ? item.departure : item.arrival {
                                                Text(Clock.time(t)).monospacedDigit().foregroundStyle(.secondary)
                                            }
                                        }
                                        .padding(.vertical, 11)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(i == 0 || item.cancelled == true)
                                }
                            }
                        }
                    } else {
                        Card { Text("Zu dieser Fahrt gibt es keine weiteren Halte.") }
                    }
                }
            }
            .navigationTitle("Fahrtverlauf")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } }
            }
            .task { await load() }
        }
    }

    private func load() async {
        failure = nil
        do {
            trip = try await TransitAPI.shared.trip(time.tripId)
        } catch is CancellationError {
            return
        } catch {
            failure = error.localizedDescription
        }
    }

    private func begin(_ stops: [StopPlace], until index: Int) {
        let itinerary = Itinerary.single(time, stops: Array(stops[...index]), from: location.fix?.point)
        let goal = stops[index].name
        Task {
            await tracker.start(itinerary, destination: goal)
            dismiss()
            model.showTrip = true
        }
    }
}
