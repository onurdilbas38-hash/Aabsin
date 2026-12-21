import SwiftUI

struct ActiveTripCard: View {
    var trip: Itinerary
    @Environment(AppStore.self) private var store
    @Environment(TripTracker.self) private var tracker

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let snap = TripSnapshot.make(from: trip, now: context.date, bufferMinutes: store.data.leaveBuffer,
                                         warning: tracker.warning)
            Card {
                HStack(spacing: 12) {
                    LineBadge(snap)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Unterwegs nach \(tracker.destination)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(snap.place == "END" ? tracker.destination : snap.place).font(.headline)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(snap.label).font(.caption).foregroundStyle(.secondary)
                        if snap.kind != .arrived {
                            Text(Clock.countdown(to: snap.target, now: context.date))
                                .font(.headline)
                                .monospacedDigit()
                        }
                    }
                    .fixedSize()
                }
            }
        }
    }
}

struct TripView: View {
    @Environment(TripTracker.self) private var tracker
    @Environment(AppStore.self) private var store
    @Environment(LocationService.self) private var location
    @Environment(\.dismiss) private var dismiss
    @State private var confirmStop = false
    @State private var run: RunRequest?
    @State private var refreshing = false

    var body: some View {
        NavigationStack {
            Screen {
                if let trip = tracker.trip {
                    hero(trip)
                    if let warning = tracker.warning { warningCard(warning) }
                    if location.denied {
                        Card {
                            Text("Ohne Standort kann iOS Aabsin im Hintergrund anhalten. Live-Daten und der Ausstiegsalarm sind dann weniger zuverlässig. Erlaube den Standort in den iPhone-Einstellungen unter Aabsin.")
                                .font(.footnote)
                        }
                    }
                    JourneyMap(itinerary: trip, showsUser: true)
                        .frame(height: 240)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    ShareLink(item: trip.shareText(to: tracker.destination, now: Date())) {
                        Label("Ankunft teilen", systemImage: "square.and.arrow.up").font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.glass)
                    Card { LegList(itinerary: trip) }
                    Text(status).font(.caption).foregroundStyle(.secondary)
                    Button("Begleitung beenden", role: .destructive) { confirmStop = true }
                        .buttonStyle(.glass)
                        .confirmationDialog("Begleitung beenden?", isPresented: $confirmStop, titleVisibility: .visible) {
                            Button("Beenden", role: .destructive) {
                                Task { await tracker.stop(); dismiss() }
                            }
                        }
                    DataSource()
                } else {
                    Text("Du bist angekommen.").font(.headline).padding(.top, 80)
                }
            }
            .navigationTitle(tracker.destination)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        refreshing = true
                        Task {
                            await tracker.refreshNow()
                            refreshing = false
                        }
                    } label: {
                        if refreshing { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }
                    .disabled(refreshing || tracker.trip == nil)
                    .accessibilityLabel(Text("Live-Daten aktualisieren"))
                }
                ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
            }
        }
    }

    private var status: String {
        if tracker.updateFailed { return "Live-Daten gerade nicht erreichbar. Nächster Versuch in einer Minute." }
        return tracker.lastUpdate.map { "Live-Daten von \(Clock.time($0))" } ?? "Live-Daten werden geladen"
    }

    private func hero(_ trip: Itinerary) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            let snap = TripSnapshot.make(from: trip, now: now, bufferMinutes: store.data.leaveBuffer, warning: nil)
            let phase = trip.phase(at: now, bufferMinutes: store.data.leaveBuffer)
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text(snap.label).font(.subheadline).foregroundStyle(.secondary)
                    if snap.kind != .arrived {
                        Text(Clock.countdown(to: snap.target, now: now))
                            .font(.system(size: 52, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                    }
                    HStack(spacing: 8) {
                        LineBadge(snap)
                        Text(snap.kind == .finalWalk || snap.kind == .arrived ? tracker.destination : snap.place)
                            .font(.headline)
                            .lineLimit(2)
                    }
                    HStack(spacing: 12) {
                        if let track = snap.track {
                            Text(track).foregroundStyle(snap.trackChanged ? Color.late : Color.primary)
                        }
                        if snap.kind == .leave || snap.kind == .board {
                            Text("Abfahrt \(Clock.time(snap.departure))")
                        }
                        if case .ride(let i) = phase {
                            let left = trip.legs[i].stopsRemaining(at: now)
                            Text(left <= 1 ? "Nächster Halt" : "Noch \(left) Halte")
                        }
                        DelayLabel(minutes: snap.delay, live: snap.live)
                    }
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    if let index = phase.legIndex, let request = RunRequest(trip.legs[index]) {
                        Button { run = request } label: {
                            Label("Fahrtverlauf mit Position", systemImage: "list.bullet.below.rectangle")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
        }
        .sheet(item: $run) { RunView(request: $0) }
    }

    private func warningCard(_ text: String) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Label(text, systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(Color.late)
                if let option = tracker.alternative {
                    JourneyBand(itinerary: option.itinerary)
                    if let line = option.itinerary.transitLegs.first {
                        Text("\(line.lineName) um \(Clock.time(line.startTime)) ab \(line.from.name), am Ziel um \(Clock.time(option.itinerary.endTime))")
                            .font(.subheadline)
                    }
                    Button("Auf diese Verbindung wechseln") { Task { await tracker.useAlternative() } }
                        .buttonStyle(.glassProminent)
                } else {
                    Text("Aabsin sucht weiter nach einer Alternative.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
