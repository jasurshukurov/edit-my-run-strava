import Foundation
@testable import PaceCore
import XCTest

final class RoadRoutingTests: XCTestCase {
    typealias Point = ReconstructedRoute.Point

    func testSnapUndoAndReload() throws {
        let initial = Point(37, -122)
        let points = [Point(37.0001, -122), Point(37.0004, -122.001), Point(37.001, -122.001)]
        var route = ReconstructedRoute.drawing()
        try route.add(initial)
        let start = route
        try route.addRoad(points, to: points[2], profile: .pedestrian)
        XCTAssertEqual(route.drawn, points)
        XCTAssertEqual(route.drawingPins, [points[0], points[2]])
        XCTAssertTrue(route.followsRoads)
        XCTAssertTrue(String(decoding: try route.exportGPX().data, as: UTF8.self).contains("OpenStreetMap"))
        try route.add(.init(37.003, -122))
        var saved = try JSONDecoder().decode(ReconstructedRoute.self, from: JSONEncoder().encode(route))
        XCTAssertEqual(saved.drawingPins.count, 3)
        saved.undo()
        XCTAssertEqual(saved.drawingPins, [points[0], points[2]])
        XCTAssertTrue(saved.followsRoads)
        saved.undo()
        XCTAssertEqual(saved, start)
        let recorded = Revision(workout: Workout(samples: [Sample(latitude: 37, longitude: -122)]))
        var extensionRoute = try ReconstructedRoute.fromRecording(recorded, extend: true)
        try extensionRoute.addRoad(points, to: points[2], profile: .bicycle)
        XCTAssertEqual(extensionRoute.base.first?.first, initial)
        XCTAssertEqual(try extensionRoute.attaching(to: recorded).workout, recorded.workout)
        extensionRoute.undo()
        XCTAssertEqual(extensionRoute.last, initial)
    }

    func testRejectsBadRoadsWithoutPartialChanges() throws {
        var route = ReconstructedRoute.drawing()
        try route.add(Point(0, 0))
        let prior = route
        for points in [[], [Point(1, 2)], [Point(0, 0), Point(12, 11)], [Point(0, 0), Point(92, 0), Point(0.01, 0)]] {
            XCTAssertThrowsError(try route.addRoad(points, to: Point(0.01, 0), profile: .pedestrian))
            XCTAssertEqual(route, prior)
        }
        for encoded in ["", "?", "______", "????????~", "zzzzzzzzzzzz", "日本"] {
            let body = Data(#"{"trip":{"status":0,"legs":[{"shape":"\#(encoded)"}]}}"#.utf8)
            XCTAssertThrowsError(try RoadRouting.decode(body))
        }
        let body = Data(#"{"trip":{"status":0,"legs":[{"shape":"??gE?"}]}}"#.utf8)
        XCTAssertEqual(try RoadRouting.decode(body), [Point(0,0), Point(0.0001,0)])
    }

    func testRequestContainsOnlyEndpointsAndRoutingOptions() throws {
        let endpoint = URL(string: "https://routing.invalid/route")!
        let a = Point(37, -122), b = Point(37.001, -122)
        let request = try RoadRouting.request(endpoint: endpoint, start: a, end: b, profile: .bicycle)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["locations", "costing", "directions_type", "shape_format"])
        XCTAssertEqual(json["costing"] as? String, "bicycle")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertThrowsError(try RoadRouting.request(endpoint: endpoint, start: a, end: a, profile: .pedestrian))
        XCTAssertThrowsError(try RoadRouting.request(endpoint: endpoint, start: a, end: Point(50, 0), profile: .pedestrian))
    }

    func testLiveDemoServiceOnlyWithExplicitOptIn() async throws {
        guard ProcessInfo.processInfo.environment["PACEFOLIO_LIVE_ROAD_TEST"] == "1" else {
            throw XCTSkip("Opt in to a single request using the published synthetic example.")
        }
        let start = Point(37.7681, -122.4769), end = Point(37.7708, -122.4755)
        let points = try await RoadRouting.shared.path(
            endpoint: URL(string: "https://valhalla1.openstreetmap.de/route")!,
            start: start, end: end, profile: .pedestrian)
        var route = ReconstructedRoute.drawing()
        try route.add(start)
        try route.addRoad(points, to: end, profile: .pedestrian)
        XCTAssertTrue(route.followsRoads)
        XCTAssertGreaterThan(route.count, 3)
    }

    func testSyntheticValhallaResponseWhenProvided() throws {
        guard let path = ProcessInfo.processInfo.environment["PACEFOLIO_ROAD_FIXTURE"] else { throw XCTSkip("Optional directions response") }
        let points = try RoadRouting.decode(Data(contentsOf: URL(fileURLWithPath: path)))
        var route = ReconstructedRoute.drawing()
        try route.add(Point(37.7681, -122.4769))
        try route.addRoad(points, to: Point(37.7708, -122.4755), profile: .pedestrian)
        XCTAssertGreaterThan(route.count, 4)
        XCTAssertGreaterThan(route.meters, 300)
        XCTAssertLessThan(route.meters, 1500)
    }
}
