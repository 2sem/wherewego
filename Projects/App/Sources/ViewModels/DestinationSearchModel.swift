import CoreLocation
import MapKit
import Observation

struct MapDestination: Identifiable {
    struct ID: Hashable {
        let title: String
        let subtitle: String?
        let latitude: Double
        let longitude: Double
    }

    let title: String
    let subtitle: String?
    let coordinate: CLLocationCoordinate2D

    var id: ID {
        ID(title: title, subtitle: subtitle, latitude: coordinate.latitude, longitude: coordinate.longitude)
    }
}

@MainActor
protocol DestinationSearching {
    func search(for query: String) async throws -> [MapDestination]
}

struct MapKitDestinationSearch: DestinationSearching {
    // A ranking hint, not a country filter. Includes Jeju and the east coast.
    private static let korea = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 36, longitude: 127.8),
        span: MKCoordinateSpan(latitudeDelta: 6, longitudeDelta: 6)
    )

    func search(for query: String) async throws -> [MapDestination] {
        let request = MKLocalSearch.Request(naturalLanguageQuery: query, region: Self.korea)
        request.resultTypes = [.address, .pointOfInterest, .physicalFeature]
        let search = MKLocalSearch(request: request)
        let response = try await withTaskCancellationHandler {
            try await search.start()
        } onCancel: {
            Task { @MainActor in search.cancel() }
        }

        var seen = Set<MapDestination.ID>()
        return response.mapItems.compactMap { item in
            guard let title = item.name, !title.isEmpty else { return nil }
            let coordinate: CLLocationCoordinate2D
            let subtitle: String?
            if #available(iOS 26, *) {
                coordinate = item.location.coordinate
                subtitle = item.address?.fullAddress ?? item.addressRepresentations?.cityWithContext
            } else {
                coordinate = item.placemark.coordinate
                let placemark = item.placemark
                var addressParts = Set([title])
                subtitle = [placemark.thoroughfare, placemark.subLocality, placemark.locality,
                            placemark.administrativeArea, placemark.country]
                    .compactMap { $0 }
                    .filter { addressParts.insert($0).inserted }
                    .joined(separator: ", ")
            }
            guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
            let result = MapDestination(title: title, subtitle: subtitle == title || subtitle == "" ? nil : subtitle,
                                        coordinate: coordinate)
            return seen.insert(result.id).inserted ? result : nil
        }
    }
}

@MainActor @Observable
final class DestinationSearchModel {
    enum State {
        case idle, loading, empty, failed, results([MapDestination])
    }

    var query = "" {
        didSet {
            guard trimmedQuery != oldValue.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            cancel()
            state = .idle
        }
    }
    private(set) var state: State = .idle
    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canSearch: Bool { !trimmedQuery.isEmpty && searchTask == nil }

    private let service: any DestinationSearching
    private var searchTask: Task<Void, Never>?

    init(service: any DestinationSearching) {
        self.service = service
    }

    func submit() {
        guard canSearch else { return }
        let query = trimmedQuery
        let service = service
        state = .loading
        searchTask = Task { [weak self] in
            let nextState: State
            do {
                try Task.checkCancellation()
                let results = try await service.search(for: query)
                nextState = results.isEmpty ? .empty : .results(results)
            } catch let error as MKError where error.code == .placemarkNotFound {
                nextState = .empty
            } catch {
                nextState = .failed
            }
            // A provider may complete despite cancellation (including A → B → A).
            guard !Task.isCancelled, let self else { return }
            self.searchTask = nil
            self.state = nextState
        }
    }

    func cancel() {
        searchTask?.cancel()
        searchTask = nil
        if case .loading = state { state = .idle }
    }
}
