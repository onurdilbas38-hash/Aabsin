import SwiftUI
import UIKit

enum Shortcut: String, Codable, Identifiable, CaseIterable {
    case home, work
    var id: String { rawValue }
    var title: String { self == .home ? "Nach Hause" : "Zur Arbeit" }
    var symbol: String { self == .home ? "house.fill" : "briefcase.fill" }
    var setupTitle: String { self == .home ? "Wo wohnst du?" : "Wo arbeitest du?" }
}

enum Appearance: String, Codable, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "Automatisch"
        case .light: return "Hell"
        case .dark: return "Dunkel"
        }
    }
    var style: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
}

struct AppData: Codable {
    var home: SavedPlace?
    var work: SavedPlace?
    var favoriteRoutes: [RouteQuery] = []
    var favoriteStops: [SavedPlace] = []
    var recentRoutes: [RouteQuery] = []
    var recentPlaces: [SavedPlace] = []
    var appearance: Appearance = .system
    /// Nur noch zum Übernehmen alter Einstellungen.
    var localOnly = true
    var modes = ModeFilter()
    var favoritePlaces: [SavedPlace] = []
    var dbClientId = ""
    var dbApiKey = ""
    var leaveBuffer = 2
    var alightLead = 2
    var leaveAlert = true
    var alightAlert = true
    var transferAlert = true
    var pace: WalkPace = .normal
    var liftKey = ""
}

extension AppData {
    /// Fehlende Felder bekommen den Standardwert, damit Updates keine Favoriten löschen.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, into value: inout T) {
            if let found = try? c.decodeIfPresent(T.self, forKey: key) { value = found }
        }
        home = try? c.decodeIfPresent(SavedPlace.self, forKey: .home)
        work = try? c.decodeIfPresent(SavedPlace.self, forKey: .work)
        read(.favoriteRoutes, into: &favoriteRoutes)
        read(.favoriteStops, into: &favoriteStops)
        read(.recentRoutes, into: &recentRoutes)
        read(.recentPlaces, into: &recentPlaces)
        read(.appearance, into: &appearance)
        read(.localOnly, into: &localOnly)
        read(.favoritePlaces, into: &favoritePlaces)
        read(.dbClientId, into: &dbClientId)
        read(.dbApiKey, into: &dbApiKey)
        if let saved = try? c.decodeIfPresent(ModeFilter.self, forKey: .modes) {
            modes = saved
        } else {
            modes.longDistance = !localOnly
        }
        read(.leaveBuffer, into: &leaveBuffer)
        read(.alightLead, into: &alightLead)
        read(.leaveAlert, into: &leaveAlert)
        read(.alightAlert, into: &alightAlert)
        read(.transferAlert, into: &transferAlert)
        read(.pace, into: &pace)
        read(.liftKey, into: &liftKey)
    }
}

/// Alles, was dauerhaft auf dem Gerät gespeichert wird.
@MainActor
@Observable
final class AppStore {
    var data: AppData { didSet { save() } }

    /// Letztes Ergebnis der Aufzugsabfrage, nur zur Anzeige.
    var liftStatus = "noch nicht abgefragt"

    @ObservationIgnored private let key = "aabsin.data"

    init() {
        if let raw = UserDefaults.standard.data(forKey: "aabsin.data"),
           let saved = try? JSONDecoder().decode(AppData.self, from: raw) {
            data = saved
        } else {
            data = AppData()
        }
        save()
    }

    private func save() {
        if let raw = try? JSONEncoder().encode(data) { UserDefaults.standard.set(raw, forKey: key) }
        // Die DB-Abfrage liegt im gemeinsamen Code und liest die Schlüssel von hier.
        UserDefaults.standard.set(data.dbClientId, forKey: DBLive.idKey)
        UserDefaults.standard.set(data.dbApiKey, forKey: DBLive.secretKey)
    }

    func place(for shortcut: Shortcut) -> SavedPlace? { shortcut == .home ? data.home : data.work }

    func set(_ place: SavedPlace?, for shortcut: Shortcut) {
        if shortcut == .home { data.home = place } else { data.work = place }
    }

    func isFavorite(_ query: RouteQuery) -> Bool { data.favoriteRoutes.contains(query) }

    func toggle(_ query: RouteQuery) {
        if let i = data.favoriteRoutes.firstIndex(of: query) {
            data.favoriteRoutes.remove(at: i)
        } else {
            data.favoriteRoutes.insert(query, at: 0)
        }
    }

    func isFavorite(stop: SavedPlace) -> Bool { data.favoriteStops.contains { $0.id == stop.id } }

    func toggle(stop: SavedPlace) {
        if let i = data.favoriteStops.firstIndex(where: { $0.id == stop.id }) {
            data.favoriteStops.remove(at: i)
        } else {
            data.favoriteStops.insert(stop, at: 0)
        }
    }

    func isFavorite(place: SavedPlace) -> Bool {
        isFavorite(stop: place) || data.favoritePlaces.contains { $0.id == place.id }
    }

    /// Haltestellen landen auch bei den Abfahrten, andere Orte nur in der Suche.
    func toggle(place: SavedPlace) {
        if place.kind == .stop {
            toggle(stop: place)
        } else if let i = data.favoritePlaces.firstIndex(where: { $0.id == place.id }) {
            data.favoritePlaces.remove(at: i)
        } else {
            data.favoritePlaces.insert(place, at: 0)
        }
    }

    func remember(_ query: RouteQuery) {
        guard data.recentRoutes.first != query else { return }
        data.recentRoutes = Array(([query] + data.recentRoutes.filter { $0 != query }).prefix(8))
    }

    func remember(_ place: SavedPlace) {
        data.recentPlaces = Array(([place] + data.recentPlaces.filter { $0.id != place.id }).prefix(12))
    }

    /// Setzt Hell/Dunkel direkt am Fenster, damit auch offene Blätter sofort umschalten.
    func applyAppearance() {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = data.appearance.style
            }
        }
    }
}
