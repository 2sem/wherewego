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
