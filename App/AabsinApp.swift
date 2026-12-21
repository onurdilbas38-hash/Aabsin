import SwiftUI
import UserNotifications

@main
struct AabsinApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(model.store)
                .environment(model.tracker)
                .environment(model.location)
                .onAppear { model.launch() }
                .onOpenURL { model.open($0) }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { model.becameActive() }
                }
        }
    }
}

enum RoutePage: Hashable {
    case results(RouteQuery, TimeChoice)
    case journey(Itinerary, RouteQuery)
    case lastRide
    case notices
    case appointments
}

enum AppTab: Hashable { case route, departures, map, settings }

@MainActor
@Observable
final class AppModel {
    let store: AppStore
    let location: LocationService
    let tracker: TripTracker

    var tab: AppTab = .route
    var path: [RoutePage] = []
    var showTrip = false
    var showFinder = false
    /// Wird gesetzt, wenn „Nach Hause“ oder „Zur Arbeit“ noch keine Adresse hat.
    var setupShortcut: Shortcut?

    @ObservationIgnored private var launched = false
    @ObservationIgnored private var notificationHandler: NotificationHandler?

    init() {
        let store = AppStore()
        let location = LocationService()
        self.store = store
        self.location = location
        self.tracker = TripTracker(store: store, location: location)
    }

    func launch() {
        store.applyAppearance()
        guard !launched else { return }
        launched = true
        let handler = NotificationHandler { [weak self] in self?.showTrip = self?.tracker.trip != nil }
        notificationHandler = handler
        UNUserNotificationCenter.current().delegate = handler
        tracker.resume()
    }

    func becameActive() {
        store.applyAppearance()
        tracker.refreshSoon()
    }

    func go(_ shortcut: Shortcut) {
        tab = .route
        guard let place = store.place(for: shortcut) else {
            setupShortcut = shortcut
            return
        }
        path = [.results(RouteQuery(from: .current, to: .place(place)), .now)]
    }

    func open(_ url: URL) {
        switch url.host() {
        case "home": showTrip = false; go(.home)
        case "work": showTrip = false; go(.work)
        case "departures": showTrip = false; tab = .departures
        case "trip": showTrip = tracker.trip != nil
        default: break
        }
    }
}

final class NotificationHandler: NSObject, UNUserNotificationCenterDelegate {
    private let onTap: @MainActor () -> Void

    init(onTap: @escaping @MainActor () -> Void) { self.onTap = onTap }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let onTap = onTap
        Task { @MainActor in onTap() }
        completionHandler()
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            Tab("Route", systemImage: "arrow.triangle.turn.up.right.diamond.fill", value: AppTab.route) {
                RouteView()
            }
            Tab("Abfahrten", systemImage: "clock.fill", value: AppTab.departures) {
                DeparturesView()
            }
            Tab("Live-Karte", systemImage: "map.fill", value: AppTab.map) {
                LiveMapView()
            }
            Tab("Einstellungen", systemImage: "gearshape.fill", value: AppTab.settings) {
                SettingsView()
            }
        }
        .tint(.accentColor)
        .sheet(isPresented: $model.showTrip) { TripView() }
        .sheet(isPresented: $model.showFinder) { FinderView() }
        .sheet(item: $model.setupShortcut) { shortcut in
            PlacePicker(title: shortcut.setupTitle, allowCurrent: false) { endpoint in
                if case .place(let place) = endpoint {
                    model.store.set(place, for: shortcut)
                    // In „Letzte Fahrt“ bleiben, wenn die Adresse dort gefehlt hat.
                    if model.path != [.lastRide] { model.go(shortcut) }
                }
            }
        }
    }
}
