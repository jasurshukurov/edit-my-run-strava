import Foundation

/// Only the evidence behind a confirmed estimate travels with a saved revision.
/// The search window does not represent a measured workout duration.
public struct PhoneRecovery: Codable, Equatable {
    public let windowStart: Date
    public let windowEnd: Date
    public let steps: Double?
    public let distanceMeters: Double
    public let stepLengthMeters: Double?
    public let synthetic: Bool
}

public struct MovementSample: Equatable {
    public enum Metric { case steps, meters }
    public let metric: Metric
    public let start: Date
    public let end: Date
    public let amount: Double
    public init(_ metric: Metric, start: Date, end: Date, amount: Double) {
        self.metric = metric
        self.start = start
        self.end = end
        self.amount = amount
    }
}

/// Work with one phone at a time. A total crossing a boundary cannot tell us how
/// much occurred inside the window. Exclude it rather than inventing a split.
public struct MovementEvidence {
    public let start: Date
    public let end: Date
    public let samples: [MovementSample]
    public let excluded: Int

    public init(start: Date, end: Date, samples: [MovementSample]) throws {
        guard (1...86_400).contains(end.timeIntervalSince(start)) else {
            throw WorkoutError.invalid("Choose an end after the start and a window of up to 24 hours.")
        }
        self.start = start
        self.end = end
        var kept: [MovementSample] = []
        var omitted = 0
        for metric in [MovementSample.Metric.steps, .meters] {
            let ordered = samples.filter {
                $0.metric == metric && $0.start < end && $0.end > start
            }.sorted { $0.start < $1.start }
            var priorEnd: Date?
            for (index, sample) in ordered.enumerated() {
                defer { priorEnd = max(priorEnd ?? sample.end, sample.end) }
                let priorOverlaps = priorEnd.map { $0 > sample.start } ?? false
                let nextOverlaps = index + 1 < ordered.count && ordered[index + 1].start < sample.end
                guard !priorOverlaps && !nextOverlaps, sample.start >= start, sample.end <= end,
                      sample.end > sample.start, sample.amount.isFinite, sample.amount >= 0 else {
                    omitted += 1
                    continue
                }
                kept.append(sample)
            }
        }
        self.samples = kept.sorted { $0.start < $1.start }
        excluded = omitted
    }

    public func total(_ metric: MovementSample.Metric, after cutoff: Date? = nil) -> Double? {
        let values = samples.filter { $0.metric == metric && $0.start >= (cutoff ?? start) }
        guard !values.isEmpty else { return nil }
        return values.reduce(0) { $0 + $1.amount }
    }

    public func estimate(stepLengthMeters: Double? = nil, synthetic: Bool = false) throws -> PhoneRecovery {
        let meters: Double
        if let length = stepLengthMeters {
            guard length > 0, length <= 3, let count = total(.steps), count > 0 else {
                throw WorkoutError.invalid("Enter your average length per step between 0 and 3 metres.")
            }
            meters = count * length
        } else {
            guard let value = total(.meters) else {
                throw WorkoutError.invalid("No walking or running distance in this window.")
            }
            meters = value
        }
        guard meters.isFinite, meters > 0 else { throw WorkoutError.invalid("The selected distance must be positive.") }
        return PhoneRecovery(windowStart: start, windowEnd: end, steps: total(.steps),
                             distanceMeters: meters, stepLengthMeters: stepLengthMeters, synthetic: synthetic)
    }

    public static func demonstration(start: Date) -> [MovementSample] {
        (0..<16).flatMap { i -> [MovementSample] in
            let first = start.addingTimeInterval(Double(i * 120))
            let last = first.addingTimeInterval(120)
            return [MovementSample(.steps, start: first, end: last, amount: 330),
                    MovementSample(.meters, start: first, end: last, amount: 318)]
        }
    }
}

extension Editing {
    /// Reapply totals to the unscaled recording or most recent timeline operation.
    /// Route-only edits leave the same sample indices and can be carried forward.
    public static func correctionBaseline(_ current: Revision, in entry: LibraryEntry) -> Revision {
        var source = current.timelineEdit == nil ? entry.original : current
        while source.edit != nil, let parent = entry.revisions.first(where: { $0.id == source.parent }) {
            source = parent
        }
        source.reconstruction = current.reconstruction
        guard current.workout.samples.count == source.workout.samples.count else { return source }
        for (i, point) in current.workout.samples.enumerated() where point.positionOrigin != nil {
            source.workout.samples[i].latitude = point.latitude
            source.workout.samples[i].longitude = point.longitude
            source.workout.samples[i].positionOrigin = point.positionOrigin
        }
        return source
    }
}
