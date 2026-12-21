import AppIntents
import ActivityKit
import SwiftUI
import WidgetKit

struct TripLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TripAttributes.self) { context in
            LockScreenTrip(snap: context.state, destination: context.attributes.destination, stale: context.isStale)
                .padding(16)
                .widgetURL(URL(string: "aabsin://trip"))
        } dynamicIsland: { context in
            let snap = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    LineBadge(snap).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(snap.label).font(.caption2).foregroundStyle(.secondary)
                        Countdown(snap: snap).font(.title2.weight(.bold)).frame(maxWidth: 90, alignment: .trailing)
                    }
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(snap.placeText(context.attributes.destination)).font(.headline).lineLimit(1)
                        TripFacts(snap: snap)
                        if let warning = snap.warning {
                            Text(warning).font(.caption).foregroundStyle(Color.late).lineLimit(2)
                        }
                        RefreshRow(snap: snap)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                LineBadge(snap, compact: true)
            } compactTrailing: {
                HStack(spacing: 4) {
                    if let track = snap.shortTrack, snap.kind != .ride {
                        Text(track).foregroundStyle(snap.trackChanged ? Color.late : Color.secondary)
                    }
                    Countdown(snap: snap).frame(maxWidth: 44, alignment: .trailing)
                }
                .font(.caption.weight(.semibold))
            } minimal: {
                Image(systemName: snap.warning == nil ? snap.mode.symbol : "exclamationmark.triangle.fill")
                    .foregroundStyle(snap.warning == nil ? Color.primary : Color.late)
            }
            .widgetURL(URL(string: "aabsin://trip"))
        }
    }
}

extension TripSnapshot {
    func placeText(_ destination: String) -> String {
        kind == .finalWalk || kind == .arrived || place == "END" ? destination : place
    }

    /// „Gleis 3“ wird in der schmalen Dynamic Island zu „Gl. 3“.
    var shortTrack: String? {
        track?.replacingOccurrences(of: "Gleis ", with: "Gl. ").replacingOccurrences(of: "Steig ", with: "St. ")
    }
}

/// Zählt ohne App-Aktualisierung weiter, weil iOS die Zeit selbst zeichnet.
struct Countdown: View {
    var snap: TripSnapshot

    var body: some View {
        let now = Date()
        if snap.kind == .arrived {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.onTime)
        } else if snap.target > now {
            Text(timerInterval: now...snap.target, countsDown: true)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        } else {
            Text("jetzt")
        }
    }
}

struct TripFacts: View {
    var snap: TripSnapshot

    var body: some View {
        HStack(spacing: 10) {
            if let track = snap.track {
                Text(track)
                    .fontWeight(.semibold)
                    .foregroundStyle(snap.trackChanged ? Color.late : Color.primary)
            }
            if snap.kind == .leave || snap.kind == .board {
                Text("ab \(Clock.time(snap.departure))")
                DelayLabel(minutes: snap.delay, live: snap.live)
            } else if snap.kind == .ride {
                DelayLabel(minutes: snap.delay, live: snap.live)
            }
            Spacer(minLength: 0)
            Text("Ziel \(Clock.time(snap.arrival))").foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

struct LockScreenTrip: View {
    var snap: TripSnapshot
    var destination: String
    var stale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    LineBadge(snap)
                    Text(snap.placeText(destination)).font(.headline).lineLimit(1)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 0) {
                    Text(snap.label).font(.caption).foregroundStyle(.secondary)
                    Countdown(snap: snap)
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .frame(maxWidth: 130, alignment: .trailing)
                }
            }
            TripFacts(snap: snap)
            if let warning = snap.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color.late)
                    .lineLimit(2)
            } else if stale {
                Text("Öffne Aabsin für neue Live-Daten.").font(.footnote).foregroundStyle(.secondary)
            }
            RefreshRow(snap: snap)
        }
    }
}

/// Knopf zum Aktualisieren und Zeit der letzten Live-Daten.
struct RefreshRow: View {
    var snap: TripSnapshot

    var body: some View {
        HStack(spacing: 8) {
            Text(snap.updated.map { "Live-Daten von \(Clock.time($0))" } ?? "Noch keine Live-Daten")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button(intent: RefreshTripIntent()) {
                Label("Aktualisieren", systemImage: "arrow.clockwise").font(.caption.weight(.semibold))
            }
            .tint(.accentColor)
        }
    }
}
