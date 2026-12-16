import Foundation

/// Valhalla directions for one user-selected pair of points. The response's
/// travel times, maneuvers and other estimates never become workout samples.
public actor RoadRouting {
    public enum Profile: String { case pedestrian, bicycle }
    public typealias Point = ReconstructedRoute.Point
    public static let shared = RoadRouting()
    private var nextRequest = Date.distantPast
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 18
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func request(endpoint: URL, start: Point, end: Point, profile: Profile) throws -> URLRequest {
        guard endpoint.scheme == "https", endpoint.host != nil, endpoint.user == nil, endpoint.password == nil,
              start.valid, end.valid, start != end else { throw WorkoutError.invalid("Choose two different locations.") }
        let distance = Editing.geodesic(start.sample, end.sample)
        guard distance >= 5, distance <= 25_000 else {
            throw WorkoutError.invalid("Choose a point between 5 m and 25 km away or use a straight line.")
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("com.pacefolio.app", forHTTPHeaderField: "X-Client-Id")
        request.setValue("Pacefolio/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "locations": [start, end].map { ["lat": $0.latitude, "lon": $0.longitude] },
            "costing": profile.rawValue, "directions_type": "none", "shape_format": "polyline6"
        ])
        return request
    }

    public func path(endpoint: URL, start: Point, end: Point, profile: Profile) async throws -> [Point] {
        let request = try Self.request(endpoint: endpoint, start: start, end: end, profile: profile)
        while Date() < nextRequest {
            try await Task.sleep(for: .seconds(min(2, max(0, nextRequest.timeIntervalSinceNow))))
        }
        try Task.checkCancellation()
        nextRequest = Date().addingTimeInterval(1.2)
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw Self.unavailable }
        if http.statusCode == 429 {
            let delay = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60
            nextRequest = Date().addingTimeInterval(max(60, delay))
            throw WorkoutError.unsupported("Routing is busy. Wait a minute or draw this line directly.")
        }
        guard http.statusCode == 200 else { throw Self.unavailable }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 1_000_000 else { throw Self.unavailable }
            data.append(byte)
        }
        return try Self.decode(data)
    }

    private static var unavailable: WorkoutError {
        .unsupported("Couldn’t find a path. Try a closer point or draw this line directly.")
    }

    static func decode(_ data: Data) throws -> [Point] {
        struct Response: Decodable {
            struct Trip: Decodable {
                struct Leg: Decodable { let shape: String }
                let legs: [Leg]
                let status: Int
            }
            let trip: Trip
        }
        guard let reply = try? JSONDecoder().decode(Response.self, from: data), reply.trip.status == 0,
              reply.trip.legs.count == 1, let line = reply.trip.legs.first?.shape else { throw unavailable }
        var iterator = line.utf8.makeIterator()
        func delta(_ first: UInt8) throws -> Int {
            var byte = first
            var result = 0
            for shift in stride(from: 0, through: 30, by: 5) {
                guard (63...126).contains(byte) else { throw unavailable }
                let value = Int(byte) - 63
                result |= (value & 31) << shift
                if value < 32 { return result.isMultiple(of: 2) ? result >> 1 : ~(result >> 1) }
                guard let next = iterator.next() else { throw unavailable }
                byte = next
            }
            throw unavailable
        }
        var points = [Point]()
        var lat = 0, lon = 0
        while let next = iterator.next() {
            lat += try delta(next)
            guard let other = iterator.next() else { throw unavailable }
            lon += try delta(other)
            let point = Point(Double(lat) / 1e6, Double(lon) / 1e6)
            guard point.valid, points.count < ReconstructedRoute.limit else { throw unavailable }
            points.append(point)
        }
        guard points.count >= 2 else { throw unavailable }
        return points
    }
}
