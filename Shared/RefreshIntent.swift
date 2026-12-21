import AppIntents
import Foundation

/// Knopf in der Live-Aktivität. Läuft in der App, die dann sofort neue Live-Daten holt.
struct RefreshTripIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Live-Daten aktualisieren" }

    init() {}

    func perform() async throws -> some IntentResult {
        await RefreshHook.run()
        return .result()
    }
}

/// Die App trägt hier ein, was beim Aktualisieren passieren soll. Im Widget bleibt es leer.
@MainActor
enum RefreshHook {
    static var action: (() async -> Void)?
    static func run() async { await action?() }
}
