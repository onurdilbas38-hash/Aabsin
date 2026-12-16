import AppIntents
import Foundation

/// Ort in den Widget-Einstellungen. Die Kennung enthält alle Daten, damit kein Nachschlagen nötig ist.
struct PlaceEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Ort" }
    static var defaultQuery = PlaceEntityQuery()

    var id: String
    var place: SavedPlace

    init(_ place: SavedPlace) {
        self.place = place
        id = (try? JSONEncoder().encode(place))?.base64EncodedString() ?? place.id
    }

    init?(id: String) {
        guard let data = Data(base64Encoded: id),
              let place = try? JSONDecoder().decode(SavedPlace.self, from: data) else { return nil }
        self.id = id
        self.place = place
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(place.name)", subtitle: "\(place.detail)")
    }
}

struct PlaceEntityQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [PlaceEntity] {
        identifiers.compactMap { PlaceEntity(id: $0) }
    }

    func entities(matching string: String) async throws -> [PlaceEntity] {
        guard string.count >= 2 else { return [] }
        return try await TransitAPI.shared.search(string, near: GeoPoint(lat: 51.1, lon: 6.95)).map { PlaceEntity($0) }
    }

    func suggestedEntities() async throws -> [PlaceEntity] { [] }
}

struct StopEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Haltestelle" }
    static var defaultQuery = StopEntityQuery()

    var id: String
    var place: SavedPlace

    init(_ place: SavedPlace) {
        let entity = PlaceEntity(place)
        id = entity.id
        self.place = place
    }

    init?(id: String) {
        guard let entity = PlaceEntity(id: id) else { return nil }
        self.id = id
        place = entity.place
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(place.name)", subtitle: "\(place.detail)")
    }
}

struct StopEntityQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [StopEntity] {
        identifiers.compactMap { StopEntity(id: $0) }
    }

    func entities(matching string: String) async throws -> [StopEntity] {
        guard string.count >= 2 else { return [] }
        return try await TransitAPI.shared.search(string, near: GeoPoint(lat: 51.1, lon: 6.95), stopsOnly: true)
            .map { StopEntity($0) }
    }

    func suggestedEntities() async throws -> [StopEntity] { [] }
}
