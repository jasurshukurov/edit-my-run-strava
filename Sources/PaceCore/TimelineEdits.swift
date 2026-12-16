import CoreLocation
import Foundation

public struct TimelineEdit: Codable, Equatable {
    public enum Kind: String, Codable { case trim, gps, merge }
    public let kind: Kind
    public var start: Date?
    public var end: Date?
    public var gpsSections: [Int]?
    public var otherRevision: UUID?
    public var mergePreference: MergePreference?
    public var gap: Double?
    public var overlap: Double?
}

public struct GPSSection: Identifiable, Equatable {
    public let id: Int
    public let indices: [Int]
    public let start: Date
    public let end: Date
    public let meters: Double
}

public enum RecordingChoice: String, Codable, CaseIterable, Identifiable {
    case first = "This recording", second = "Other recording"
    public var id: Self { self }
}

public struct MergePreference: Codable, Equatable {
    public var route: RecordingChoice = .first
    public var sensors: RecordingChoice = .first
    public var totals: RecordingChoice = .first
    public init() {}
}

extension Editing {
    public static func trim(_ source: Revision, start: Date, end: Date) throws -> Revision {
        let original = source.workout
        guard let first = original.start, let last = original.end, first <= start, start < end, end <= last,
              first != start || end != last else {
            throw WorkoutError.invalid("Choose a shorter interval within the recorded start and end.")
        }
        guard source.kind != .manual else {
            throw WorkoutError.unsupported("Timeline edits require a recording.")
        }
        var workout = original
        workout.start = start
        workout.end = end
        workout.durations = clippedDurations(original, start...end)
        let base = distanceAnchor(original, start)
        let endpoint = distanceAnchor(original, end)
        workout.distance = distanceDelta(base, endpoint)
        workout.samples = original.samples.compactMap { sample in
            guard let time = sample.time, (start...end).contains(time) else { return nil }
            var point = sample
            point.distance = distanceDelta(base, sample.distance)
            return point
        }
        workout.events = original.events.filter { $0.time.map((start...end).contains) == true }
        workout.laps = original.laps.compactMap { clip($0, to: start...end, in: original) }
        workout.splits = original.splits.compactMap { clip($0, to: start...end, in: original) }
        workout.calories = completeCalories(workout.laps, across: start...end)
        var revision = Revision(workout: workout, kind: .correction, parent: source.id)
        revision.distanceOrigin = workout.distance == nil ? nil : .derived
        revision.calorieOrigin = workout.calories == nil ? nil : .derived
        revision.seriesOrigin = workout.samples.contains { $0.distance != nil } ? .derived : nil
        revision.timelineEdit = TimelineEdit(kind: .trim, start: start, end: end)
        return revision
    }

    public static func gpsSections(_ workout: Workout) -> [GPSSection] {
        var groups: [[Int]] = []
        var group: [Int] = []
        var previous: Sample?
        for (index, point) in workout.samples.enumerated() {
            // Health streams can contain rows that represent heart rate only.
            if point.positionOrigin == nil && point.latitude == nil && point.longitude == nil && point.distance == nil &&
                (point.segment == -1 || point.sourceRevision != nil) { continue }
            let gap = point.time.flatMap { date in previous?.time.map { date.timeIntervalSince($0) } }
            if gap.map({ $0 <= 0 || $0 > 60 }) != false || point.segment != previous?.segment ||
                point.latitude == nil || point.longitude == nil {
                if group.count > 1 { groups.append(group) }
                group = []
            }
            if point.time != nil, point.latitude != nil, point.longitude != nil { group.append(index) }
            previous = point
        }
        if group.count > 1 { groups.append(group) }
        return groups.enumerated().compactMap { index, indices in
            guard let first = indices.first.flatMap({ workout.samples[$0].time }),
                  let last = indices.last.flatMap({ workout.samples[$0].time }) else { return nil }
            return GPSSection(id: index, indices: indices, start: first, end: last,
                              meters: zip(indices, indices.dropFirst()).reduce(0) {
                $0 + geodesic(workout.samples[$1.0], workout.samples[$1.1])
            })
        }
    }

    public static func recalculateGPS(_ source: Revision, selection: Set<Int>) throws -> Revision {
        let sections = gpsSections(source.workout).filter { selection.contains($0.id) }
        guard !sections.isEmpty, sections.count == selection.count else {
            throw WorkoutError.invalid("Select at least one recorded GPS section.")
        }
        var workout = source.workout
        for index in workout.samples.indices { workout.samples[index].distance = nil }
        var total = 0.0
        for section in sections {
            for (position, index) in section.indices.enumerated() {
                if position > 0 {
                    total += geodesic(workout.samples[section.indices[position - 1]], workout.samples[index])
                }
                workout.samples[index].distance = total
            }
        }
        func recalculated(_ interval: Interval) -> Interval {
            var result = interval
            guard let start = interval.start, let end = interval.end,
                  sections.contains(where: { $0.start <= start && $0.end >= end }) else {
                result.distance = nil
                return result
            }
            result.distance = distanceDelta(distanceAnchor(workout, start), distanceAnchor(workout, end))
            return result
        }
        workout.laps = workout.laps.map(recalculated)
        workout.splits = workout.splits.map(recalculated)
        workout.distance = total
        var revision = Revision(workout: workout, kind: .correction, parent: source.id)
        revision.distanceOrigin = .derived
        revision.calorieOrigin = source.calorieOrigin
        revision.seriesOrigin = .derived
        revision.timelineEdit = TimelineEdit(kind: .gps, gpsSections: selection.sorted())
        return revision
    }

    public static func merge(_ first: Revision, _ second: Revision, preferences: MergePreference) throws -> Revision {
        let left = first.workout
        let right = second.workout
        guard first.id != second.id, first.kind != .manual, second.kind != .manual,
              left.sport == right.sport,
              let a = left.start, let b = left.end, a < b,
              let c = right.start, let d = right.end, c < d else {
            throw WorkoutError.unsupported("Choose two distinct recordings of the same sport with known start and end times.")
        }
        let start = min(a, c)
        let end = max(b, d)
        let gap = max(0, max(a, c).timeIntervalSince(min(b, d)))
        let overlap = max(0, min(b, d).timeIntervalSince(max(a, c)))
        let limits = Array(Set([a, b, c, d])).sorted()
        let windows: [(ClosedRange<Date>, Revision)] = zip(limits, limits.dropFirst()).compactMap { start, end in
            let leftContains = a <= start && end <= b
            let rightContains = c <= start && end <= d
            if leftContains && rightContains { return (start...end, preferences.totals == .first ? first : second) }
            if leftContains { return (start...end, first) }
            if rightContains { return (start...end, second) }
            return nil
        }
        var combined: [(ClosedRange<Date>, Revision)] = []
        for (range, revision) in windows {
            if let previous = combined.last, previous.1.id == revision.id, previous.0.upperBound == range.lowerBound {
                combined[combined.count - 1] = (previous.0.lowerBound...range.upperBound, revision)
            } else { combined.append((range, revision)) }
        }

        var merged = Workout(sport: left.sport, title: "Merged \(left.sport.rawValue.lowercased())",
                             start: start, end: end, durations: Durations(elapsed: end.timeIntervalSince(start)))
        var distances: [Double] = []
        var timers: [Double] = []
        var calories: [Double] = []
        for (range, revision) in combined {
            let source = revision.workout
            if range.lowerBound == source.start, range.upperBound == source.end, let total = source.distance {
                distances.append(total)
            } else if let distance = distanceDelta(distanceAnchor(source, range.lowerBound), distanceAnchor(source, range.upperBound)) {
                distances.append(distance)
            }
            if let timer = clippedDurations(source, range).timer { timers.append(timer) }
            if range.lowerBound == source.start, range.upperBound == source.end, let value = source.calories {
                calories.append(value)
            } else if let value = completeCalories(source.laps.filter {
                guard let lower = $0.start, let upper = $0.end else { return false }
                return range.contains(lower) && range.contains(upper)
            }, across: range) {
                calories.append(value)
            }
        }
        if distances.count == combined.count { merged.distance = distances.reduce(0, +) }
        if timers.count == combined.count { merged.durations.timer = timers.reduce(0, +) }
        if calories.count == combined.count { merged.calories = calories.reduce(0, +) }
        for (source, other, identity, choice) in [(first, c...d, 0, RecordingChoice.first), (second, a...b, 1, .second)] {
            for original in source.workout.samples {
                guard let time = original.time else { continue }
                let inOverlap = other.contains(time)
                var sample = original
                sample.sourceRevision = source.id
                sample.distance = nil
                if inOverlap && preferences.route != choice {
                    sample.latitude = nil
                    sample.longitude = nil
                    sample.altitude = nil
                }
                if inOverlap && preferences.sensors != choice {
                    sample.heartRate = nil
                    sample.cadence = nil
                    sample.power = nil
                    sample.speed = nil
                }
                if sample.latitude != nil && sample.longitude != nil {
                    sample.segment = (original.segment ?? 0) * 2 + identity
                }
                if sample.latitude != nil || sample.altitude != nil || sample.heartRate != nil ||
                    sample.cadence != nil || sample.power != nil || sample.speed != nil {
                    merged.samples.append(sample)
                }
            }
        }
        merged.samples.sort { ($0.time ?? start) < ($1.time ?? start) }
        var result = Revision(workout: merged, kind: .correction, parent: first.id)
        result.distanceOrigin = merged.distance == nil ? nil : .derived
        result.calorieOrigin = merged.calories == nil ? nil : .derived
        result.timelineEdit = TimelineEdit(kind: .merge, otherRevision: second.id,
                                          mergePreference: preferences, gap: gap, overlap: overlap)
        return result
    }

    static func geodesic(_ first: Sample, _ second: Sample) -> Double {
        guard let a = first.latitude, let b = first.longitude, let c = second.latitude, let d = second.longitude else { return 0 }
        return CLLocation(latitude: a, longitude: b).distance(from: CLLocation(latitude: c, longitude: d))
    }

    private static func distanceAnchor(_ workout: Workout, _ time: Date) -> Double? {
        for sample in workout.samples where sample.time == time {
            if let distance = sample.distance { return distance }
        }
        // Session summary boundaries do not tell us a missing cumulative value at an interior trim point.
        if time == workout.end, let total = workout.distance, workout.samples.compactMap(\.distance).last == total {
            return total
        }
        return nil
    }

    private static func distanceDelta(_ start: Double?, _ end: Double?) -> Double? {
        guard let start, let end, end >= start else { return nil }
        return end - start
    }

    private static func clippedDurations(_ workout: Workout, _ range: ClosedRange<Date>) -> Durations {
        if range.lowerBound == workout.start && range.upperBound == workout.end { return workout.durations }
        let duration = range.upperBound.timeIntervalSince(range.lowerBound)
        var result = Durations(elapsed: duration)
        guard let start = workout.start, let end = workout.end, let timer = workout.durations.timer else { return result }
        if abs(timer - end.timeIntervalSince(start)) < 0.001 {
            result.timer = duration
            return result
        }
        let events = workout.events.filter { $0.kind == 0 }.compactMap { event in
            event.time.map { (time: $0, action: event.action) }
        }.sorted { $0.time < $1.time }
        var open: Date?
        var intervals: [ClosedRange<Date>] = []
        for event in events where (start...end).contains(event.time) {
            if event.action == 0, open == nil { open = event.time }
            if [1, 4, 8, 9].contains(event.action ?? 255), let begin = open {
                intervals.append(begin...event.time)
                open = nil
            }
        }
        if let open { intervals.append(open...end) }
        let total = intervals.reduce(0) { $0 + $1.upperBound.timeIntervalSince($1.lowerBound) }
        guard abs(total - timer) <= 1 else { return result }
        result.timer = intervals.reduce(0) { sum, interval in
            sum + max(0, min(interval.upperBound, range.upperBound).timeIntervalSince(max(interval.lowerBound, range.lowerBound)))
        }
        return result
    }

    private static func clip(_ interval: Interval, to range: ClosedRange<Date>, in workout: Workout) -> Interval? {
        guard let first = interval.start, let last = interval.end else { return nil }
        let start = max(first, range.lowerBound)
        let end = min(last, range.upperBound)
        guard end > start else { return nil }
        if start == first && end == last { return interval }
        return Interval(start: start, end: end, durations: clippedDurations(workout, start...end),
                        distance: distanceDelta(distanceAnchor(workout, start), distanceAnchor(workout, end)))
    }

    private static func completeCalories(_ laps: [Interval], across range: ClosedRange<Date>) -> Double? {
        var cursor = range.lowerBound
        var sum = 0.0
        for lap in laps {
            guard let calories = lap.calories, lap.start == cursor, let end = lap.end, end > cursor else { return nil }
            cursor = end
            sum += calories
        }
        return cursor == range.upperBound ? sum : nil
    }
}
