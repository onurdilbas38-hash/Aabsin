import SwiftUI

struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

struct SectionTitle: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.title3.weight(.semibold))
            .padding(.horizontal, 4)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Die Reise als Band: Jede Strecke ist so breit, wie sie dauert.
struct JourneyBand: View {
    var itinerary: Itinerary

    var body: some View {
        GeometryReader { geo in
            let widths = Self.widths(for: itinerary.legs, total: geo.size.width)
            HStack(spacing: 3) {
                ForEach(Array(itinerary.legs.enumerated()), id: \.offset) { i, leg in
                    segment(leg, width: widths[i]).frame(width: widths[i])
                }
            }
        }
        .frame(height: 28)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(itinerary.legs.map(\.lineName).joined(separator: ", ")))
    }

    @ViewBuilder
    private func segment(_ leg: Leg, width: CGFloat) -> some View {
        if leg.isTransit {
            Text(leg.lineName)
                .font(.caption.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(Color(hex: LineText.readableText(leg.textHex, on: leg.colorHex)))
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(hex: leg.colorHex), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .opacity(leg.isCancelled ? 0.4 : 1)
        } else {
            Image(systemName: "figure.walk")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .opacity(width >= 14 ? 1 : 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    /// Verteilt die Breite nach Dauer, mit Mindestbreite, damit jede Linie lesbar bleibt.
    static func widths(for legs: [Leg], total: CGFloat) -> [CGFloat] {
        guard !legs.isEmpty else { return [] }
        let free = max(0, total - CGFloat(legs.count - 1) * 3)
        let wanted: [CGFloat] = legs.map { $0.isTransit ? 40 : 14 }
        let base = wanted.reduce(0, +)
        guard base < free else { return wanted.map { $0 / base * free } }
        let seconds = legs.map { CGFloat(max(60, $0.duration)) }
        let sum = seconds.reduce(0, +)
        return zip(wanted, seconds).map { $0 + (free - base) * $1 / sum }
    }
}

struct JourneyRow: View {
    var itinerary: Itinerary

    private var first: Leg? { itinerary.transitLegs.first }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { context in
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(Clock.time(itinerary.startTime)) – \(Clock.time(itinerary.endTime))")
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                        Spacer()
                        Text(Clock.duration(seconds: Int(itinerary.endTime.timeIntervalSince(itinerary.startTime))))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    JourneyBand(itinerary: itinerary)
                    if let first {
                        HStack(spacing: 6) {
                            Text("\(first.lineName) ab \(first.from.name)")
                                .lineLimit(1)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Text(Clock.countdown(to: first.startTime, now: context.date))
                                .fontWeight(.semibold)
                            DelayLabel(minutes: first.departureDelay, live: first.realTime,
                                       cancelled: first.isCancelled)
                        }
                        .font(.subheadline)
                        .monospacedDigit()
                    }
                    if let check = itinerary.transferChecks.max(by: { $0.status.rawValue < $1.status.rawValue }),
                       check.status != .ok {
                        Label(check.status == .missed ? "Anschluss klappt voraussichtlich nicht"
                              : "Umstieg knapp: \(max(0, Int(check.available / 60))) min",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Color.late)
                    }
                }
            }
        }
    }
}

struct ErrorCard: View {
    var message: String
    var retry: () -> Void

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Text(message).font(.subheadline)
                Button("Erneut versuchen", action: retry).buttonStyle(.glass)
            }
        }
    }
}

struct DataSource: View {
    var body: some View {
        VStack(spacing: 4) {
            Link("Fahrplandaten: Transitous und Quellen", destination: URL(string: "https://transitous.org/sources/")!)
            Link("Live-Daten in NRW teils vom VRR. Alle Angaben ohne Gewähr.",
                 destination: URL(string: "https://www.vrr.de")!)
            Link("Karten- und Ortsdaten: © OpenStreetMap-Mitwirkende",
                 destination: URL(string: "https://www.openstreetmap.org/copyright")!)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}

struct Screen<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(spacing: 12) { content }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
    }
}
