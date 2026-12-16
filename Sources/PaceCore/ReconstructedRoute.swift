import Foundation

/// Geometry for a user's reference map, deliberately separate from workout samples.
public struct ReconstructedRoute: Codable, Equatable {
    public struct Point: Codable, Equatable {
        public let latitude: Double
        public let longitude: Double
        public init(_ latitude: Double, _ longitude: Double) {
            self.latitude = latitude
            self.longitude = longitude
        }
        var valid: Bool { (-90...90).contains(latitude) && (-180...180).contains(longitude) }
        var sample: Sample { Sample(latitude: latitude, longitude: longitude) }
    }

    public enum Origin: String, Codable {
        case drawing = "Drawn by you", recording = "Extended from GPS"
        case previous = "Reused route", gpx = "Imported GPX"
    }

    public let origin: Origin
    public let sourceRevision: UUID?
    public let sourceHash: String?
    public let base: [[Point]]
    public private(set) var drawn: [Point] = []
    // An optional history keeps older, straight-line-only revisions readable.
    private struct SnappedLeg: Codable, Equatable {
        let start: Int
        let end: Int
        let initialPin: Point?
        let profile: String
    }
    private var snappedLegs: [SnappedLeg]?
    private var reusedRoads: Bool?
    public var followsRoads: Bool { reusedRoads == true || snappedLegs?.isEmpty == false }
    public static let limit = 50_000
    public static let maximumBytes = 12 * 1024 * 1024

    private init(_ origin: Origin, _ sections: [[Point]], revision: UUID? = nil, hash: String? = nil) {
        self.origin = origin
        base = sections
        sourceRevision = revision
        sourceHash = hash
    }

    public static func drawing() -> Self { Self(.drawing, []) }

    public static func fromRecording(_ revision: Revision, extend: Bool) throws -> Self {
        let sections = try sections(from: revision.workout.samples)
        return Self(extend ? .recording : .previous, sections, revision: revision.id)
    }

    public static func reuse(_ revision: Revision) throws -> Self {
        if let route = revision.reconstruction {
            try route.validate()
            var result = Self(.previous, route.sections, revision: revision.id)
            if route.followsRoads { result.reusedRoads = true }
            return result
        }
        return try fromRecording(revision, extend: false)
    }

    public static func importGPX(_ bytes: Data) throws -> Self {
        guard !bytes.isEmpty, bytes.count <= maximumBytes else {
            throw WorkoutError.invalid("Choose a nonempty GPX of up to 12 MB.")
        }
        let workout = try WorkoutXML.read(bytes, format: .gpx, routeOnly: true)
        guard workout.samples.allSatisfy({ $0.latitude != nil && $0.longitude != nil }) else {
            throw WorkoutError.invalid("The GPX has a point with missing or invalid coordinates.")
        }
        let route = Self(.gpx, try sections(from: workout.samples), hash: Library.hash(bytes))
        try route.validate()
        return route
    }

    private static func sections(from samples: [Sample]) throws -> [[Point]] {
        var result: [[Point]] = []
        var current: [Point] = []
        var previous: Sample?
        var count = 0
        for sample in samples {
            if sample.positionOrigin == nil && sample.latitude == nil && sample.longitude == nil &&
                (sample.sourceRevision != nil || sample.segment == -1) { continue }
            let interval = sample.time.flatMap { time in previous?.time.map { time.timeIntervalSince($0) } }
            if sample.latitude == nil || sample.longitude == nil || sample.segment != previous?.segment ||
                interval.map({ $0 > 60 || $0 <= 0 }) == true {
                if !current.isEmpty { result.append(current); current = [] }
            }
            previous = sample
            guard let lat = sample.latitude, let lon = sample.longitude else { continue }
            let point = Point(lat, lon)
            guard point.valid else { throw WorkoutError.invalid("A route point is outside the map.") }
            count += 1
            guard count <= limit else { throw WorkoutError.invalid("Choose a shorter route with up to 50,000 points.") }
            current.append(point)
        }
        if !current.isEmpty { result.append(current) }
        guard !result.isEmpty else { throw WorkoutError.invalid("This recording has no route. Try another workout or draw a route.") }
        return result
    }

    public var sections: [[Point]] {
        guard !base.isEmpty else { return drawn.isEmpty ? [] : [drawn] }
        guard !drawn.isEmpty else { return base }
        var parts = base
        parts[parts.count - 1].append(contentsOf: drawn)
        return parts
    }

    /// Points the user placed, excluding intermediate geometry returned by routing.
    public var drawingPins: [Point] {
        var pins = [Point]()
        var offset = 0
        for leg in snappedLegs ?? [] {
            guard leg.start >= offset, leg.end > leg.start, leg.end <= drawn.count else { continue }
            pins.append(contentsOf: drawn[offset..<leg.start])
            pins.append(drawn[leg.end - 1])
            offset = leg.end
        }
        pins.append(contentsOf: drawn[offset...])
        return pins
    }

    public var count: Int { base.reduce(drawn.count) { $0 + $1.count } }
    public var last: Point? { drawn.last ?? base.last?.last }
    public var meters: Double {
        sections.reduce(0) { total, points in
            total + zip(points, points.dropFirst()).reduce(0) { $0 + Editing.geodesic($1.0.sample, $1.1.sample) }
        }
    }

    public mutating func add(_ point: Point) throws {
        guard point.valid else { throw WorkoutError.invalid("Enter a latitude from −90 to 90 and longitude from −180 to 180.") }
        guard point != last else { throw WorkoutError.invalid("Choose a different point to extend your route.") }
        guard count < Self.limit else { throw WorkoutError.invalid("A route can contain up to 50,000 points.") }
        drawn.append(point)
    }

    public mutating func addRoad(_ points: [Point], to target: Point, profile: RoadRouting.Profile) throws {
        guard let last, target.valid, target != last, points.count >= 2, points.count <= Self.limit,
              points.allSatisfy(\.valid), let first = points.first, let end = points.last,
              Editing.geodesic(first.sample, last.sample) <= 80,
              Editing.geodesic(end.sample, target.sample) <= 80 else {
            throw WorkoutError.invalid("No nearby path between these points. Try a closer point or a straight line.")
        }
        // Only a new drawing's first pin can move to the path. Never shift recorded GPS.
        let adjustStart = base.isEmpty && drawn.count == 1
        let start = drawn.count
        var path: [Point] = []
        var previous = adjustStart ? first : last
        for point in points where point != previous {
            path.append(point)
            previous = point
        }
        guard !path.isEmpty, first != end, count + path.count <= Self.limit else {
            throw WorkoutError.invalid("Try a shorter segment with two distinct road points.")
        }
        if adjustStart { drawn[0] = first }
        drawn.append(contentsOf: path)
        let leg = SnappedLeg(start: start, end: drawn.count, initialPin: adjustStart ? last : nil, profile: profile.rawValue)
        if snappedLegs == nil { snappedLegs = [] }
        snappedLegs?.append(leg)
    }

    public mutating func undo() {
        if let leg = snappedLegs?.last, leg.end == drawn.count, leg.start >= 0, leg.start < drawn.count {
            drawn.removeSubrange(leg.start...)
            if let original = leg.initialPin, drawn.count == 1 { drawn[0] = original }
            _ = snappedLegs?.popLast()
            if snappedLegs?.isEmpty == true { snappedLegs = nil }
        } else { _ = drawn.popLast() }
    }
    public mutating func resetDrawing() { drawn.removeAll(); snappedLegs = nil }

    public func validate() throws {
        guard count <= Self.limit, sections.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.valid) }) else {
            throw WorkoutError.invalid("Check the coordinates and route size.")
        }
        guard origin != .recording || !drawn.isEmpty else {
            throw WorkoutError.invalid("Add a point beyond the end of the recorded route.")
        }
        guard count >= 2, meters > 0 else {
            throw WorkoutError.invalid("Add at least two different points in the same section.")
        }
    }

    public func attaching(to revision: Revision) throws -> Revision {
        try validate()
        guard self != revision.reconstruction else { throw WorkoutError.invalid("Make a change before saving.") }
        var copy = revision
        copy.parent = revision.id
        copy.created = Date()
        copy.id = UUID()
        if copy.kind == .original { copy.kind = .correction }
        copy.reconstruction = self
        return copy
    }

    public func exportGPX() throws -> ExportArtifact {
        try validate()
        let tracks = sections.map { section in
            let points = section.map { "<trkpt lat=\"\($0.latitude)\" lon=\"\($0.longitude)\"/>" }.joined()
            return "<trkseg>\(points)</trkseg>"
        }.joined()
        let credit = followsRoads ? " Includes estimated paths © OpenStreetMap contributors, https://www.openstreetmap.org/copyright" : ""
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Pacefolio" xmlns="http://www.topografix.com/GPX/1/1">
        <trk><name>Reconstructed route</name><desc>User reconstruction. \(origin.rawValue). Untimed reference map.\(credit)</desc>\(tracks)</trk>
        </gpx>
        """
        return ExportArtifact(data: Data(xml.utf8), disclosures: [
            "Reconstructed route only. Includes locations and section breaks. No times, sensors or workout totals. Use this GPX as a route, not a timed activity."
        ])
    }
}
