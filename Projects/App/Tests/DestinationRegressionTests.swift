import CoreLocation
import XCTest
@testable import App

@MainActor
private final class ControlledDestinationSearch: DestinationSearching {
    var started: ((Int, String) -> Void)?
    var finished: ((Int) -> Void)?
    private(set) var queries: [String] = []
    private var pending: [Int: CheckedContinuation<[MapDestination], Error>] = [:]

    func search(for query: String) async throws -> [MapDestination] {
        let index = queries.count
        queries.append(query)
        defer { finished?(index) }
        return try await withCheckedThrowingContinuation { continuation in
            pending[index] = continuation
            started?(index, query)
        }
    }

    func complete(_ index: Int, with results: [MapDestination]) {
        pending.removeValue(forKey: index)?.resume(returning: results)
    }
}

@MainActor
private final class ControlledAutocomplete: DestinationAutocompleting {
    var suggestionStarted: ((Int, String) -> Void)?
    var suggestionFinished: ((Int) -> Void)?
    var resolveStarted: ((Int) -> Void)?
    var resolveFinished: ((Int) -> Void)?
    private(set) var queries: [String] = []
    private var suggestionsPending: [Int: CheckedContinuation<[DestinationSuggestion], Error>] = [:]
    private var resolutionsPending: [Int: CheckedContinuation<DestinationSuggestionResolution, Error>] = [:]
    private(set) var resolveCount = 0

    func suggestions(for query: String) async throws -> [DestinationSuggestion] {
        let index = queries.count
        queries.append(query)
        defer { suggestionFinished?(index) }
        return try await withCheckedThrowingContinuation {
            suggestionsPending[index] = $0
            suggestionStarted?(index, query)
        }
    }

    func resolve(_ suggestion: DestinationSuggestion) async throws -> DestinationSuggestionResolution {
        let index = resolveCount
        resolveCount += 1
        defer { resolveFinished?(index) }
        return try await withCheckedThrowingContinuation {
            resolutionsPending[index] = $0
            resolveStarted?(index)
        }
    }

    func completeSuggestions(_ index: Int, _ result: Result<[DestinationSuggestion], Error>) {
        suggestionsPending.removeValue(forKey: index)?.resume(with: result)
    }

    func completeResolution(_ index: Int, _ result: Result<DestinationSuggestionResolution, Error>) {
        resolutionsPending.removeValue(forKey: index)?.resume(with: result)
    }
}

@MainActor
final class DestinationAutocompleteRegressionTests: XCTestCase {
    private let failure = NSError(domain: "test", code: 1)

    func testRepeatedQueryCannotPublishSupersededSuggestions() async {
        let search = ControlledDestinationSearch()
        let autocomplete = ControlledAutocomplete()
        let model = DestinationSearchModel(service: search, autocomplete: autocomplete, suggestionDelay: .zero)
        let started = (0..<3).map { expectation(description: "suggestion \($0) started") }
        let finished = (0..<3).map { expectation(description: "suggestion \($0) finished") }
        autocomplete.suggestionStarted = { index, _ in started[index].fulfill() }
        autocomplete.suggestionFinished = { finished[$0].fulfill() }

        for (index, query) in ["부산", "Busan", "부산"].enumerated() {
            model.query = query
            await fulfillment(of: [started[index]], timeout: 10)
        }
        XCTAssertEqual(autocomplete.queries, ["부산", "Busan", "부산"])
        autocomplete.completeSuggestions(2, .success([DestinationSuggestion(title: "Newest")]))
        await fulfillment(of: [finished[2]], timeout: 10)
        autocomplete.completeSuggestions(0, .success([DestinationSuggestion(title: "Stale")]))
        autocomplete.completeSuggestions(1, .success([]))
        await fulfillment(of: [finished[0], finished[1]], timeout: 10)
        await drainMainQueue()
        guard case .suggestions(let suggestions) = model.state else { return XCTFail("Expected suggestions") }
        XCTAssertEqual(suggestions.map(\.title), ["Newest"])
        XCTAssertTrue(search.queries.isEmpty, "Typing must not start a full-text search")
    }

    func testClearAndCancelSuppressLateSuggestions() async {
        let autocomplete = ControlledAutocomplete()
        let model = DestinationSearchModel(service: ControlledDestinationSearch(), autocomplete: autocomplete, suggestionDelay: .zero)
        let started = (0..<2).map { expectation(description: "suggestion \($0) started") }
        let finished = (0..<2).map { expectation(description: "suggestion \($0) finished") }
        autocomplete.suggestionStarted = { index, _ in started[index].fulfill() }
        autocomplete.suggestionFinished = { finished[$0].fulfill() }
        model.query = "Busan"
        await fulfillment(of: [started[0]], timeout: 10)
        model.query = ""
        autocomplete.completeSuggestions(0, .success([DestinationSuggestion(title: "Stale")]))
        await fulfillment(of: [finished[0]], timeout: 10)
        await drainMainQueue()
        guard case .idle = model.state else { return XCTFail("Clear must leave idle state") }
        XCTAssertFalse(model.canSearch)

        model.query = "부산"
        await fulfillment(of: [started[1]], timeout: 10)
        model.cancel()
        autocomplete.completeSuggestions(1, .success([DestinationSuggestion(title: "Stale")]))
        await fulfillment(of: [finished[1]], timeout: 10)
        await drainMainQueue()
        guard case .idle = model.state else { return XCTFail("Cancel must leave idle state") }
    }

    func testSubmitSupersedesAutocompleteAndReturnsFullTextResults() async {
        let search = ControlledDestinationSearch()
        let autocomplete = ControlledAutocomplete()
        let model = DestinationSearchModel(service: search, autocomplete: autocomplete, suggestionDelay: .zero)
        let suggestionStarted = expectation(description: "suggestions started")
        let suggestionFinished = expectation(description: "suggestions finished")
        let searchStarted = expectation(description: "search started")
        let searchFinished = expectation(description: "search finished")
        autocomplete.suggestionStarted = { _, _ in suggestionStarted.fulfill() }
        autocomplete.suggestionFinished = { _ in suggestionFinished.fulfill() }
        search.started = { _, _ in searchStarted.fulfill() }
        search.finished = { _ in searchFinished.fulfill() }
        model.query = " Busan "
        await fulfillment(of: [suggestionStarted], timeout: 10)
        model.submit()
        await fulfillment(of: [searchStarted], timeout: 10)
        XCTAssertEqual(search.queries, ["Busan"])
        autocomplete.completeSuggestions(0, .success([DestinationSuggestion(title: "Stale")]))
        await fulfillment(of: [suggestionFinished], timeout: 10)
        search.complete(0, with: [destination("Busan")])
        await fulfillment(of: [searchFinished], timeout: 10)
        await drainMainQueue()
        guard case .results(let results) = model.state else { return XCTFail("Expected full-text results") }
        XCTAssertEqual(results.map(\.title), ["Busan"])
    }

    func testSuggestionAndResolutionFailuresAllowFullTextFallback() async {
        let search = ControlledDestinationSearch()
        let autocomplete = ControlledAutocomplete()
        let model = DestinationSearchModel(service: search, autocomplete: autocomplete, suggestionDelay: .zero)
        let started = (0..<2).map { expectation(description: "suggestion \($0) started") }
        let finished = (0..<2).map { expectation(description: "suggestion \($0) finished") }
        let resolutionStarted = expectation(description: "resolution started")
        let resolutionFinished = expectation(description: "resolution finished")
        let searchStarted = expectation(description: "fallback search started")
        let searchFinished = expectation(description: "fallback search finished")
        autocomplete.suggestionStarted = { index, _ in started[index].fulfill() }
        autocomplete.suggestionFinished = { finished[$0].fulfill() }
        autocomplete.resolveStarted = { _ in resolutionStarted.fulfill() }
        autocomplete.resolveFinished = { _ in resolutionFinished.fulfill() }
        search.started = { _, _ in searchStarted.fulfill() }
        search.finished = { _ in searchFinished.fulfill() }
        model.query = "Bu"
        await fulfillment(of: [started[0]], timeout: 10)
        autocomplete.completeSuggestions(0, .failure(failure))
        await fulfillment(of: [finished[0]], timeout: 10)
        await drainMainQueue()
        guard case .idle = model.state else { return XCTFail("Suggestion failure must recover to idle") }
        XCTAssertTrue(model.canSearch)

        model.query = "Busan"
        await fulfillment(of: [started[1]], timeout: 10)
        let suggestion = DestinationSuggestion(title: "Busan")
        autocomplete.completeSuggestions(1, .success([suggestion]))
        await fulfillment(of: [finished[1]], timeout: 10)
        await drainMainQueue()
        var selections: [String] = []
        model.resolve(suggestion) { selections.append($0.title) }
        await fulfillment(of: [resolutionStarted], timeout: 10)
        autocomplete.completeResolution(0, .failure(failure))
        await fulfillment(of: [resolutionFinished], timeout: 10)
        await drainMainQueue()
        guard case .suggestionFailed = model.state else { return XCTFail("Expected recoverable resolution failure") }
        XCTAssertTrue(selections.isEmpty)
        XCTAssertTrue(model.canSearch)
        model.submit()
        await fulfillment(of: [searchStarted], timeout: 10)
        search.complete(0, with: [destination("Busan fallback")])
        await fulfillment(of: [searchFinished], timeout: 10)
        await drainMainQueue()
        guard case .results(let results) = model.state else { return XCTFail("Expected fallback results") }
        XCTAssertEqual(results.map(\.title), ["Busan fallback"])
    }

    func testEditingDuringResolutionCannotSelectStaleDestination() async {
        let autocomplete = ControlledAutocomplete()
        let model = DestinationSearchModel(service: ControlledDestinationSearch(), autocomplete: autocomplete, suggestionDelay: .zero)
        let started = (0..<2).map { expectation(description: "suggestion \($0) started") }
        let finished = (0..<2).map { expectation(description: "suggestion \($0) finished") }
        let resolutionStarted = expectation(description: "resolution started")
        let resolutionFinished = expectation(description: "resolution finished")
        autocomplete.suggestionStarted = { index, _ in started[index].fulfill() }
        autocomplete.suggestionFinished = { finished[$0].fulfill() }
        autocomplete.resolveStarted = { _ in resolutionStarted.fulfill() }
        autocomplete.resolveFinished = { _ in resolutionFinished.fulfill() }
        model.query = "Busan"
        await fulfillment(of: [started[0]], timeout: 10)
        let suggestion = DestinationSuggestion(title: "Busan")
        autocomplete.completeSuggestions(0, .success([suggestion]))
        await fulfillment(of: [finished[0]], timeout: 10)
        await drainMainQueue()
        var selections: [String] = []
        model.resolve(suggestion) { selections.append($0.title) }
        await fulfillment(of: [resolutionStarted], timeout: 10)
        model.query = "서울"
        await fulfillment(of: [started[1]], timeout: 10)
        autocomplete.completeResolution(0, .success(.confirmed(destination("Stale"))))
        autocomplete.completeSuggestions(1, .success([DestinationSuggestion(title: "서울")]))
        await fulfillment(of: [resolutionFinished, finished[1]], timeout: 10)
        await drainMainQueue()
        XCTAssertTrue(selections.isEmpty)
        guard case .suggestions(let suggestions) = model.state else { return XCTFail("Expected newer suggestions") }
        XCTAssertEqual(suggestions.map(\.title), ["서울"])
        model.resolve(suggestion) { selections.append($0.title) }
        XCTAssertEqual(autocomplete.resolveCount, 1, "A stale suggestion cannot be selected")
    }

    func testResolvingCurrentSuggestionSelectsConfirmedDestination() async {
        let autocomplete = ControlledAutocomplete()
        let model = DestinationSearchModel(service: ControlledDestinationSearch(), autocomplete: autocomplete, suggestionDelay: .zero)
        let suggestionStarted = expectation(description: "suggestions started")
        let suggestionFinished = expectation(description: "suggestions finished")
        let resolutionStarted = expectation(description: "resolution started")
        let resolutionFinished = expectation(description: "resolution finished")
        let selected = expectation(description: "destination selected")
        autocomplete.suggestionStarted = { _, _ in suggestionStarted.fulfill() }
        autocomplete.suggestionFinished = { _ in suggestionFinished.fulfill() }
        autocomplete.resolveStarted = { _ in resolutionStarted.fulfill() }
        autocomplete.resolveFinished = { _ in resolutionFinished.fulfill() }
        model.query = "부산"
        await fulfillment(of: [suggestionStarted], timeout: 10)
        let suggestion = DestinationSuggestion(title: "부산")
        autocomplete.completeSuggestions(0, .success([suggestion]))
        await fulfillment(of: [suggestionFinished], timeout: 10)
        await drainMainQueue()
        var titles: [String] = []
        model.resolve(suggestion) {
            titles.append($0.title)
            selected.fulfill()
        }
        await fulfillment(of: [resolutionStarted], timeout: 10)
        autocomplete.completeResolution(0, .success(.confirmed(destination("부산"))))
        await fulfillment(of: [resolutionFinished, selected], timeout: 10)
        XCTAssertEqual(titles, ["부산"])
        guard case .idle = model.state else { return XCTFail("Expected idle after selection") }
    }

    func testUnconfirmedCandidateRequiresExplicitCurrentSelection() async {
        let autocomplete = ControlledAutocomplete()
        let search = ControlledDestinationSearch()
        let model = DestinationSearchModel(service: search, autocomplete: autocomplete, suggestionDelay: .zero)
        let suggestionStarted = expectation(description: "suggestions started")
        let suggestionFinished = expectation(description: "suggestions finished")
        let resolutionStarted = expectation(description: "resolution started")
        let resolutionFinished = expectation(description: "resolution finished")
        autocomplete.suggestionStarted = { _, _ in suggestionStarted.fulfill() }
        autocomplete.suggestionFinished = { _ in suggestionFinished.fulfill() }
        autocomplete.resolveStarted = { _ in resolutionStarted.fulfill() }
        autocomplete.resolveFinished = { _ in resolutionFinished.fulfill() }
        model.query = "부산"
        await fulfillment(of: [suggestionStarted], timeout: 10)
        let suggestion = DestinationSuggestion(title: "대한민국 부산광역시")
        autocomplete.completeSuggestions(0, .success([suggestion]))
        await fulfillment(of: [suggestionFinished], timeout: 10)
        await drainMainQueue()
        var selections: [String] = []
        model.resolve(suggestion) { selections.append($0.title) }
        await fulfillment(of: [resolutionStarted], timeout: 10)
        let busan = destination("부산광역시")
        autocomplete.completeResolution(0, .success(.candidates([busan])))
        await fulfillment(of: [resolutionFinished], timeout: 10)
        await drainMainQueue()
        guard case .suggestionChoices(let choices) = model.state else { return XCTFail("Expected candidate choices") }
        XCTAssertEqual(choices.map(\.title), ["부산광역시"])
        XCTAssertTrue(selections.isEmpty, "A single unconfirmed candidate must not select itself")
        XCTAssertTrue(search.queries.isEmpty)
        model.chooseResult(id: destination("Wrong").id) { selections.append($0.title) }
        XCTAssertTrue(selections.isEmpty, "Unknown candidate IDs must be ignored")
        model.chooseResult(id: busan.id) { selections.append($0.title) }
        XCTAssertEqual(selections, ["부산광역시"])
        guard case .idle = model.state else { return XCTFail("Selection must clear choices") }
        model.chooseResult(id: busan.id) { selections.append($0.title) }
        XCTAssertEqual(selections.count, 1, "A stale candidate cannot be selected twice")
    }

    func testEmptyCandidatesAllowFullTextRecovery() async {
        let autocomplete = ControlledAutocomplete()
        let model = DestinationSearchModel(service: ControlledDestinationSearch(), autocomplete: autocomplete, suggestionDelay: .zero)
        let suggestionStarted = expectation(description: "suggestions started")
        let suggestionFinished = expectation(description: "suggestions finished")
        let resolutionStarted = expectation(description: "resolution started")
        let resolutionFinished = expectation(description: "resolution finished")
        autocomplete.suggestionStarted = { _, _ in suggestionStarted.fulfill() }
        autocomplete.suggestionFinished = { _ in suggestionFinished.fulfill() }
        autocomplete.resolveStarted = { _ in resolutionStarted.fulfill() }
        autocomplete.resolveFinished = { _ in resolutionFinished.fulfill() }
        model.query = "Busan"
        await fulfillment(of: [suggestionStarted], timeout: 10)
        let suggestion = DestinationSuggestion(title: "Busan")
        autocomplete.completeSuggestions(0, .success([suggestion]))
        await fulfillment(of: [suggestionFinished], timeout: 10)
        await drainMainQueue()
        var selections: [String] = []
        model.resolve(suggestion) { selections.append($0.title) }
        await fulfillment(of: [resolutionStarted], timeout: 10)
        autocomplete.completeResolution(0, .success(.candidates([])))
        await fulfillment(of: [resolutionFinished], timeout: 10)
        await drainMainQueue()
        guard case .suggestionFailed = model.state else { return XCTFail("Empty candidates must be recoverable") }
        XCTAssertTrue(model.canSearch)
        XCTAssertTrue(selections.isEmpty)
    }

    func testEditingBeforeCandidatesArriveSuppressesStaleChoices() async {
        let autocomplete = ControlledAutocomplete()
        let model = DestinationSearchModel(service: ControlledDestinationSearch(), autocomplete: autocomplete, suggestionDelay: .zero)
        let started = (0..<2).map { expectation(description: "suggestion \($0) started") }
        let finished = (0..<2).map { expectation(description: "suggestion \($0) finished") }
        let resolutionStarted = expectation(description: "resolution started")
        let resolutionFinished = expectation(description: "resolution finished")
        autocomplete.suggestionStarted = { index, _ in started[index].fulfill() }
        autocomplete.suggestionFinished = { finished[$0].fulfill() }
        autocomplete.resolveStarted = { _ in resolutionStarted.fulfill() }
        autocomplete.resolveFinished = { _ in resolutionFinished.fulfill() }
        model.query = "Busan"
        await fulfillment(of: [started[0]], timeout: 10)
        let suggestion = DestinationSuggestion(title: "Busan")
        autocomplete.completeSuggestions(0, .success([suggestion]))
        await fulfillment(of: [finished[0]], timeout: 10)
        await drainMainQueue()
        var selections: [String] = []
        model.resolve(suggestion) { selections.append($0.title) }
        await fulfillment(of: [resolutionStarted], timeout: 10)
        model.query = "서울"
        await fulfillment(of: [started[1]], timeout: 10)
        let stale = destination("Busan")
        autocomplete.completeResolution(0, .success(.candidates([stale])))
        autocomplete.completeSuggestions(1, .success([DestinationSuggestion(title: "서울")]))
        await fulfillment(of: [resolutionFinished, finished[1]], timeout: 10)
        await drainMainQueue()
        guard case .suggestions(let suggestions) = model.state else { return XCTFail("Expected newer suggestions") }
        XCTAssertEqual(suggestions.map(\.title), ["서울"])
        model.chooseResult(id: stale.id) { selections.append($0.title) }
        XCTAssertTrue(selections.isEmpty)
    }

    func testConfirmationRequiresMatchingTitleAddressAndUnambiguousCoordinates() {
        let suggestion = DestinationSuggestion(title: "Café Busan", subtitle: "Busan, Korea")
        let match = destination("Cafe Busan", subtitle: "Korea, Busan, Street 1")
        XCTAssertEqual(MapKitDestinationSearch.confirmedDestination(for: suggestion, in: [match])?.title, "Cafe Busan")
        XCTAssertNil(MapKitDestinationSearch.confirmedDestination(for: suggestion, in: [destination("Cafe Busan", subtitle: "Seoul, Korea")]))
        XCTAssertNil(MapKitDestinationSearch.confirmedDestination(for: suggestion, in: [destination("Other", subtitle: "Busan, Korea")]))
        let ambiguous = destination("Cafe Busan", subtitle: "Busan, Korea", latitude: 36)
        XCTAssertNil(MapKitDestinationSearch.confirmedDestination(for: suggestion, in: [match, ambiguous]))
        XCTAssertNil(MapKitDestinationSearch.confirmedDestination(for: DestinationSuggestion(title: "!!!"), in: [match]))
    }

    private func destination(_ title: String, subtitle: String? = nil, latitude: Double = 35) -> MapDestination {
        MapDestination(title: title, subtitle: subtitle, coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: 129))
    }

    private func drainMainQueue() async {
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        await fulfillment(of: [drained], timeout: 10)
    }
}

@MainActor
final class DestinationSearchRegressionTests: XCTestCase {
    func testSupersededQueryCannotOverwriteNewerIdenticalQuery() async {
        let service = ControlledDestinationSearch()
        let model = DestinationSearchModel(service: service)
        let started = (0..<3).map { expectation(description: "search \($0) started") }
        let finished = (0..<3).map { expectation(description: "search \($0) completed") }
        service.started = { index, _ in started[index].fulfill() }
        service.finished = { index in finished[index].fulfill() }

        model.query = "서울"
        model.submit()
        await fulfillment(of: [started[0]], timeout: 10)
        model.query = "Busan"
        model.submit()
        await fulfillment(of: [started[1]], timeout: 10)
        model.query = "서울"
        model.submit()
        await fulfillment(of: [started[2]], timeout: 10)
        XCTAssertEqual(service.queries, ["서울", "Busan", "서울"])

        let newest = MapDestination(title: "Newest Seoul", subtitle: nil,
                                    coordinate: CLLocationCoordinate2D(latitude: 37.5, longitude: 127))
        let stale = MapDestination(title: "Old Seoul", subtitle: nil,
                                  coordinate: CLLocationCoordinate2D(latitude: 37.6, longitude: 127))
        service.complete(2, with: [newest])
        await fulfillment(of: [finished[2]], timeout: 10)
        service.complete(0, with: [stale])
        service.complete(1, with: [])
        await fulfillment(of: [finished[0], finished[1]], timeout: 10)

        guard case .results(let results) = model.state else {
            return XCTFail("Expected latest search results")
        }
        XCTAssertEqual(results.map(\.title), ["Newest Seoul"])
        XCTAssertTrue(model.canSearch)
    }

}

private final class ControlledNearbyTours: NearbyToursLoading {
    private(set) var requests: [KGDataTourListRequest] = []
    private var completions: [KGDataTourManager.TourListCompletionHandler] = []

    func requestList(locale: Locale, type: KGDataTourInfo.ContentType?, location: CLLocationCoordinate2D,
                     radius: UInt, completion: @escaping KGDataTourManager.TourListCompletionHandler) -> KGDataTourListRequest? {
        let request = KGDataTourListRequest(locale: locale, type: type, location: location, radius: radius)
        requests.append(request)
        completions.append(completion)
        return request
    }

    func requestList(request: KGDataTourListRequest, completion: @escaping KGDataTourManager.TourListCompletionHandler) {
        requests.append(request)
        completions.append(completion)
    }

    func complete(_ index: Int, items: [KGDataTourInfo] = [], error: NSError? = nil) {
        completions[index](1, items, items.count, error)
    }
}

@MainActor
final class NearbyToursRegressionTests: XCTestCase {
    private let seoul = CLLocationCoordinate2D(latitude: 37.5, longitude: 127)

    func testFailureDoesNotCacheEmptyResponseAndRetryFetchesAgain() async {
        let service = ControlledNearbyTours()
        let model = TourListViewModel(service: service)
        model.location = seoul
        model.fetchList()
        XCTAssertTrue(model.isLoading)
        XCTAssertEqual(service.requests.count, 1)

        service.complete(0, error: NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet))
        await drainMainQueue()
        XCTAssertTrue(model.listFailed)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.coveredRadius, 0)

        model.fetchList()
        XCTAssertEqual(service.requests.count, 2, "Retry must not hit a cached failure")
        XCTAssertTrue(model.isLoading)
        XCTAssertFalse(model.listFailed)
        let item = place("1", latitude: seoul.latitude)
        service.complete(1, items: [item])
        await drainMainQueue()
        XCTAssertFalse(model.listFailed)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.infos.map(\.id), [1])
        XCTAssertEqual(model.coveredRadius, model.radius)
    }

    func testOlderResponseCannotPublishOrPolluteSameBucketCache() async {
        let service = ControlledNearbyTours()
        let model = TourListViewModel(service: service)
        model.location = seoul
        model.fetchList()
        model.location = CLLocationCoordinate2D(latitude: 37.5001, longitude: 127)
        model.fetchList(clearResults: true)
        XCTAssertEqual(service.requests.count, 2)

        service.complete(1, items: [place("2", latitude: 37.5001)])
        await drainMainQueue()
        service.complete(0, items: [place("1", latitude: 37.5)])
        await drainMainQueue()
        XCTAssertEqual(model.infos.map(\.id), [2])

        model.fetchList()
        XCTAssertEqual(service.requests.count, 2, "Expected a cache hit")
        XCTAssertEqual(model.infos.map(\.id), [2], "Stale response must not contaminate the cache")
    }

    private func place(_ id: String, latitude: Double) -> KGDataTourInfo {
        KGDataTourInfo([
            KGDataTourInfo.fieldNames.id: id as AnyObject,
            KGDataTourInfo.fieldNames.latitude: latitude as AnyObject,
            KGDataTourInfo.fieldNames.longitude: 127.0 as AnyObject,
        ])
    }

    private func drainMainQueue() async {
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        await fulfillment(of: [drained], timeout: 10)
    }
}
