import SwiftUI

/// Welche Fahrt gezeigt wird und was davon dich betrifft.
struct RunRequest: Identifiable, Hashable {
    var tripId: String
    var line: String
    var mode: TransitMode
    var colorHex: String
    var textHex: String?
    var headsign: String
    var boarding: StopPlace?
    var alighting: StopPlace?
    /// Du sitzt schon im Fahrzeug, der Einstieg ist der letzte Halt.
    var riding = false
    /// Gesetzt, wenn die Fahrt von einer Abfahrtstafel kommt. Dann lässt sich ein Ausstieg wählen.
    var departure: StopTime?

    var id: String { tripId }

    init?(_ leg: Leg) {
        guard let tripId = leg.tripId else { return nil }
        self.tripId = tripId
        line = leg.lineName
        mode = leg.transitMode
        colorHex = leg.colorHex
        textHex = leg.textHex
        headsign = leg.headsign ?? leg.to.name
        boarding = leg.from
        alighting = leg.to
    }

    init(_ vehicle: LiveVehicle) {
        tripId = vehicle.id
        line = vehicle.line
        mode = vehicle.mode
        colorHex = vehicle.colorHex
        headsign = ""
    }

    init(_ ride: RideCandidate) {
        tripId = ride.tripId
        line = ride.line
        mode = ride.mode
        colorHex = ride.colorHex
        headsign = ""
        riding = true
    }

    init(_ time: StopTime) {
        tripId = time.tripId
        line = time.lineName
        mode = time.transitMode
        colorHex = time.colorHex
        textHex = time.textHex
        headsign = time.headsign ?? ""
        boarding = time.place
        departure = time
    }
}

struct RunView: View {
    var request: RunRequest

    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @Environment(TripTracker.self) private var tracker
    @Environment(LocationService.self) private var location
    @State private var trip: Itinerary?
    @State private var failure: String?
    @State private var scrolled = false

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                Screen {
                    header
                    if let failure, trip == nil {
                        ErrorCard(message: failure) { Task { await load() } }
                    }
                    if trip == nil && failure == nil { ProgressView().padding(.top, 40) }
                    if let trip { content(trip, proxy: proxy) }
                }
            }
            .navigationTitle("Fahrtverlauf")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } }
            }
            .task {
                while !Task.isCancelled {
                    await load()
                    try? await Task.sleep(for: .seconds(30))
                }
            }
            .task {
                // Eigener Standort nur, solange diese Ansicht offen ist.
                while !Task.isCancelled && !location.denied {
                    _ = try? await location.current(maxAge: 8)
                    try? await Task.sleep(for: .seconds(10))
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            LineBadge(name: request.line, mode: request.mode, colorHex: request.colorHex, textHex: request.textHex)
            Text(request.headsign.isEmpty ? trip?.transitLegs.first?.headsign ?? "" : request.headsign).font(.headline).lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
    }

    private func content(_ trip: Itinerary, proxy: ScrollViewProxy) -> some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let state = RunState(trip: trip, request: request, fix: location.fix, now: context.date)
            VStack(spacing: 12) {
                RunSummary(state: state, live: trip.hasRealTime, mode: request.mode)
                if (request.departure != nil || request.riding) && state.canPick {
                    Text("Tippe auf deinen Ausstieg, dann begleitet dich Aabsin bis dorthin.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Card {
                    VStack(spacing: 0) {
                        ForEach(state.stops.indices, id: \.self) { i in
                            row(i, state: state)
                        }
                    }
                }
                DataSource()
            }
            .onAppear { scroll(proxy, to: state) }
        }
    }

    /// Springt einmal zur aktuellen Stelle, danach bestimmst du selbst.
    private func scroll(_ proxy: ScrollViewProxy, to state: RunState) {
        guard !scrolled else { return }
        scrolled = true
        guard let target = state.focus, target > 3 else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            withAnimation(.snappy) { proxy.scrollTo(target, anchor: .center) }
        }
    }

    @ViewBuilder
    private func row(_ index: Int, state: RunState) -> some View {
        let view = RunRow(index: index, state: state, mode: request.mode, colorHex: request.colorHex)
        if let departure = departure(state), state.mayAlight(at: index) {
            Button { begin(departure, state: state, until: index) } label: {
                view.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .id(index)
            .zIndex(state.hasMarker(index) ? 1 : 0)
        } else {
            view
                .id(index)
                .zIndex(state.hasMarker(index) ? 1 : 0)
        }
    }

    private func departure(_ state: RunState) -> StopTime? {
        if let known = request.departure { return known }
        guard request.riding, let boarding = state.boarding else { return nil }
        return trip?.stopTime(at: state.stops[boarding])
    }

    private func load() async {
        do {
            let found = try await TransitAPI.shared.trip(request.tripId)
            let live = await LiveData.enrich(found)
            trip = trip.map { live.keepingLive(from: $0) } ?? live
            failure = nil
        } catch is CancellationError {
            return
        } catch {
            failure = error.localizedDescription
        }
    }

    private func begin(_ departure: StopTime, state: RunState, until index: Int) {
        guard let boarding = state.boarding, index > boarding else { return }
        let itinerary = Itinerary.single(departure, stops: Array(state.stops[boarding...index]),
                                         from: location.fix?.point)
        let goal = state.stops[index].name
        Task {
            await tracker.start(itinerary, destination: goal)
            dismiss()
            model.showFinder = false
            // Erst schließen lassen, sonst verwirft iOS das zweite Blatt.
            try? await Task.sleep(for: .milliseconds(600))
            model.showTrip = true
        }
    }
}

/// Alles, was die Ansicht zu einem Zeitpunkt wissen muss.
struct RunState {
    var stops: [StopPlace]
    var boarding: Int?
    var alighting: Int?
    var vehicle: Double?
    var own: Double?
    var aboard = false
    var riding = false
    var now: Date

    init(trip: Itinerary, request: RunRequest, fix: LocationFix?, now: Date) {
        self.now = now
        riding = request.riding
        stops = trip.runStops
        boarding = stops.runIndex(of: request.boarding)
        alighting = stops.runIndex(of: request.alighting)
        vehicle = RunPosition.vehicle(stops, at: now)
        if let fix, now.timeIntervalSince(fix.date) < 60, fix.accuracy < 300 {
            own = RunPosition.own(fix.point, accuracy: fix.accuracy, stops: stops, path: trip.runPath, near: vehicle)
        }
        if let own { aboard = request.riding || RunPosition.isAboard(own: own, vehicle: vehicle) }
        if request.riding { boarding = (own ?? vehicle).map { min(Int($0), stops.count - 1) } }
    }

    /// Im Fahrzeug zählt dein GPS, sonst die Lage laut Fahrplan.
    var current: Double? { aboard ? own : vehicle }
    var focus: Int? { (current ?? own).map { Int($0) } ?? boarding }
    var finished: Bool { (stops.last?.arrival ?? .distantFuture) <= now }
    var canPick: Bool { stops.indices.contains(where: mayAlight) }
    var nextStop: Int? { current.map { min(Int($0.rounded(.down)) + 1, stops.count - 1) } }

    func passed(_ index: Int) -> Bool { finished || (current.map { Double(index) < $0 } ?? false) }

    func mayAlight(at index: Int) -> Bool {
        guard let boarding, index > boarding, stops[index].cancelled != true else { return false }
        return (stops[index].arrival ?? .distantPast) > now
    }

    /// Lage einer Markierung innerhalb der Zeile, 0 ist genau am Halt.
    private func share(_ position: Double?, in index: Int) -> Double? {
        guard let position, Int(position) == index else { return nil }
        return position - Double(index)
    }

    func vehicleShare(_ index: Int) -> Double? { aboard ? nil : share(vehicle, in: index) }
    func ownShare(_ index: Int) -> Double? { share(own, in: index) }
    func hasMarker(_ index: Int) -> Bool { vehicleShare(index) != nil || ownShare(index) != nil }
}

struct RunSummary: View {
    var state: RunState
    var live: Bool
    var mode: TransitMode

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title3.weight(.semibold))
                if let detail { Text(detail).font(.subheadline).monospacedDigit() }
                Text(source).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var title: String {
        if state.finished { return "Fahrt beendet" }
        guard let next = state.nextStop else {
            let start = state.stops.first?.departure
            return "Startet " + (start.map { "um \(Clock.time($0))" } ?? "später")
        }
        return "Nächster Halt: \(state.stops[next].name)"
    }

    private var detail: String? {
        guard !state.finished, let next = state.nextStop else { return nil }
        var parts: [String] = []
        if let time = state.stops[next].arrival {
            let wait = Clock.countdown(to: time, now: state.now)
            parts.append("Ankunft \(Clock.time(time))" + (wait == "jetzt" ? "" : ", in \(wait)"))
        }
        if let exit = state.alighting, exit >= next {
            let left = exit - next + 1
            parts.append(left == 1 ? "hier aussteigen" : "noch \(left) Halte bis \(state.stops[exit].name)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private var source: String {
        if state.aboard { return "Position nach deinem Standort" }
        return live ? "Position berechnet aus Live-Daten" : "Position berechnet aus dem Fahrplan, ohne Live-Daten"
    }
}

struct RunRow: View {
    var index: Int
    var state: RunState
    var mode: TransitMode
    var colorHex: String

    private let center: CGFloat = 22
    private var stop: StopPlace { state.stops[index] }
    private var isFirst: Bool { index == 0 }
    private var isLast: Bool { index == state.stops.count - 1 }
    private var isMine: Bool { index == state.boarding && !state.riding || index == state.alighting }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            times
                .frame(width: 92, alignment: .trailing)
                .padding(.top, 8)
            rail.frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(stop.name)
                    .font(isMine || isFirst || isLast ? .body.weight(.semibold) : .body)
                    .strikethrough(stop.cancelled == true)
                if let note { Text(note).font(.caption.weight(.medium)).foregroundStyle(.tint) }
            }
            .padding(.vertical, 11)
            Spacer(minLength: 4)
            if let track = stop.displayTrack, mode.isRail {
                Text(mode.trackLabel(track))
                    .font(.caption)
                    .foregroundStyle(stop.trackChanged ? Color.late : Color.secondary)
                    .padding(.top, 14)
                    .fixedSize()
            }
        }
        .frame(minHeight: 50)
        .opacity(state.passed(index) && !state.hasMarker(index) ? 0.5 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(spoken))
    }

    private var note: String? {
        if index == state.boarding && !state.riding { return "Dein Einstieg" }
        if index == state.alighting { return "Dein Ausstieg" }
        return nil
    }

    private var spoken: String {
        var text = stop.name
        if let time = stop.arrival ?? stop.departure { text += ", \(Clock.time(time))" }
        if let note { text += ", \(note)" }
        if state.ownShare(index) != nil { text += ", du bist hier" }
        if state.vehicleShare(index) != nil { text += ", Fahrzeug ist hier" }
        return text
    }

    private var times: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if !isFirst, let arrival = stop.arrival ?? stop.scheduledArrival {
                timeLine("an", actual: arrival, planned: stop.scheduledArrival)
            }
            if !isLast, let departure = stop.departure ?? stop.scheduledDeparture {
                timeLine("ab", actual: departure, planned: stop.scheduledDeparture)
            }
        }
        .monospacedDigit()
        .fixedSize()
    }

    private func timeLine(_ label: String, actual: Date, planned: Date?) -> some View {
        let delay = planned.map { Clock.delayMinutes(actual: actual, planned: $0) } ?? 0
        return HStack(spacing: 3) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(Clock.time(actual))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(delay > 0 ? Color.late : Color.primary)
            if delay != 0 {
                Text(delay > 0 ? "+\(delay)" : "\(delay)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(delay > 0 ? Color.late : Color.onTime)
            }
        }
    }

    private var rail: some View {
        GeometryReader { geo in
            let middle = geo.size.width / 2
            let height = geo.size.height
            ZStack {
                if !isFirst {
                    Rectangle().fill(Color(hex: colorHex))
                        .frame(width: 5, height: center)
                        .position(x: middle, y: center / 2)
                }
                if !isLast {
                    Rectangle().fill(Color(hex: colorHex))
                        .frame(width: 5, height: max(0, height - center))
                        .position(x: middle, y: center + max(0, height - center) / 2)
                }
                Circle()
                    .fill(isMine ? Color(hex: colorHex) : Color(.systemBackground))
                    .overlay(Circle().strokeBorder(Color(hex: colorHex), lineWidth: 3))
                    .frame(width: isMine ? 18 : 13, height: isMine ? 18 : 13)
                    .position(x: middle, y: center)
                if let share = state.vehicleShare(index) {
                    marker(mode.symbol, fill: Color(hex: colorHex),
                           ink: Color(hex: LineText.readableText(nil, on: colorHex)))
                        .position(x: middle, y: center + CGFloat(share) * height)
                }
                if let share = state.ownShare(index) {
                    marker("location.fill", fill: Color.accentColor, ink: Color.white)
                        .position(x: middle, y: center + CGFloat(share) * height)
                }
            }
        }
    }

    private func marker(_ symbol: String, fill: Color, ink: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(ink)
            .frame(width: 30, height: 30)
            .background(fill, in: Circle())
            .overlay(Circle().strokeBorder(Color(.systemBackground), lineWidth: 2))
    }
}
