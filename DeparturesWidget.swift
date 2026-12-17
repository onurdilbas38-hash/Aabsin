import AppIntents
import SwiftUI
import WidgetKit

struct DeparturesIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "Abfahrten" }
    static var description: IntentDescription { "Zeigt die nächsten Abfahrten einer Haltestelle." }

    @Parameter(title: "Haltestelle")
    var stop: StopEntity?
}

struct DeparturesEntry: TimelineEntry {
    var date: Date
    var title: String
    var times: [StopTime]
    var message: String?
}

struct DeparturesProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> DeparturesEntry {
        DeparturesEntry(date: Date(), title: "Haltestelle", times: [], message: nil)
    }

    func snapshot(for configuration: DeparturesIntent, in context: Context) async -> DeparturesEntry {
        await entries(for: configuration).first ?? placeholder(in: context)
    }

    func timeline(for configuration: DeparturesIntent, in context: Context) async -> Timeline<DeparturesEntry> {
        let all = await entries(for: configuration)
        let failed = all.first?.times.isEmpty ?? true
        return Timeline(entries: all, policy: .after(Date().addingTimeInterval(failed ? 600 : 1200)))
    }

    private func entries(for configuration: DeparturesIntent) async -> [DeparturesEntry] {
        let now = Date()
        guard let stop = configuration.stop?.place, let id = stop.stopId else {
            return [DeparturesEntry(date: now, title: "Abfahrten", times: [],
                                    message: "Widget gedrückt halten und Haltestelle wählen")]
        }
        guard let times = try? await TransitAPI.shared.departures(stopId: id, count: 40) else {
            return [DeparturesEntry(date: now, title: stop.name, times: [], message: "Gerade keine Daten")]
        }
        let running = times.filter { !$0.isCancelled }
        // Ein Eintrag pro Minute, damit die Minutenangaben stimmen.
        return (0..<30).map { minute in
            let date = now.addingTimeInterval(Double(minute) * 60)
            let next = Array(running.filter { $0.departure > date }.prefix(6))
            return DeparturesEntry(date: date, title: stop.name, times: next,
                                   message: next.isEmpty ? "Keine Abfahrten" : nil)
        }
    }
}

struct DeparturesWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "Departures", intent: DeparturesIntent.self, provider: DeparturesProvider()) { entry in
            DeparturesWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
                .widgetURL(URL(string: "aabsin://departures"))
        }
        .configurationDisplayName("Abfahrten")
        .description("Die nächsten Abfahrten einer Haltestelle.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryInline,
                            .accessoryCircular])
    }
}

struct DeparturesWidgetView: View {
    var entry: DeparturesEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryInline:
            if let next = entry.times.first {
                Text("\(next.lineName) \(Clock.countdown(to: next.departure, now: entry.date)) \(next.headsign ?? "")")
            } else {
                Text(entry.message ?? entry.title)
            }
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                if let next = entry.times.first {
                    VStack(spacing: 0) {
                        Text(next.lineName).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.6)
                        Text("\(max(0, Clock.minutes(until: next.departure, from: entry.date)))")
                            .font(.title2.weight(.bold))
                            .monospacedDigit()
                        Text("min").font(.system(size: 9))
                    }
                    .padding(4)
                } else {
                    Image(systemName: "tram.fill")
                }
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title).font(.headline).lineLimit(1)
                if let message = entry.message { Text(message).font(.caption) }
                ForEach(entry.times.prefix(2)) { time in
                    HStack(spacing: 4) {
                        Text(time.lineName).fontWeight(.semibold)
                        Text(time.headsign ?? "").lineLimit(1)
                        Spacer(minLength: 2)
                        Text(Clock.countdown(to: time.departure, now: entry.date)).monospacedDigit().fixedSize()
                    }
                    .font(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let message = entry.message {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
                ForEach(entry.times.prefix(family == .systemLarge ? 6 : 3)) { row($0) }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ time: StopTime) -> some View {
        HStack(spacing: 8) {
            LineBadge(time, compact: true)
            if family != .systemSmall {
                Text(time.headsign ?? "").font(.subheadline).lineLimit(1)
            }
            Spacer(minLength: 2)
            if family != .systemSmall, time.realTime, time.delay > 0 {
                Text("+\(time.delay)").font(.caption.weight(.semibold)).foregroundStyle(Color.late)
            }
            Text(Clock.countdown(to: time.departure, now: entry.date))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .fixedSize()
        }
        .padding(.vertical, family == .systemLarge ? 5 : 0)
    }
}
