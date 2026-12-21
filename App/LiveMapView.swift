import MapKit
import SwiftUI

/// Karte mit den ungefähren Standorten aller Fahrzeuge, gefärbt nach Verspätung.
struct LiveMapView: View {
    @Environment(LocationService.self) private var location
    @State private var position: MapCameraPosition = .region(MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 51.17, longitude: 7.08),
        span: MKCoordinateSpan(latitudeDelta: 0.04, longitudeDelta: 0.04)))
    @State private var region: MKCoordinateRegion?
    @State private var segments: [LiveSegment] = []
    @State private var message: String?
    @State private var updated: Date?
    @State private var selected: RunRequest?

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 3)) { context in
                let vehicles = visible(at: context.date)
                Map(position: $position) {
                    ForEach(vehicles) { vehicle in
                        Annotation(vehicle.line, coordinate: vehicle.point.clCoordinate) {
                            Button { selected = RunRequest(vehicle) } label: { VehicleMarker(vehicle: vehicle) }
                                .accessibilityLabel(Text(label(vehicle)))
                        }
                    }
                    UserAnnotation()
                }
                .mapStyle(.standard(pointsOfInterest: .excludingAll))
                .onMapCameraChange(frequency: .onEnd) { context in region = context.region }
            }
            .overlay(alignment: .bottom) { legend }
            .navigationTitle("Live-Karte")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel(Text("Aktualisieren"))
                }
            }
            .sheet(item: $selected) { RunView(request: $0) }
            .task {
                guard let point = try? await location.current() else { return }
                position = .region(MKCoordinateRegion(
                    center: point.clCoordinate, span: MKCoordinateSpan(latitudeDelta: 0.03, longitudeDelta: 0.03)))
            }
            .task(id: region.map { "\($0.center.latitude),\($0.center.longitude),\($0.span.latitudeDelta)" }) {
                try? await Task.sleep(for: .milliseconds(400))
                while !Task.isCancelled {
                    await load()
                    try? await Task.sleep(for: .seconds(30))
                }
            }
        }
    }

    private func visible(at now: Date) -> [LiveVehicle] {
        guard let region else { return [] }
        let center = GeoPoint(lat: region.center.latitude, lon: region.center.longitude)
        return Array(LiveMap.vehicles(segments, at: now)
            .sorted { center.distance(to: $0.point) < center.distance(to: $1.point) }.prefix(250))
    }

    private func label(_ v: LiveVehicle) -> String {
        var text = "\(v.line) Richtung nächster Halt \(v.next)"
        if let delay = v.delay { text += delay > 0 ? ", \(delay) min später" : ", pünktlich" }
        return text
    }

    private var legend: some View {
        VStack(spacing: 6) {
            if let message {
                Text(message).font(.footnote.weight(.medium))
            }
            HStack(spacing: 12) {
                dot(.onTime, "pünktlich")
                dot(.slightly, "bis 5 min")
                dot(.late, "später")
                dot(.unknown, "ohne Live")
            }
            .font(.caption2)
            if let updated {
                Text("Stand \(Clock.time(updated)), Positionen geschätzt").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.bottom, 16)
    }

    private func dot(_ p: LiveMap.Punctuality, _ text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(VehicleMarker.color(p)).frame(width: 9, height: 9)
            Text(text)
        }
    }

    private func load() async {
        guard let region else { return }
        guard region.span.latitudeDelta < 0.4 else {
            segments = []
            message = "Zoome näher heran, um Fahrzeuge zu sehen."
            return
        }
        do {
            let center = GeoPoint(lat: region.center.latitude, lon: region.center.longitude)
            let trips = try await TransitAPI.shared.liveTrips(center: center, latitudeDelta: region.span.latitudeDelta,
                                                               longitudeDelta: region.span.longitudeDelta, now: Date())
            guard !Task.isCancelled else { return }
            segments = LiveMap.segments(trips)
            updated = Date()
            message = segments.isEmpty ? "Hier fährt gerade nichts." : nil
        } catch is CancellationError {
            return
        } catch {
            message = error.localizedDescription
        }
    }
}

struct VehicleMarker: View {
    var vehicle: LiveVehicle

    static func color(_ p: LiveMap.Punctuality) -> Color {
        switch p {
        case .onTime: return Color.onTime
        case .slightly: return Color.orange
        case .late: return Color.late
        case .unknown: return Color.gray
        }
    }

    var body: some View {
        Text(vehicle.line)
            .font(.system(size: 10, weight: .bold))
            .lineLimit(1)
            .foregroundStyle(Color(hex: LineText.readableText(nil, on: vehicle.colorHex)))
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(Color(hex: vehicle.colorHex), in: Capsule())
            .overlay(Capsule().strokeBorder(Self.color(LiveMap.punctuality(vehicle.delay)), lineWidth: 2.5))
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}
