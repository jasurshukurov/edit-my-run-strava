import Foundation

public enum Editing {
    public static func correction(from original: Revision, edit: Correction, parent: UUID? = nil) throws -> Revision {
        try validate(edit.distance, upper: 42_949_672.94, label: "distance")
        try validate(edit.calories, upper: 65_534, label: "calories", zero: true)
        var result = Revision(workout: original.workout, kind: .correction, parent: parent ?? original.id)
        result.reconstruction = original.reconstruction
        result.edit = edit
        result.timelineEdit = original.timelineEdit
        result.distanceOrigin = original.distanceOrigin
        result.calorieOrigin = original.calorieOrigin
        result.seriesOrigin = original.seriesOrigin
        result.basis = edit.basis
        if let distance = edit.distance {
            result.workout.distance = distance
            result.distanceOrigin = .userEntered
            if edit.rescale {
                guard let originalDistance = original.workout.distance, originalDistance > 0,
                      result.workout.samples.contains(where: { $0.distance != nil }) else {
                    throw WorkoutError.unsupported("Scaling requires a positive recorded total and cumulative distance samples.")
                }
                let recorded = original.workout.samples.compactMap(\.distance)
                let tolerance = max(0.10, originalDistance * 0.005)
                guard let final = recorded.last, final > 0, abs(final - originalDistance) <= tolerance,
                      zip(recorded, recorded.dropFirst()).allSatisfy({ $0 <= $1 }) else {
                    throw WorkoutError.unsupported("Cumulative distance does not follow the session total. Turn off rescaling to correct only the summary.")
                }
                let ratio = distance / originalDistance
                for index in result.workout.samples.indices {
                    result.workout.samples[index].distance = scaled(original.workout.samples[index].distance, distance / final)
                }
                let laps = original.workout.laps.compactMap(\.distance)
                if !original.workout.laps.isEmpty {
                    let sum = laps.reduce(0, +)
                    guard laps.count == original.workout.laps.count, sum > 0, abs(sum - originalDistance) <= tolerance else {
                        throw WorkoutError.unsupported("Lap distances do not add up to the session. Turn off rescaling to correct only the summary.")
                    }
                    // Allocate whole centimeters by rounded boundaries, avoiding accumulated rounding error.
                    var cumulative = 0.0
                    var written = 0.0
                    for index in laps.indices {
                        cumulative += laps[index]
                        let endpoint = (cumulative / sum * distance * 100).rounded()
                        result.workout.laps[index].distance = (endpoint - written) / 100
                        written = endpoint
                    }
                }
                for index in result.workout.splits.indices {
                    result.workout.splits[index].distance = scaled(result.workout.splits[index].distance, ratio)
                }
                result.seriesOrigin = .derived
            }
        }
        if let calories = edit.calories {
            result.workout.calories = calories.rounded()
            result.calorieOrigin = .userEntered
        }
        if let sport = edit.sport { result.workout.sport = sport }
        if let title = edit.title, !title.isEmpty { result.workout.title = title }
        if let notes = edit.notes { result.workout.notes = notes.isEmpty ? nil : notes }
        return result
    }

    public static func manual(from original: Revision, distance: Double, duration: Double?, start: Date?,
                              parent: UUID? = nil) throws -> Revision {
        try validate(distance, upper: 42_949_672.94, label: "distance")
        try validate(duration, upper: 4_294_967.294, label: "duration")
        var workout = Workout(sport: original.workout.sport, title: "Manual \(original.workout.sport.rawValue.lowercased())",
                              start: start, durations: .init(reported: duration), distance: distance)
        workout.timeZoneOffset = start.map { TimeZone.current.secondsFromGMT(for: $0) }
        var revision = Revision(workout: workout, kind: .manual, parent: parent ?? original.id)
        revision.distanceOrigin = .userEntered
        return revision
    }

    static func scaled(_ value: Double?, _ ratio: Double) -> Double? {
        value.map { ($0 * ratio * 100).rounded() / 100 }
    }

    private static func validate(_ value: Double?, upper: Double, label: String, zero: Bool = false) throws {
        if let value, !value.isFinite || value < 0 || (!zero && value == 0) || value > upper {
            throw WorkoutError.invalid("Enter a valid \(label) within the supported range.")
        }
    }
}

public struct ExportArtifact {
    public let data: Data
    public let disclosures: [String]
    public init(data: Data, disclosures: [String]) {
        self.data = data
        self.disclosures = disclosures
    }
}

extension FIT {
    public func edited(_ edit: Correction) throws -> ExportArtifact {
        let original = workout
        let corrected = try Editing.correction(from: Revision(workout: original), edit: edit).workout
        let sessions = messages.filter { $0.global == 18 }
        guard sessions.count == 1 else {
            throw WorkoutError.unsupported("Edited FIT export supports one session. Export the original to retain multisport sessions.")
        }
        let session = sessions[0]
        try checkChronology(original, requireTimeline: edit.rescale)
        var disclosures = ["FIT definitions, timestamps, events, GPS, sensor fields and developer bytes are carried forward. Vendor-specific fields may still describe the original totals."]
        if primaryEnd + 2 < bytes.count {
            disclosures.append("The chained sensor sections are preserved byte for byte. Separate high-resolution heart-rate messages are available in the FIT file only.")
        }
        if edit.title != nil || edit.notes != nil {
            disclosures.append("Title and notes are saved in the library and JSON. This edited FIT cannot carry them.")
        }
        var output = bytes
        var averageFields = 0
        var timerMissing = false

        @discardableResult
        func write(_ message: FITMessage, _ field: UInt8, _ value: Double?, required: Bool = false) throws -> Bool {
            guard let value else { return false }
            guard let target = message.fields[field] else {
                if required {
                    throw WorkoutError.unsupported("The source FIT is missing a summary field needed for this edit. Use JSON or TCX where available.")
                }
                return false
            }
            let length = target.field.size
            let type = target.field.type
            guard (length == 1 && [0, 2].contains(type)) || (length == 2 && type == 0x84) ||
                  (length == 4 && type == 0x86), value.isFinite, value >= 0,
                  value.rounded() < Double((UInt64(1) << (length * 8)) - 1) else {
                throw WorkoutError.unsupported("The corrected value exceeds a field’s FIT precision or range.")
            }
            let integer = UInt64(value.rounded())
            for index in 0..<length {
                let shift = (target.bigEndian ? length - 1 - index : index) * 8
                output[target.offset + index] = UInt8(truncatingIfNeeded: integer >> shift)
            }
            guard Self.integer(output, target.offset, length, target.bigEndian) == integer else {
                throw WorkoutError.invalid("An edited FIT field did not round-trip.")
            }
            return true
        }

        func average(_ message: FITMessage, fields: [UInt8], distance: Double, timer: UInt8) throws {
            for field in fields where uint(message, field) != nil {
                if let seconds = number(message, timer, scale: 1000), seconds > 0 {
                    try write(message, field, distance / seconds * 1000)
                    averageFields += 1
                    if message.global == 18, let old = number(message, field, scale: 1000) {
                        let name = field == 124 ? "Enhanced session average speed" : "Session average speed"
                        let before = old.formatted(.number.precision(.fractionLength(3)))
                        let after = (distance / seconds).formatted(.number.precision(.fractionLength(3)))
                        disclosures.append("\(name): \(before) → \(after) m/s.")
                    }
                } else {
                    timerMissing = true
                }
            }
        }

        if let distance = edit.distance {
            guard (distance * 100).rounded() > 0 else {
                throw WorkoutError.invalid("FIT distance must round to at least 0.01 m.")
            }
            try write(session, 9, distance * 100, required: true)
            try average(session, fields: [14, 124], distance: (distance * 100).rounded() / 100, timer: 8)
            if edit.rescale, let baseline = original.distance, baseline > 0 {
                guard !messages.contains(where: { $0.global == 20 && $0.fields[8] != nil }) else {
                    throw WorkoutError.unsupported("This FIT uses packed speed and distance. Export a summary-only correction or choose JSON.")
                }
                let ratio = distance / baseline
                let records = messages.filter { $0.global == 20 }
                let laps = messages.filter { $0.global == 19 }
                if let count = uint(session, 26), count != laps.count {
                    throw WorkoutError.unsupported("The session’s lap count disagrees with the recorded laps.")
                }
                for (record, point) in zip(records, corrected.samples) {
                    if let value = point.distance { try write(record, 5, value * 100, required: true) }
                }
                for (lap, interval) in zip(laps, corrected.laps) {
                    if let value = interval.distance {
                        try write(lap, 9, value * 100, required: true)
                        try average(lap, fields: [13, 110], distance: value, timer: 8)
                    }
                }
                let intervals: [(Int, UInt8, UInt8, UInt8, UInt8?)] = [
                    (142, 9, 13, 8, nil), (312, 3, 4, 2, nil), (313, 5, 6, 4, 60)
                ]
                for (global, distanceField, speedField, timer, maxDistanceField) in intervals {
                    for message in messages where message.global == global {
                        if let value = Editing.scaled(number(message, distanceField, scale: 100), ratio) {
                            try write(message, distanceField, value * 100)
                            try average(message, fields: [speedField], distance: value, timer: timer)
                        }
                        if let maxDistanceField, let value = number(message, maxDistanceField, scale: 100) {
                            try write(message, maxDistanceField, value * ratio * 100)
                        }
                    }
                }
                disclosures.append("Cumulative distance, laps and available split distances are derived. Record speed and recorded maximum speed stay as measured.")
            } else {
                disclosures.append("The corrected session distance can disagree with recorded cumulative distance, lap distances and the GPS route.")
            }
        }

        if let calories = edit.calories {
            try write(session, 11, calories, required: true)
            disclosures.append("The entered calories replace FIT session total calories. Per-lap and sensor calorie fields retain source values.")
        }

        if let sport = edit.sport {
            try write(session, 5, Double(sport.fitCode), required: true)
            try write(session, 6, 0)
            if session.fields[110] != nil {
                disclosures.append("The source device’s sport profile label is preserved.")
            }
            for message in messages {
                let fields: (UInt8, UInt8)
                switch message.global {
                case 12: fields = (0, 1)
                case 19: fields = (25, 39)
                case 142: fields = (23, 32)
                case 312: fields = (11, 12)
                case 313: fields = (1, 2)
                default: continue
                }
                try write(message, fields.0, Double(sport.fitCode))
                try write(message, fields.1, 0)
            }
        }

        if timerMissing {
            disclosures.append("An average speed field retains its source value because a positive timer duration is missing.")
        }
        if averageFields > 0 {
            disclosures.append("\(averageFields) exported average speed fields are recomputed from corrected distance and FIT timer time. The pace preview uses your selected time basis.")
        }
        let crc = Self.crc(output.prefix(primaryEnd))
        output[primaryEnd] = UInt8(truncatingIfNeeded: crc)
        output[primaryEnd + 1] = UInt8(crc >> 8)
        let data = Data(output)
        let validated = try FIT(data).workout
        guard validated.samples.count == original.samples.count, validated.laps.count == original.laps.count,
              validated.start == original.start, validated.end == original.end,
              validated.events == original.events, validated.durations == original.durations,
              validated.samples == corrected.samples, validated.laps == corrected.laps,
              validated.splits == corrected.splits, validated.sport == corrected.sport,
              edit.distance.map({ validated.distance == ($0 * 100).rounded() / 100 }) ?? true,
              edit.calories.map({ validated.calories == $0.rounded() }) ?? true else {
            throw WorkoutError.invalid("The exported FIT did not pass the workout round-trip check.")
        }
        if edit.rescale, edit.distance != nil, let total = validated.distance {
            guard validated.samples.compactMap(\.distance).last == total,
                  validated.laps.isEmpty || abs(validated.laps.compactMap(\.distance).reduce(0, +) - total) < 0.005 else {
                throw WorkoutError.invalid("Corrected session, lap and record distances did not agree.")
            }
        }
        return ExportArtifact(data: data, disclosures: disclosures)
    }

    private func checkChronology(_ workout: Workout, requireTimeline: Bool) throws {
        let chronological = [workout.samples.compactMap(\.time), workout.events.compactMap(\.time)]
            .allSatisfy { times in zip(times, times.dropFirst()).allSatisfy { $0 <= $1 } }
        guard chronological, (!requireTimeline || workout.start != nil && workout.end != nil) else {
            throw WorkoutError.unsupported("The source timeline is missing or out of order. The original FIT is available.")
        }
        if let start = workout.start, let end = workout.end {
            let timerEvents = workout.events.filter { $0.kind == 0 }.compactMap(\.time)
            guard timerEvents.allSatisfy({ $0 >= start && $0 <= end }) else {
                throw WorkoutError.unsupported("A timer event falls outside the session. Review the source recording.")
            }
            guard end >= start, workout.samples.compactMap(\.time).allSatisfy({ $0 >= start && $0 <= end }),
                  workout.laps.allSatisfy({ lap in
                      guard let first = lap.start, let last = lap.end else { return !requireTimeline }
                      return start <= first && first <= last && last <= end
                  }) else {
                throw WorkoutError.unsupported("Recorded points or lap times fall outside the source session.")
            }
        }
        for interval in [workout.durations] + workout.laps.map(\.durations) {
            if let elapsed = interval.elapsed, let timer = interval.timer, timer > elapsed + 0.001 {
                throw WorkoutError.unsupported("The source timer duration exceeds elapsed time.")
            }
        }
    }
}
