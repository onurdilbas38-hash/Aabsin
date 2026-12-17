import MapKit
import SwiftUI

/// Karte mit allen Haltestellen im Ausschnitt.
struct StopMapView: View {
    var onPick: (SavedPlace) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(LocationService.self) private var location
    @State private var position: MapCameraPosition = .region(MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 51.17, longitude: 7.08),
        span: MKCoordinateSpan(latitudeDelta: 0.015, longitudeDelta: 0.015)))
    @State private var region: MKCoordinateRegion?
    @State private var stops: [SavedPlace] = []
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Map(position: $position) {
                ForEach(stops) { stop in
                    Annotation(stop.name, coordinate: stop.point.clCoordinate) {
                        Button { pick(stop) } label: {
                            Image(systemName: "tram.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(Color.white)
                                .frame(width: 30, height: 30)
                                .background(Color.accentColor, in: Circle())
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(Text(stop.name))
                    }
                }
                UserAnnotation()
            }
            .mapStyle(.standard(pointsOfInterest: .excludingAll))
            .onMapCameraChange(frequency: .onEnd) { context in region = context.region }
            .overlay(alignment: .bottom) {
                if let message {
                    Text(message)
                        .font(.footnote.weight(.medium))
                        .padding(12)
                        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                        .padding(.bottom, 24)
                }
            }
            .navigationTitle("Haltestellen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } }
            }
            .task {
                guard let point = try? await location.current() else { return }
                position = .region(MKCoordinateRegion(
                    center: point.clCoordinate, span: MKCoordinateSpan(latitudeDelta: 0.012, longitudeDelta: 0.012)))
            }
            .task(id: region.map { "\($0.center.latitude),\($0.center.longitude),\($0.span.latitudeDelta)" }) {
                await load()
            }
        }
    }

    private func pick(_ stop: SavedPlace) {
        onPick(stop)
        dismiss()
    }

    private func load() async {
        guard let region else { return }
        guard region.span.latitudeDelta < 0.06 else {
            stops = []
            message = "Zoome näher heran, um Haltestellen zu sehen."
            return
        }
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        do {
            let center = GeoPoint(lat: region.center.latitude, lon: region.center.longitude)
            let found = try await TransitAPI.shared.stops(around: center, lat: region.span.latitudeDelta / 2,
                                                          lon: region.span.longitudeDelta / 2)
            guard !Task.isCancelled else { return }
            stops = Array(found.sorted { center.distance(to: $0.point) < center.distance(to: $1.point) }.prefix(120))
            message = nil
        } catch is CancellationError {
            return
        } catch {
            message = "Haltestellen gerade nicht abrufbar."
        }
    }
}
