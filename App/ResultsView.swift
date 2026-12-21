import MapKit
import SwiftUI

struct ResultsView: View {
    var query: RouteQuery
    var time: TimeChoice

    @Environment(AppStore.self) private var store
    @Environment(LocationService.self) private var location
    @State private var items: [Itinerary] = []
    @State private var direct: Itinerary?
    @State private var earlier: String?
    @State private var later: String?
    @State private var origin: String?
    @State private var loading = false
    @State private var loadingMore = false
    @State private var failure: String?
    @State private var cachedAt: Date?

    var body: some View {
        Screen {
            if let viaText = query.viaText {
                Label(viaText, systemImage: "smallcircle.filled.circle")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let cachedAt {
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Offline, Stand \(Clock.time(cachedAt))", systemImage: "wifi.slash").font(.headline)
                        Text("Verspätungen und Ausfälle seitdem fehlen hier.").font(.subheadline)
                        Button("Erneut versuchen") { Task { await load() } }.buttonStyle(.glass)
                    }
                }
            }
            if let failure {
                ErrorCard(message: failure) { Task { await load() } }
            }
            if loading && items.isEmpty {
                ProgressView("Verbindungen werden gesucht").padding(.top, 60)
            } else if items.isEmpty && direct == nil && failure == nil {
                Card { Text("Keine Verbindung gefunden. Wähle eine andere Zeit oder ein Ziel in der Nähe.") }
            }
            if !items.isEmpty { moreButton("Frühere", cursor: earlier, later: false) }
            if let direct {
                Card {
                    Label("Zu Fuß \(Clock.duration(seconds: direct.duration))", systemImage: "figure.walk")
                        .font(.headline)
                }
            }
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                NavigationLink(value: RoutePage.journey(item, query)) {
                    JourneyRow(itinerary: item)
                }
                .buttonStyle(.plain)
            }
            if !items.isEmpty {
                moreButton("Spätere", cursor: later, later: true)
                DataSource()
            }
        }
        .navigationTitle(query.to.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await load() } } label: {
                    if loading && !items.isEmpty { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(loading)
                .accessibilityLabel(Text("Aktualisieren"))
            }
            ToolbarItem(placement: .topBarTrailing) {
                FavoriteButton(isOn: store.isFavorite(query)) { store.toggle(query) }
            }
        }
        .refreshable { await load() }
        .task {
            if items.isEmpty { await load() }
            // Live-Daten jede Minute erneuern, solange die Liste offen ist.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if !Task.isCancelled && !loading { await load() }
            }
        }
    }

    @ViewBuilder
    private func moreButton(_ title: String, cursor: String?, later isLater: Bool) -> some View {
        if let cursor, !cursor.isEmpty {
            Button(title) { Task { await more(cursor, later: isLater) } }
                .buttonStyle(.glass)
                .disabled(loadingMore)
        }
    }

    private func value(of endpoint: Endpoint) async throws -> String {
        switch endpoint {
        case .place(let place): return place.apiValue
        case .current:
            let point = try await location.current()
            return "\(point.lat),\(point.lon)"
        }
    }

    private func load() async {
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let from = try await value(of: query.from)
            let to = try await value(of: query.to)
            let answer = try await TransitAPI.shared.plan(from: from, to: to, time: time,
                                                          modes: store.data.modes.api, pace: store.data.pace,
                                                          via: query.via?.stopId, viaStay: query.viaStay ?? 0)
            cachedAt = nil
            origin = from
            items = answer.itineraries.filter { !$0.transitLegs.isEmpty }
            direct = answer.direct?.min { $0.duration < $1.duration }
            earlier = answer.previousPageCursor
            later = answer.nextPageCursor
            loading = false
            // Ergebnisse sofort zeigen, Live-Daten des VRR gleich danach ergänzen.
            let shown = items
            let live = await LiveData.enrich(shown)
            if items == shown { items = live }
            ResultCache.save(query, live)
        } catch is CancellationError {
            return
        } catch {
            if let cached = ResultCache.find(query) {
                items = cached.items
                cachedAt = cached.date
                earlier = nil
                later = nil
            } else {
                failure = error.localizedDescription
            }
        }
    }

    private func more(_ cursor: String, later isLater: Bool) async {
        guard let origin else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let to = try await value(of: query.to)
            let answer = try await TransitAPI.shared.plan(from: origin, to: to, time: time,
                                                          modes: store.data.modes.api, cursor: cursor,
                                                          pace: store.data.pace,
                                                          via: query.via?.stopId, viaStay: query.viaStay ?? 0)
            let found = answer.itineraries.filter { !$0.transitLegs.isEmpty && !items.contains($0) }
            let new = await LiveData.enrich(found)
            if isLater {
                items += new
                later = answer.nextPageCursor
            } else {
                items = new + items
                earlier = answer.previousPageCursor
            }
            failure = nil
        } catch is CancellationError {
            return
        } catch {
            failure = error.localizedDescription
        }
    }
}

struct JourneyView: View {
    var query: RouteQuery
    @State private var itinerary: Itinerary
    @State private var updated: Date?
    @State private var refreshing = false

    init(itinerary: Itinerary, query: RouteQuery) {
        self.query = query
        _itinerary = State(initialValue: itinerary)
    }

    @Environment(AppModel.self) private var model
    @Environment(TripTracker.self) private var tracker
    @State private var starting = false

    private var canStart: Bool {
        itinerary.startTime.timeIntervalSinceNow < TripTracker.earliestStart && itinerary.endTime > Date()
            && !itinerary.isCancelled
    }

    var body: some View {
        Screen {
            JourneyMap(itinerary: itinerary)
                .frame(height: 220)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(Clock.time(itinerary.startTime)) – \(Clock.time(itinerary.endTime))")
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                    JourneyBand(itinerary: itinerary)
                    Text(summary).font(.subheadline).foregroundStyle(.secondary)
                    if let updated {
                        Text("Live-Daten von \(Clock.time(updated))").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Button {
                starting = true
                Task {
                    await tracker.start(itinerary, destination: query.to.title)
                    starting = false
                    model.showTrip = true
                }
            } label: {
                Label("Reise begleiten", systemImage: "bell.and.waves.left.and.right.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .disabled(!canStart || starting)
            if !canStart {
                Text(blockedReason)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ShareLink(item: itinerary.shareText(to: query.to.title, now: Date())) {
                Label("Ankunft teilen", systemImage: "square.and.arrow.up").font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.glass)
            Card { LegList(itinerary: itinerary) }
            DataSource()
        }
        .navigationTitle(query.to.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await refresh() } } label: {
                    if refreshing { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }
                .disabled(refreshing)
                .accessibilityLabel(Text("Live-Daten aktualisieren"))
            }
        }
        .refreshable { await refresh() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if !Task.isCancelled { await refresh() }
            }
        }
    }

    /// Holt für jede Fahrt der Verbindung den neuesten Stand.
    private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        var fresh: [String: Itinerary] = [:]
        for id in Set(itinerary.transitLegs.compactMap(\.tripId)) {
            if let trip = try? await TransitAPI.shared.trip(id) { fresh[id] = trip }
        }
        let next = await LiveData.enrichFully(itinerary.updated(with: fresh)).keepingLive(from: itinerary)
        guard !Task.isCancelled else { return }
        itinerary = next
        updated = Date()
    }

    private var blockedReason: String {
        if itinerary.isCancelled { return "Diese Verbindung fällt ganz oder teilweise aus." }
        if itinerary.endTime < Date() { return "Diese Verbindung ist schon vorbei." }
        return "Begleiten geht ab vier Stunden vor der Abfahrt."
    }

    private var summary: String {
        let transfers = itinerary.transfers == 0 ? "ohne Umstieg"
            : itinerary.transfers == 1 ? "1 Umstieg" : "\(itinerary.transfers) Umstiege"
        return Clock.duration(seconds: Int(itinerary.endTime.timeIntervalSince(itinerary.startTime))) + ", " + transfers
    }
}

struct JourneyMap: View {
    var itinerary: Itinerary
    var showsUser = false

    var body: some View {
        Map(initialPosition: .automatic) {
            ForEach(Array(itinerary.legs.enumerated()), id: \.offset) { _, leg in
                MapPolyline(coordinates: leg.path.map(\.clCoordinate))
                    .stroke(lineColor(leg), style: lineStyle(leg))
            }
            if let last = itinerary.legs.last {
                Marker(last.to.displayName, systemImage: "flag.fill", coordinate: last.to.coordinate.clCoordinate)
            }
            if showsUser { UserAnnotation() }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
    }

    private func lineColor(_ leg: Leg) -> Color {
        leg.isTransit ? Color(hex: leg.colorHex) : Color.secondary
    }

    private func lineStyle(_ leg: Leg) -> StrokeStyle {
        StrokeStyle(lineWidth: leg.isTransit ? 5 : 3, lineCap: .round, lineJoin: .round,
                    dash: leg.isTransit ? [] : [2, 6])
    }
}

extension GeoPoint {
    var clCoordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

extension StopPlace {
    /// Die Schnittstelle nennt Start und Ziel ohne Haltestelle „START“ und „END“.
    var displayName: String {
        switch name {
        case "START": return "Start"
        case "END": return "Ziel"
        default: return name
        }
    }
}

struct LegList: View {
    var itinerary: Itinerary
    @State private var open: Set<Int> = []
    @State private var run: RunRequest?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(itinerary.legs.enumerated()), id: \.offset) { i, leg in
                if leg.isTransit {
                    transit(leg, index: i)
                } else {
                    walk(leg, index: i)
                }
            }
        }
        .sheet(item: $run) { RunView(request: $0) }
    }

    private func walk(_ leg: Leg, index: Int) -> some View {
        let check = itinerary.transferChecks.first { index > $0.arrivingLeg && index < $0.departingLeg }
        return HStack(spacing: 12) {
            Color.clear.frame(width: 44, height: 1)
            VStack(spacing: 4) {
                ForEach(0..<4, id: \.self) { _ in
                    Circle().fill(Color.secondary.opacity(0.5)).frame(width: 4, height: 4)
                }
            }
            .frame(width: 12)
            VStack(alignment: .leading, spacing: 2) {
                Label(walkText(leg), systemImage: "figure.walk")
                if let check, check.status != .ok {
                    Text(check.status == .missed ? "Anschluss klappt voraussichtlich nicht"
                         : "Nur \(max(0, Int(check.available / 60))) min Umsteigezeit")
                        .foregroundStyle(Color.late)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
    }

    private func walkText(_ leg: Leg) -> String {
        let text = "\(Clock.duration(seconds: leg.duration)) Fußweg"
        guard let distance = leg.distance, distance >= 50 else { return text }
        return text + ", \(Int((distance / 10).rounded()) * 10) m"
    }

    private func transit(_ leg: Leg, index: Int) -> some View {
        let stops = leg.intermediateStops ?? []
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .trailing) {
                timeColumn(actual: leg.startTime, planned: leg.scheduledStartTime, live: leg.realTime)
                Spacer(minLength: 24)
                timeColumn(actual: leg.endTime, planned: leg.scheduledEndTime, live: leg.realTime)
            }
            .frame(width: 44, alignment: .trailing)
            ZStack {
                Capsule().fill(Color(hex: leg.colorHex)).frame(width: 6)
                VStack {
                    stopDot(leg)
                    Spacer()
                    stopDot(leg)
                }
            }
            .frame(width: 12)
            VStack(alignment: .leading, spacing: 10) {
                stopHeader(leg.from, leg: leg)
                HStack(spacing: 8) {
                    LineBadge(leg)
                    Text(leg.headsign ?? "").font(.subheadline).lineLimit(2)
                }
                HStack(spacing: 8) {
                    DelayLabel(minutes: leg.departureDelay, live: leg.realTime, cancelled: leg.isCancelled)
                    if !leg.realTime && !leg.isCancelled {
                        Text("nur Fahrplan").foregroundStyle(.secondary)
                    }
                }
                .font(.footnote.weight(.medium))
                if !stops.isEmpty { between(stops, index: index) }
                if let request = RunRequest(leg) {
                    Button { run = request } label: {
                        Label("Ganze Linie und Position", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                            .font(.footnote)
                    }
                }
                ForEach(notes(for: leg), id: \.self) { note in
                    Label(note, systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                stopHeader(leg.to, leg: leg)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func between(_ stops: [StopPlace], index: Int) -> some View {
        Button {
            withAnimation(.snappy) {
                open.formSymmetricDifference([index])
            }
        } label: {
            Label(stops.count == 1 ? "1 Halt dazwischen" : "\(stops.count) Halte dazwischen",
                  systemImage: open.contains(index) ? "chevron.up" : "chevron.down")
                .font(.footnote)
        }
        if open.contains(index) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(stops.enumerated()), id: \.offset) { _, stop in
                    HStack {
                        Text(stop.name)
                        Spacer()
                        if let time = stop.departure ?? stop.arrival {
                            Text(Clock.time(time)).monospacedDigit()
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .strikethrough(stop.cancelled == true)
                }
            }
        }
    }

    private func notes(for leg: Leg) -> [String] {
        var seen = Set<String>()
        return (leg.alerts ?? []).compactMap(\.headerText)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(3).map { $0 }
    }

    private func stopDot(_ leg: Leg) -> some View {
        Circle()
            .fill(Color(.systemBackground))
            .overlay(Circle().strokeBorder(Color(hex: leg.colorHex), lineWidth: 3))
            .frame(width: 14, height: 14)
            .padding(.vertical, 3)
    }

    private func stopHeader(_ stop: StopPlace, leg: Leg) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(stop.displayName).font(.body.weight(.semibold))
            Spacer(minLength: 8)
            if let track = stop.displayTrack {
                Text(leg.transitMode.trackLabel(track))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(stop.trackChanged ? Color.late : Color.secondary)
                    .fixedSize()
            }
        }
    }

    private func timeColumn(actual: Date, planned: Date, live: Bool) -> some View {
        let delay = Clock.delayMinutes(actual: actual, planned: planned)
        return VStack(alignment: .trailing, spacing: 0) {
            Text(Clock.time(actual))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(live ? (delay > 0 ? Color.late : Color.onTime) : Color.primary)
            if delay != 0 {
                Text(Clock.time(planned)).font(.caption2).strikethrough().foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
        .fixedSize()
    }
}
