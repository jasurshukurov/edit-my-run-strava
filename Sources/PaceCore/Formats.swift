import Foundation

struct WorkoutXML {
    static func read(_ data: Data, format: SourceFormat, routeOnly: Bool = false) throws -> Workout {
        // Reject declarations before handing any input to the parser. UTF-8 is
        // required so a second encoding cannot hide a DTD or entity declaration.
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0"),
              !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY") else {
            throw WorkoutError.invalid("Use a UTF-8 workout XML file without entity declarations.")
        }
        let reader = Reader(format: format)
        reader.routeOnly = routeOnly
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), reader.valid,
              format == .gpx ? reader.tracks == 1 && !reader.workout.samples.isEmpty : reader.tracks == 1 && !reader.workout.laps.isEmpty else {
            throw WorkoutError.invalid("The XML is malformed or does not contain exactly one supported workout.")
        }
        var workout = reader.workout
        workout.start = workout.start ?? workout.samples.compactMap(\.time).min() ?? workout.laps.compactMap(\.start).min()
        workout.end = workout.samples.compactMap(\.time).max()
        if format == .tcx {
            let timer = workout.laps.compactMap { $0.durations.timer }
            workout.durations.timer = timer.count == workout.laps.count ? timer.reduce(0, +) : nil
            let distances = workout.laps.compactMap(\.distance)
            workout.distance = distances.count == workout.laps.count ? distances.reduce(0, +) : nil
            let calories = workout.laps.compactMap(\.calories)
            workout.calories = calories.count == workout.laps.count ? calories.reduce(0, +) : nil
        }
        return workout
    }

    static func date(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }

    private final class Reader: NSObject, XMLParserDelegate {
        let format: SourceFormat
        var workout = Workout()
        var stack: [String] = []
        var text = ""
        var valid = true
        var tracks = 0
        var routeOnly = false
        var segment = 0
        var sample: Sample?
        var lap: Interval?

        init(format: SourceFormat) { self.format = format }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            if stack.isEmpty {
                valid = format == .tcx ? name == "TrainingCenterDatabase" : name == "gpx"
            }
            guard valid, stack.count < 64, workout.samples.count < (routeOnly ? ReconstructedRoute.limit : 250_000) else {
                parser.abortParsing()
                return
            }
            stack.append(name)
            text = ""
            let path = stack.suffix(2).joined(separator: "/")
            switch (format, path) {
            case (.gpx, "gpx/rte") where routeOnly:
                tracks += 1
                segment += 1
            case (.gpx, "gpx/trk"):
                tracks += 1
                workout.title = "Recorded route"
            case (.gpx, "trk/trkseg"), (.tcx, "Lap/Track"): segment += 1
            case (.gpx, "trkseg/trkpt"), (.gpx, "rte/rtept"):
                if path == "rte/rtept" && !routeOnly { break }
                sample = Sample(latitude: numeric(attributes["lat"], min: -90, max: 90),
                                longitude: numeric(attributes["lon"], min: -180, max: 180), segment: segment)
            case (.tcx, "Activities/Activity"):
                tracks += 1
                switch attributes["Sport"] {
                case "Running": workout.sport = .run
                case "Biking": workout.sport = .ride
                default: break
                }
                workout.title = "Recorded \(workout.sport.rawValue.lowercased())"
            case (.tcx, "Activity/Lap"):
                lap = Interval(start: attributes["StartTime"].flatMap(WorkoutXML.date))
            case (.tcx, "Track/Trackpoint"): sample = Sample(segment: segment)
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard text.utf8.count + string.utf8.count <= 16_384 else {
                parser.abortParsing()
                return
            }
            text += string
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let path = stack.suffix(2).joined(separator: "/")
            if sample != nil {
                switch path {
                case "Track/Trackpoint", "trkseg/trkpt", "rte/rtept":
                    if let sample { workout.samples.append(sample) }
                    sample = nil
                case "Trackpoint/Time", "trkpt/time": if !routeOnly { sample?.time = WorkoutXML.date(value) }
                case "Trackpoint/AltitudeMeters", "trkpt/ele": sample?.altitude = numeric(value, min: -15_000)
                case "Position/LatitudeDegrees": sample?.latitude = numeric(value, min: -90, max: 90)
                case "Position/LongitudeDegrees": sample?.longitude = numeric(value, min: -180, max: 180)
                case "Trackpoint/DistanceMeters": sample?.distance = numeric(value)
                case "HeartRateBpm/Value", "TrackPointExtension/hr": sample?.heartRate = numeric(value)
                case "Trackpoint/Cadence", "TPX/RunCadence", "TrackPointExtension/cad": sample?.cadence = numeric(value)
                case "TPX/Speed": sample?.speed = numeric(value)
                case "TPX/Watts": sample?.power = numeric(value)
                default: break
                }
            } else {
                switch path {
                case "Activity/Lap":
                    if let lap { workout.laps.append(lap) }
                    lap = nil
                case "Activity/Id": workout.start = WorkoutXML.date(value)
                case "Activity/Notes", "trk/desc": workout.notes = value.isEmpty ? nil : value
                case "Lap/TotalTimeSeconds": lap?.durations.timer = numeric(value)
                case "Lap/DistanceMeters": lap?.distance = numeric(value)
                case "Lap/Calories": lap?.calories = numeric(value)
                case "trk/name": if !value.isEmpty { workout.title = value }
                default: break
                }
            }
            _ = stack.popLast()
            text = ""
        }

        private func numeric(_ string: String?, min: Double = 0, max: Double = 100_000_000) -> Double? {
            guard let string, let value = Double(string), value.isFinite, (min...max).contains(value) else { return nil }
            return value
        }
    }
}

public enum ExportFormat: String, CaseIterable, Identifiable {
    case routeGPX = "Reconstructed GPX", sourceGPX = "Attached GPX original"
    case original = "Original file", archive = "Original ZIP", fit = "Edited FIT", filteredFIT = "Filtered FIT", tcx = "TCX", gpx = "GPX", csv = "CSV", json = "JSON"
    public var id: Self { self }
    public var suffix: String {
        switch self {
        case .original: ""
        case .archive: "zip"
        case .routeGPX, .sourceGPX: "gpx"
        case .fit, .filteredFIT: "fit"
        default: rawValue.lowercased()
        }
    }
}

public enum WorkoutExport {
    public static func make(_ format: ExportFormat, revision: Revision) throws -> ExportArtifact {
        let workout = revision.workout
        switch format {
        case .filteredFIT: return try FilteredFIT.make(revision, streams: .all)
        case .json:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            return ExportArtifact(data: try encoder.encode(JSONRevision(schemaVersion: 1, revision: revision)),
                                  disclosures: ["Includes library summary, timestamps, metric origins, recognized samples, laps, splits and timer events. Includes confirmed phone recovery evidence when present. Original bytes and private FIT fields are in the source file."])
        case .csv:
            let header = "time_utc,latitude_deg,longitude_deg,altitude_m,cumulative_distance_m,speed_m_s,heart_rate_bpm,cadence_rpm,power_w,segment"
            let rows = workout.samples.map { point in
                [point.time.map(iso) ?? ""] + [point.latitude, point.longitude, point.altitude, point.distance, point.speed,
                                              point.heartRate, point.cadence, point.power].map { $0.map { String($0) } ?? "" }
                    + [point.segment.map { String($0) } ?? ""]
            }.map { $0.joined(separator: ",") }
            guard !rows.isEmpty else { throw WorkoutError.unsupported("CSV requires recorded samples. Use JSON for a manual summary.") }
            return artifact(([header] + rows).joined(separator: "\n") + "\n", [
                "Includes recognized samples in SI units. Summary totals, notes, laps, split details, events and vendor-specific fields are omitted."
            ])
        case .routeGPX:
            guard let route = revision.reconstruction else { throw WorkoutError.unsupported("Add a route first.") }
            return try route.exportGPX()
        case .gpx: return try gpx(workout)
        case .tcx: return try tcx(revision)
        default: throw WorkoutError.unsupported("This export requires the original workout file.")
        }
    }

    private struct JSONRevision: Codable {
        let schemaVersion: Int
        let revision: Revision
    }

    private static func gpx(_ workout: Workout) throws -> ExportArtifact {
        var segments: [String] = []
        var current = ""
        var previousSegment: Int?
        var previousTime: Date?
        var count = 0
        for sample in workout.samples {
            if sample.positionOrigin == nil && sample.latitude == nil && sample.longitude == nil && (sample.segment == -1 || sample.sourceRevision != nil) { continue }
            guard let lat = sample.latitude, let lon = sample.longitude else {
                if !current.isEmpty { segments.append(current); current = "" }
                previousTime = nil
                continue
            }
            let gap = sample.time.flatMap { time in previousTime.map { time.timeIntervalSince($0) } } ?? 0
            if !current.isEmpty && (sample.segment != previousSegment || gap > 60 || gap < 0) {
                segments.append(current)
                current = ""
            }
            previousSegment = sample.segment
            previousTime = sample.time
            count += 1
            current += "<trkpt lat=\"\(lat)\" lon=\"\(lon)\">"
            if let altitude = sample.altitude { current += "<ele>\(altitude)</ele>" }
            if let time = sample.time { current += "<time>\(iso(time))</time>" }
            current += "</trkpt>"
        }
        if !current.isEmpty { segments.append(current) }
        guard count > 0 else { throw WorkoutError.unsupported("GPX requires a recorded route. This workout has no GPS coordinates.") }
        let notes = workout.notes.map { "<desc>\(escape($0))</desc>" } ?? ""
        let tracks = segments.map { "<trkseg>\($0)</trkseg>" }.joined()
        return artifact("""
            <?xml version="1.0" encoding="UTF-8"?>
            <gpx version="1.1" creator="Pacefolio" xmlns="http://www.topografix.com/GPX/1/1">
            <trk><name>\(escape(workout.title))</name>\(notes)\(tracks)</trk></gpx>
            """, ["Includes recorded positions, available elevation, timestamps, title and notes. Corrected totals, laps, events and sensor metrics are omitted. A destination can calculate distance from the route."])
    }

    private static func tcx(_ revision: Revision) throws -> ExportArtifact {
        let workout = revision.workout
        guard let start = workout.start, let seconds = workout.durations[revision.basis],
              let distance = workout.distance, let calories = workout.calories,
              seconds > 0, calories <= 65_535 else {
            throw WorkoutError.unsupported("TCX needs a known start, duration, distance and calories. Use JSON to keep unknown values.")
        }
        let sport = workout.sport == .run ? "Running" : workout.sport == .ride ? "Biking" : "Other"
        var xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2" xmlns:ns3="http://www.garmin.com/xmlschemas/ActivityExtension/v2">
            <Activities><Activity Sport="\(sport)"><Id>\(iso(start))</Id>
            """
        let hasCompatibleLaps = !workout.laps.isEmpty && workout.laps.allSatisfy {
            $0.start != nil && $0.end != nil && $0.durations[revision.basis] != nil &&
                $0.distance != nil && $0.calories.map { (0...65_535).contains($0) } == true
        } && abs(workout.laps.compactMap(\.distance).reduce(0, +) - distance) < 0.05 &&
            abs(workout.laps.compactMap(\.calories).reduce(0, +) - calories) < 0.5 &&
            abs(workout.laps.compactMap { $0.durations[revision.basis] }.reduce(0, +) - seconds) < 0.1 &&
            workout.samples.allSatisfy { sample in
                guard let time = sample.time else { return true }
                return workout.laps.contains { time >= ($0.start ?? .distantFuture) && time <= ($0.end ?? .distantPast) }
            }
        let laps = hasCompatibleLaps ? workout.laps : [
            Interval(start: start, end: workout.end, durations: workout.durations, distance: distance, calories: calories)
        ]
        for (index, lap) in laps.enumerated() {
            let lapStart = lap.start ?? start
            let points = hasCompatibleLaps ? workout.samples.filter { sample in
                guard let time = sample.time, time >= lapStart, let lapEnd = lap.end else { return false }
                return index == laps.count - 1 ? time <= lapEnd : time < (laps[index + 1].start ?? lapEnd) && time <= lapEnd
            } : workout.samples
            xml += """
                <Lap StartTime="\(iso(lapStart))"><TotalTimeSeconds>\(lap.durations[revision.basis] ?? seconds)</TotalTimeSeconds><DistanceMeters>\(lap.distance ?? distance)</DistanceMeters><Calories>\(Int((lap.calories ?? calories).rounded()))</Calories><Intensity>Active</Intensity><TriggerMethod>Manual</TriggerMethod>
                """
            var prior: Sample?
            for sample in points {
                guard let time = sample.time else { continue }
                if let prior, prior.segment != sample.segment { xml += "</Track>" }
                if prior == nil || prior?.segment != sample.segment { xml += "<Track>" }
                xml += "<Trackpoint><Time>\(iso(time))</Time>"
                if let lat = sample.latitude, let lon = sample.longitude {
                    xml += "<Position><LatitudeDegrees>\(lat)</LatitudeDegrees><LongitudeDegrees>\(lon)</LongitudeDegrees></Position>"
                }
                if let altitude = sample.altitude { xml += "<AltitudeMeters>\(altitude)</AltitudeMeters>" }
                if let distance = sample.distance { xml += "<DistanceMeters>\(distance)</DistanceMeters>" }
                if let hr = sample.heartRate, (0...255).contains(hr) { xml += "<HeartRateBpm><Value>\(Int(hr.rounded()))</Value></HeartRateBpm>" }
                if workout.sport != .run, let cadence = sample.cadence, (0...254).contains(cadence) { xml += "<Cadence>\(Int(cadence.rounded()))</Cadence>" }
                if sample.speed != nil || sample.power != nil || workout.sport == .run && sample.cadence != nil {
                    xml += "<Extensions><ns3:TPX>"
                    if let speed = sample.speed { xml += "<ns3:Speed>\(speed)</ns3:Speed>" }
                    if workout.sport == .run, let cadence = sample.cadence { xml += "<ns3:RunCadence>\(Int(cadence.rounded()))</ns3:RunCadence>" }
                    if let power = sample.power { xml += "<ns3:Watts>\(Int(power.rounded()))</ns3:Watts>" }
                    xml += "</ns3:TPX></Extensions>"
                }
                xml += "</Trackpoint>"
                prior = sample
            }
            if prior != nil { xml += "</Track>" }
            xml += "</Lap>"
        }
        if let notes = workout.notes { xml += "<Notes>\(escape(notes))</Notes>" }
        xml += "</Activity></Activities></TrainingCenterDatabase>"
        return artifact(xml, [
            "Includes the \(revision.basis.rawValue.lowercased()) duration, distance, calories, notes and supported timed samples. Title, FIT events, splits and vendor-specific fields are omitted.",
            hasCompatibleLaps ? "Recorded lap boundaries are included." : "TCX uses a single summary lap. Recorded lap boundaries are omitted because they are absent or cannot represent these totals."
        ])
    }

    private static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func escape(_ value: String) -> String {
        let filtered = value.unicodeScalars.filter { scalar in
            [9, 10, 13].contains(scalar.value) || (32...0xD7FF).contains(scalar.value) ||
                (0xE000...0xFFFD).contains(scalar.value) || scalar.value >= 0x10000
        }
        return String(String.UnicodeScalarView(filtered)).replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func artifact(_ string: String, _ disclosures: [String]) -> ExportArtifact {
        ExportArtifact(data: Data(string.utf8), disclosures: disclosures)
    }
}
