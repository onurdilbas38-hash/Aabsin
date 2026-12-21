import SwiftUI

struct RouteView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppStore.self) private var store
    @Environment(TripTracker.self) private var tracker

    @State private var from: Endpoint = .current
    @State private var to: Endpoint?
    @State private var timing: Timing = .now
    @State private var date = Date()
    @State private var picking: Field?
    @State private var via: SavedPlace?
    @State private var viaStay = 0

    enum Field: String, Identifiable {
        case from, to, via
        var id: String { rawValue }
    }

    enum Timing: String, CaseIterable, Identifiable {
        case now = "Jetzt", depart = "Abfahrt", arrive = "Ankunft"
        var id: String { rawValue }
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.path) {
            Screen {
                if let trip = tracker.trip {
                    Button { model.showTrip = true } label: { ActiveTripCard(trip: trip) }
                        .buttonStyle(.plain)
                }
                searchCard
                shortcuts
                ToolGrid()
                routeList("Favoriten", store.data.favoriteRoutes)
                routeList("Zuletzt gesucht", store.data.recentRoutes.filter { !store.isFavorite($0) })
                DataSource()
            }
            .navigationTitle("Aabsin")
            .navigationDestination(for: RoutePage.self) { page in
                switch page {
                case .results(let query, let time): ResultsView(query: query, time: time)
                case .journey(let itinerary, let query): JourneyView(itinerary: itinerary, query: query)
                case .lastRide: LastRideView()
                case .notices: NoticesView()
                case .appointments: AppointmentsView()
                }
            }
            .sheet(item: $picking) { field in
                if field == .via {
                    PlacePicker(title: "Zwischenhalt", allowCurrent: false, stopsOnly: true) { endpoint in
                        if case .place(let stop) = endpoint { via = stop }
                    }
                } else {
                    PlacePicker(title: field == .from ? "Start" : "Ziel", allowCurrent: true) { endpoint in
                        if field == .from { from = endpoint } else { to = endpoint }
                    }
                }
            }
        }
    }

    private var timeChoice: TimeChoice {
        switch timing {
        case .now: return .now
        case .depart: return .depart(date)
        case .arrive: return .arrive(date)
        }
    }

    private var currentQuery: RouteQuery? {
        to.map { RouteQuery(from: from, to: $0, via: via, viaStay: via == nil ? nil : viaStay) }
    }

    private var searchCard: some View {
        Card {
            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    VStack(spacing: 0) {
                        field(.from, label: "Von", value: from.title, filled: true)
                        Divider().padding(.leading, 34)
                        if let via {
                            viaRow(via)
                            Divider().padding(.leading, 34)
                        }
                        field(.to, label: "Nach", value: to?.title ?? "Ziel wählen", filled: to != nil)
                    }
                    VStack(spacing: 10) {
                        Button {
                            let old = from
                            from = to ?? .current
                            to = old
                        } label: {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.headline)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.glass)
                        .accessibilityLabel(Text("Start und Ziel tauschen"))
                        if let query = currentQuery {
                            FavoriteButton(isOn: store.isFavorite(query)) { store.toggle(query) }
                        }
                    }
                }
                HStack {
                    if via == nil {
                        Button { picking = .via } label: {
                            Label("Zwischenhalt", systemImage: "plus.circle").font(.subheadline)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                    }
                    Spacer()
                }
                modeChips
                Picker("Zeit", selection: $timing) {
                    ForEach(Timing.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                if timing != .now {
                    DatePicker(timing == .depart ? "Abfahrt ab" : "Ankunft bis", selection: $date)
                        .font(.subheadline)
                }
                Button {
                    guard let query = currentQuery else { picking = .to; return }
                    store.remember(query)
                    model.path = [.results(query, timeChoice)]
                } label: {
                    Text("Verbindung suchen")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
            }
        }
        .onChange(of: timing) { _, _ in date = max(date, Date()) }
    }

    private func viaRow(_ stop: SavedPlace) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "smallcircle.filled.circle")
                .font(.body.weight(.semibold))
                .foregroundStyle(.tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text("Über").font(.caption).foregroundStyle(.secondary)
                Text(stop.name).font(.body.weight(.medium)).lineLimit(1)
            }
            Spacer(minLength: 4)
            Menu {
                ForEach([0, 5, 10, 15, 30, 60], id: \.self) { minutes in
                    Button(minutes == 0 ? "Kein Aufenthalt" : "\(minutes) min Aufenthalt") { viaStay = minutes }
                }
            } label: {
                Text(viaStay == 0 ? "kein Halt" : "\(viaStay) min").font(.caption.weight(.semibold))
            }
            Button { via = nil } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Zwischenhalt entfernen"))
        }
        .padding(.vertical, 9)
    }

    private var modeChips: some View {
        HStack(spacing: 8) {
            chip("Bus", "bus.fill", \.bus)
            chip("Nahverkehr", "tram.fill", \.local)
            chip("Fernverkehr", "train.side.front.car", \.longDistance)
        }
    }

    private func chip(_ title: String, _ symbol: String, _ key: WritableKeyPath<ModeFilter, Bool>) -> some View {
        let on = store.data.modes[keyPath: key]
        return Button {
            var next = store.data.modes
            next[keyPath: key].toggle()
            // Mindestens ein Verkehrsmittel bleibt an.
            if next.bus || next.local || next.longDistance { store.data.modes = next }
        } label: {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .foregroundStyle(on ? Color.white : Color.secondary)
                .background(on ? Color.accentColor : Color(.tertiarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : .isButton)
    }

    private func field(_ field: Field, label: String, value: String, filled: Bool) -> some View {
        Button { picking = field } label: {
            HStack(spacing: 12) {
                Image(systemName: field == .from ? "circle" : "mappin.circle.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(label).font(.caption).foregroundStyle(.secondary)
                    Text(value)
                        .font(.body.weight(.medium))
                        .foregroundStyle(filled ? .primary : .secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var shortcuts: some View {
        HStack(spacing: 12) {
            ForEach(Shortcut.allCases) { shortcut in
                Button { model.go(shortcut) } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: shortcut.symbol)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(shortcut.title).font(.headline)
                            Text(store.place(for: shortcut)?.name ?? "Adresse festlegen")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private func routeList(_ title: String, _ routes: [RouteQuery]) -> some View {
        if !routes.isEmpty {
            SectionTitle(text: title)
            Card {
                VStack(spacing: 0) {
                    ForEach(routes) { query in
                        if query != routes.first { Divider() }
                        HStack {
                            Button {
                                store.remember(query)
                                model.path = [.results(query, .now)]
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(query.to.title).font(.body.weight(.medium)).lineLimit(1)
                                    Text(["ab \(query.from.title)", query.viaText].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            FavoriteButton(isOn: store.isFavorite(query)) { store.toggle(query) }
                        }
                        .padding(.vertical, 8)
                    }
                }
            }
        }
    }
}

struct FavoriteButton: View {
    var isOn: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isOn ? "star.fill" : "star")
                .foregroundStyle(.tint)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(isOn ? "Favorit entfernen" : "Als Favorit speichern"))
    }
}

struct PlacePicker: View {
    var title: String
    var allowCurrent: Bool
    var stopsOnly = false
    var onPick: (Endpoint) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(AppStore.self) private var store
    @Environment(LocationService.self) private var location
    @State private var text = ""
    @State private var results: [SavedPlace] = []
    @State private var message: String?
    @State private var searching = false

    var body: some View {
        NavigationStack {
            List {
                if text.isEmpty {
                    if allowCurrent {
                        Button { pick(.current) } label: {
                            Label("Aktueller Standort", systemImage: "location.fill")
                        }
                    }
                    if !favorites.isEmpty { Section("Favoriten") { rows(favorites) } }
                    if !recents.isEmpty { Section("Zuletzt") { rows(recents) } }
                } else {
                    let hits = favorites.filter { $0.name.localizedCaseInsensitiveContains(text) }
                    if !hits.isEmpty { Section("Favoriten") { rows(hits) } }
                    Section {
                        if let message {
                            Text(message).foregroundStyle(.secondary)
                        }
                        rows(results.filter { place in !hits.contains { $0.id == place.id } })
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text(stopsOnly ? "Haltestelle" : "Haltestelle oder Adresse"))
            .autocorrectionDisabled()
            .overlay { if searching && results.isEmpty { ProgressView() } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
            }
            .task(id: text) { await search() }
        }
    }

    private var favorites: [SavedPlace] {
        let all = [store.data.home, store.data.work].compactMap { $0 } + store.data.favoritePlaces
            + store.data.favoriteStops
        var seen = Set<String>()
        return all.filter { (!stopsOnly || $0.kind == .stop) && seen.insert($0.id).inserted }
    }

    private var recents: [SavedPlace] {
        store.data.recentPlaces.filter { place in
            (!stopsOnly || place.kind == .stop) && !favorites.contains { $0.id == place.id }
        }
    }

    private func rows(_ places: [SavedPlace]) -> some View {
        ForEach(places) { place in
            Button { pick(.place(place)) } label: {
                HStack(spacing: 12) {
                    Image(systemName: place.symbol).foregroundStyle(.tint).frame(width: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(place.name).foregroundStyle(.primary)
                        if !place.detail.isEmpty {
                            Text(place.detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.trailing, 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay(alignment: .trailing) { star(place) }
        }
    }

    @ViewBuilder
    private func star(_ place: SavedPlace) -> some View {
        if place.id != store.data.home?.id && place.id != store.data.work?.id {
            FavoriteButton(isOn: store.isFavorite(place: place)) { store.toggle(place: place) }
        }
    }

    private func pick(_ endpoint: Endpoint) {
        if case .place(let place) = endpoint { store.remember(place) }
        onPick(endpoint)
        dismiss()
    }

    private func search() async {
        let query = text.trimmingCharacters(in: .whitespaces)
        message = nil
        guard query.count >= 2 else {
            results = []
            searching = false
            return
        }
        // Kurz warten, damit nicht jeder Buchstabe eine Abfrage auslöst.
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        searching = true
        do {
            // Ohne Standort werden Treffer rund um NRW bevorzugt.
            let near = location.fix?.point ?? GeoPoint(lat: 51.1, lon: 6.95)
            let found = try await TransitAPI.shared.search(query, near: near, stopsOnly: stopsOnly)
            guard !Task.isCancelled else { return }
            results = found
            message = found.isEmpty ? "Nichts gefunden. Prüfe die Schreibweise oder ergänze den Ort." : nil
        } catch is CancellationError {
            return
        } catch {
            message = error.localizedDescription
        }
        searching = false
    }
}
