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

struct DestinationSuggestion: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String
    fileprivate let completion: MKLocalSearchCompletion?

    init(title: String, subtitle: String = "", completion: MKLocalSearchCompletion? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.completion = completion
    }
}

enum DestinationSuggestionResolution {
    case confirmed(MapDestination)
    case candidates([MapDestination])
}

@MainActor
protocol DestinationAutocompleting {
    func suggestions(for query: String) async throws -> [DestinationSuggestion]
    func resolve(_ suggestion: DestinationSuggestion) async throws -> DestinationSuggestionResolution
}

struct MapKitDestinationSearch: DestinationSearching, DestinationAutocompleting {
    // A ranking hint, not a country filter. Includes Jeju and the east coast.
    private static let korea = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 36, longitude: 127.8),
        span: MKCoordinateSpan(latitudeDelta: 6, longitudeDelta: 6)
    )

    func search(for query: String) async throws -> [MapDestination] {
        let request = MKLocalSearch.Request(naturalLanguageQuery: query, region: Self.korea)
        request.resultTypes = [.address, .pointOfInterest, .physicalFeature]
        let items = try await mapItems(for: request)
        return destinations(from: items)
    }

    func suggestions(for query: String) async throws -> [DestinationSuggestion] {
        try await SuggestionRequest(region: Self.korea).start(query: query)
    }

    func resolve(_ suggestion: DestinationSuggestion) async throws -> DestinationSuggestionResolution {
        guard let completion = suggestion.completion else { return .candidates([]) }
        let request = MKLocalSearch.Request(completion: completion)
        request.region = Self.korea
        request.regionPriority = .default
        let items = try await mapItems(for: request)
        let candidates = destinations(from: items, includeAddressContext: true)
        if let destination = Self.confirmedDestination(for: suggestion, in: candidates) {
            return .confirmed(destination)
        }
        // Preserve MapKit's candidate order, with the same readable addresses
        // as full-text results. Even a lone unconfirmed match requires a tap.
        return .candidates(destinations(from: items))
    }

    static func confirmedDestination(for suggestion: DestinationSuggestion, in candidates: [MapDestination]) -> MapDestination? {
        let title = words(in: suggestion.title)
        let address = Set(words(in: suggestion.subtitle))
        guard !title.isEmpty else { return nil }
        let matches = candidates.filter {
            words(in: $0.title) == title && address.isSubset(of: Set(words(in: $0.subtitle ?? "")))
        }
        // The completion builds a text query, not a unique MapKit item ID.
        // A matching name alone cannot disambiguate conflicting coordinates.
        guard let first = matches.first, matches.allSatisfy({
            $0.coordinate.latitude == first.coordinate.latitude && $0.coordinate.longitude == first.coordinate.longitude
        }) else { return nil }
        return first
    }

    private static func words(in text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    private func mapItems(for request: MKLocalSearch.Request) async throws -> [MKMapItem] {
        let search = MKLocalSearch(request: request)
        let response = try await withTaskCancellationHandler {
            try await search.start()
        } onCancel: {
            Task { @MainActor in search.cancel() }
        }
        return response.mapItems
    }

    private func destinations(from items: [MKMapItem], includeAddressContext: Bool = false) -> [MapDestination] {
        var seen = Set<MapDestination.ID>()
        return items.compactMap { item in
            guard let title = item.name, !title.isEmpty else { return nil }
            let coordinate: CLLocationCoordinate2D
            let subtitle: String?
            if #available(iOS 26, *) {
                coordinate = item.location.coordinate
                let address = item.addressRepresentations
                if includeAddressContext {
                    subtitle = [address?.fullAddress(includingRegion: true, singleLine: true),
                                address?.cityWithContext(.full), address?.regionName, item.address?.fullAddress]
                        .compactMap { $0 }
                        .joined(separator: ", ")
                } else {
                    subtitle = item.address?.fullAddress ?? address?.cityWithContext
                }
            } else {
                coordinate = item.placemark.coordinate
                let placemark = item.placemark
                var addressParts = Set([title])
                var parts = [placemark.thoroughfare, placemark.subLocality, placemark.locality,
                             placemark.administrativeArea, placemark.country]
                if includeAddressContext { parts += [placemark.subThoroughfare, placemark.postalCode, placemark.title] }
                subtitle = parts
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

// A separate completer per debounced request makes delegate messages
// attributable even when consecutive requests contain identical text.
@MainActor
private final class SuggestionRequest: NSObject, MKLocalSearchCompleterDelegate {
    private let completer = MKLocalSearchCompleter()
    private var continuation: CheckedContinuation<[DestinationSuggestion], Error>?

    init(region: MKCoordinateRegion) {
        super.init()
        completer.region = region
        completer.regionPriority = .default
        completer.resultTypes = [.address, .pointOfInterest, .physicalFeature]
    }

    func start(query: String) async throws -> [DestinationSuggestion] {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                completer.delegate = self
                completer.queryFragment = query
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        Task { @MainActor [weak self] in
            guard let self, continuation != nil else { return }
            let suggestions = self.completer.results.filter { !$0.title.isEmpty }.map {
                DestinationSuggestion(title: $0.title, subtitle: $0.subtitle, completion: $0)
            }
            self.finish(.success(suggestions))
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor [weak self] in self?.finish(.failure(error)) }
    }

    private func finish(_ result: Result<[DestinationSuggestion], Error>) {
        guard let continuation else { return }
        self.continuation = nil
        completer.delegate = nil
        completer.cancel()
        continuation.resume(with: result)
    }
}

@MainActor @Observable
final class DestinationSearchModel {
    enum State {
        case idle, loading, empty, failed, results([MapDestination])
        case suggestions([DestinationSuggestion]), resolving, suggestionChoices([MapDestination]), suggestionFailed
    }

    var query = "" {
        didSet {
            guard trimmedQuery != oldValue.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            loadSuggestions()
        }
    }
    private(set) var state: State = .idle
    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canSearch: Bool {
        guard !trimmedQuery.isEmpty else { return false }
        if case .loading = state { return false }
        return true
    }

    private let service: any DestinationSearching
    private let autocomplete: (any DestinationAutocompleting)?
    private let suggestionDelay: Duration
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var requestID: UUID?

    init(service: any DestinationSearching, autocomplete: (any DestinationAutocompleting)? = nil,
         suggestionDelay: Duration = .milliseconds(250)) {
        self.service = service
        self.autocomplete = autocomplete
        self.suggestionDelay = suggestionDelay
    }

    func submit() {
        guard canSearch else { return }
        let id = begin(.loading)
        let query = trimmedQuery
        let service = service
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
            self?.publish(nextState, for: id)
        }
    }

    func resolve(_ suggestion: DestinationSuggestion, onSelect: @escaping @MainActor (MapDestination) -> Void) {
        guard let autocomplete, case .suggestions(let suggestions) = state,
              suggestions.contains(where: { $0.id == suggestion.id }) else { return }
        let id = begin(.resolving)
        searchTask = Task { [weak self] in
            do {
                try Task.checkCancellation()
                switch try await autocomplete.resolve(suggestion) {
                case .confirmed(let destination):
                    guard self?.publish(.idle, for: id) == true else { return }
                    onSelect(destination)
                case .candidates(let candidates):
                    self?.publish(candidates.isEmpty ? .suggestionFailed : .suggestionChoices(candidates), for: id)
                }
            } catch {
                self?.publish(.suggestionFailed, for: id)
            }
        }
    }

    func chooseResult(id: MapDestination.ID, onSelect: (MapDestination) -> Void) {
        let candidates: [MapDestination]
        switch state {
        case .results(let results), .suggestionChoices(let results):
            candidates = results
        default:
            return
        }
        guard let destination = candidates.first(where: { $0.id == id }) else { return }
        cancel()
        onSelect(destination)
    }

    private func loadSuggestions() {
        let query = trimmedQuery
        guard !query.isEmpty, let autocomplete else {
            cancel()
            return
        }
        let id = begin(.idle)
        let delay = suggestionDelay
        searchTask = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
                try Task.checkCancellation()
                let suggestions = try await autocomplete.suggestions(for: query)
                self?.publish(suggestions.isEmpty ? .idle : .suggestions(suggestions), for: id)
            } catch {
                // Full-text submission is always available if suggestions fail.
                self?.publish(.idle, for: id)
            }
        }
    }

    func cancel() {
        invalidateRequest()
        state = .idle
    }

    private func begin(_ nextState: State) -> UUID {
        invalidateRequest()
        let id = UUID()
        requestID = id
        state = nextState
        return id
    }

    private func invalidateRequest() {
        requestID = nil
        searchTask?.cancel()
        searchTask = nil
    }

    @discardableResult
    private func publish(_ nextState: State, for id: UUID) -> Bool {
        // Providers can return after cancellation, including for A → B → A.
        guard requestID == id, !Task.isCancelled else { return false }
        requestID = nil
        searchTask = nil
        state = nextState
        return true
    }
}
