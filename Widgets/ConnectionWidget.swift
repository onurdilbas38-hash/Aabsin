import AppIntents
import SwiftUI
import WidgetKit

struct ConnectionIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "Verbindung" }
    static var description: IntentDescription { "Zeigt die nächsten Verbindungen einer festen Strecke." }

    @Parameter(title: "Von")
    var from: PlaceEntity?

    @Parameter(title: "Nach")
    var to: PlaceEntity?
}

struct ConnectionEntry: TimelineEntry {
    var date: Date
    var from: String
    var to: String
    var trips: [Itinerary]
    var message: String?
}

struct ConnectionProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ConnectionEntry {
        ConnectionEntry(date: Date(), from: "Start", to: "Ziel", trips: [], message: nil)
    }

    func snapshot(for configuration: ConnectionIntent, in context: Context) async -> ConnectionEntry {
        await entries(for: configuration).first ?? placeholder(in: context)
    }

    func timeline(for configuration: ConnectionIntent, in context: Context) async -> Timeline<ConnectionEntry> {
        Timeline(entries: await entries(for: configuration), policy: .after(Date().addingTimeInterval(1500)))
    }

    private func entries(for configuration: ConnectionIntent) async -> [ConnectionEntry] {
        let now = Date()
        guard let from = configuration.from?.place, let to = configuration.to?.place else {
            return [ConnectionEntry(date: now, from: "", to: "Verbindung", trips: [],
                                    message: "Widget gedrückt halten und Strecke wählen")]
        }
        guard let plan = try? await TransitAPI.shared.plan(from: from.apiValue, to: to.apiValue, modes: ModeFilter().api) else {
            return [ConnectionEntry(date: now, from: from.name, to: to.name, trips: [], message: "Gerade keine Daten")]
        }
        let usable = await LiveData.enrich(plan.itineraries).filter { !$0.isCancelled && !$0.transitLegs.isEmpty }
        // Neuer Eintrag, sobald eine Verbindung weg ist.
        let steps = [now] + usable.map(\.startTime).filter { $0 > now }.sorted().prefix(5)
        return steps.map { date in
            let next = Array(usable.filter { $0.startTime > date }.prefix(3))
            return ConnectionEntry(date: date, from: from.name, to: to.name, trips: next,
                                   message: next.isEmpty ? "Keine Verbindung gefunden" : nil)
        }
    }
}

struct ConnectionWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "Connection", intent: ConnectionIntent.self, provider: ConnectionProvider()) { entry in
            ConnectionWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Verbindung")
        .description("Die nächsten Verbindungen einer festen Strecke.")
        .supportedFamilies([.systemMedium, .accessoryRectangular])
    }
}

struct ConnectionWidgetView: View {
    var entry: ConnectionEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        VStack(alignment: .leading, spacing: family == .systemMedium ? 8 : 1) {
            Text(entry.from.isEmpty ? entry.to : "Nach \(entry.to)")
                .font(family == .systemMedium ? .subheadline.weight(.semibold) : .headline)
                .lineLimit(1)
            if let message = entry.message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(entry.trips.prefix(family == .systemMedium ? 3 : 2).enumerated()), id: \.offset) { _, trip in
                HStack(spacing: 6) {
                    Text("\(Clock.time(trip.startTime)) – \(Clock.time(trip.endTime))")
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .fixedSize()
                    if family == .systemMedium {
                        ForEach(Array(trip.transitLegs.prefix(4).enumerated()), id: \.offset) { _, leg in
                            LineBadge(leg, compact: true)
                        }
                    } else {
                        Text(trip.transitLegs.map(\.lineName).joined(separator: " › ")).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .font(family == .systemMedium ? .subheadline : .caption)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Nach Hause und Zur Arbeit

struct ShortcutEntry: TimelineEntry { var date: Date }

struct ShortcutProvider: TimelineProvider {
    func placeholder(in context: Context) -> ShortcutEntry { ShortcutEntry(date: Date()) }
    func getSnapshot(in context: Context, completion: @escaping (ShortcutEntry) -> Void) {
        completion(ShortcutEntry(date: Date()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<ShortcutEntry>) -> Void) {
        completion(Timeline(entries: [ShortcutEntry(date: Date())], policy: .never))
    }
}

struct ShortcutWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Shortcuts", provider: ShortcutProvider()) { _ in
            HStack(spacing: 12) {
                button("Nach Hause", symbol: "house.fill", link: "aabsin://home")
                button("Zur Arbeit", symbol: "briefcase.fill", link: "aabsin://work")
            }
            .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Nach Hause, zur Arbeit")
        .description("Ein Tipp sucht die Route ab deinem Standort.")
        .supportedFamilies([.systemMedium])
    }

    private func button(_ title: String, symbol: String, link: String) -> some View {
        Link(destination: URL(string: link)!) {
            VStack(alignment: .leading) {
                Image(systemName: symbol).font(.title2.weight(.semibold)).foregroundStyle(.tint)
                Spacer()
                Text(title).font(.headline)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}
