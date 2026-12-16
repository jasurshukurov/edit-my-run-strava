import Foundation

public struct StreamSelection: Codable, Equatable, Sendable {
    public var gps = false
    public var heart = false
    public var cadence = false
    public var power = false
    public init() {}
    public static let all: Self = {
        var result = Self()
        result.gps = true
        result.heart = true
        result.cadence = true
        result.power = true
        return result
    }()
}

// Rebuild from an allowlist. Raw FIT records can contain sensitive developer
// fields and secondary summaries even with their standard record fields cleared.
public enum FilteredFIT {
    public static let losses = "Rebuilt FIT includes start, sport, timing, totals, available laps, timer events, cumulative distance, speed and selected sensors. GPS includes elevation. Omits device IDs, private fields, extra sensor messages, splits, title and notes. Times round to whole seconds. Recipients may bridge route gaps."
    private struct Writer {
        var bytes: [UInt8] = []
        mutating func append(_ value: UInt32, _ size: Int) {
            for index in 0..<size { bytes.append(UInt8(truncatingIfNeeded: value >> (8 * index))) }
        }
        mutating func define(_ local: UInt8, _ global: UInt8, _ fields: [(UInt8, UInt8, UInt8)]) {
            bytes += [0x40 | local, 0, 0, global, 0, UInt8(fields.count)]
            for (id, size, type) in fields { bytes += [id, size, type] }
        }
        mutating func value(_ number: Double?, _ width: Int, scale: Double = 1) throws {
            let invalid = UInt32.max >> ((4 - width) * 8)
            guard let number else { append(invalid, width); return }
            guard let raw = UInt32(exactly: (number * scale).rounded()), raw < invalid else {
                throw WorkoutError.unsupported("A value exceeds FIT precision. Use JSON for a lossless summary.")
            }
            append(raw, width)
        }
        mutating func position(_ degrees: Double?, limit: Double) throws {
            guard let degrees else { append(UInt32(Int32.max), 4); return }
            let converted = ((degrees == 180 ? -180 : degrees) * 2_147_483_648 / 180).rounded()
            guard abs(degrees) <= limit, let coordinate = Int32(exactly: converted), coordinate != Int32.max else {
                throw WorkoutError.invalid("Invalid GPS position.")
            }
            append(UInt32(bitPattern: coordinate), 4)
        }
        mutating func finish() -> Data {
            var header = Writer(bytes: [14, 32, 0x64, 0x08])
            header.append(UInt32(bytes.count), 4)
            header.bytes += Array(".FIT".utf8)
            header.append(UInt32(FIT.crc(header.bytes)), 2)
            header.bytes += bytes
            header.append(UInt32(FIT.crc(header.bytes)), 2)
            return Data(header.bytes)
        }
    }

    public static func make(_ revision: Revision, streams: StreamSelection) throws -> ExportArtifact {
        let w = revision.workout
        guard let start = w.start, let end = w.end ?? w.durations.reported.map({ start.addingTimeInterval($0) }),
              end.timeIntervalSince(start) >= 1, start.timeIntervalSince(FIT.epoch) >= 0x10000000,
              w.laps.count < 65535 else {
            throw WorkoutError.invalid("FIT needs a valid start and full duration. Keep unknown durations in JSON.")
        }
        guard revision.kind != .manual || (w.samples.isEmpty && w.laps.isEmpty && w.events.isEmpty) else {
            throw WorkoutError.invalid("Manual summaries cannot contain recorded data.")
        }
        let first = start.timeIntervalSince(FIT.epoch), last = end.timeIntervalSince(FIT.epoch)
        let elapsed = w.durations.elapsed ?? end.timeIntervalSince(start)
        guard elapsed > 0, w.durations.timer.map({ $0 <= elapsed + 0.001 }) ?? true else {
            throw WorkoutError.invalid("Timer and elapsed durations disagree.")
        }
        let timer = w.durations.timer
        let events = w.events.filter { $0.kind == 0 && $0.action != nil }
        var out = Writer()
        out.define(0, 0, [(0,1,0), (1,2,0x84), (2,2,0x84), (4,4,0x86)])
        out.bytes += [0,4,255,0,0,0]
        try out.value(first,4)
        out.define(1, 21, [(253,4,0x86), (0,1,0), (1,1,0)])
        out.define(2, 20, [(253,4,0x86),(0,4,0x85),(1,4,0x85),(78,4,0x86),(3,1,2),
                           (4,1,2),(5,4,0x86),(73,4,0x86),(7,2,0x84)])
        out.define(3, 19, [(253,4,0x86),(2,4,0x86),(7,4,0x86),(8,4,0x86),(9,4,0x86),
                           (11,2,0x84),(25,1,0),(52,4,0x86)])
        var eventIndex = 0, lapIndex = 0
        var previous = start
        var priorDistance = 0.0
        func boundaries(through time: Date) throws {
            while eventIndex < events.count || lapIndex < w.laps.count {
                let eventTime = eventIndex < events.count ? events[eventIndex].time : nil
                let lapTime = lapIndex < w.laps.count ? w.laps[lapIndex].end : nil
                let stamp = min(eventTime ?? .distantFuture, lapTime ?? .distantFuture)
                if stamp > time { return }
                guard stamp >= previous else { throw WorkoutError.invalid("Unordered timestamps in this workout.") }
                previous = stamp
                if stamp == eventTime {
                    out.bytes.append(1)
                    try out.value(stamp.timeIntervalSince(FIT.epoch),4)
                    out.bytes += [0,events[eventIndex].action ?? 255]
                    eventIndex += 1
                } else {
                    let lap = w.laps[lapIndex]
                    guard let begin = lap.start, begin >= start, begin <= stamp else {
                        throw WorkoutError.invalid("Check lap times before exporting.")
                    }
                    out.bytes.append(3)
                    try out.value(stamp.timeIntervalSince(FIT.epoch),4)
                    try out.value(begin.timeIntervalSince(FIT.epoch),4)
                    try out.value(lap.durations.elapsed,4,scale:1000)
                    try out.value(lap.durations.timer,4,scale:1000)
                    try out.value(lap.distance,4,scale:100)
                    try out.value(lap.calories,2)
                    out.bytes.append(UInt8(w.sport.fitCode))
                    try out.value(lap.durations.moving,4,scale:1000)
                    lapIndex += 1
                }
            }
        }
        for sample in w.samples {
            guard let time = sample.time, (start...end).contains(time), time >= previous else {
                throw WorkoutError.invalid("A record has a missing or out-of-order timestamp. Review the source.")
            }
            try boundaries(through: time)
            previous = time
            if let distance = sample.distance {
                guard distance >= priorDistance else { throw WorkoutError.invalid("Cumulative distance went backwards. Check the recording.") }
                priorDistance = distance
            }
            out.bytes.append(2)
            try out.value(time.timeIntervalSince(FIT.epoch),4)
            try out.position(streams.gps ? sample.latitude : nil, limit:90)
            try out.position(streams.gps ? sample.longitude : nil, limit:180)
            try out.value(streams.gps ? sample.altitude.map { $0 + 500 } : nil,4,scale:5)
            try out.value(streams.heart ? sample.heartRate : nil,1)
            try out.value(streams.cadence ? sample.cadence : nil,1)
            try out.value(sample.distance,4,scale:100)
            try out.value(sample.speed,4,scale:1000)
            try out.value(streams.power ? sample.power : nil,2)
        }
        try boundaries(through: end)
        guard eventIndex == events.count, lapIndex == w.laps.count else {
            throw WorkoutError.invalid("A lap or timer event is missing its timestamp or extends beyond this session.")
        }
        out.define(4,18,[(253,4,0x86),(2,4,0x86),(5,1,0),(7,4,0x86),(8,4,0x86),
                         (9,4,0x86),(11,2,0x84),(26,2,0x84),(59,4,0x86)])
        out.bytes.append(4)
        try out.value(last,4)
        try out.value(first,4)
        out.bytes.append(UInt8(w.sport.fitCode))
        try out.value(elapsed,4,scale:1000)
        try out.value(timer,4,scale:1000)
        try out.value(w.distance,4,scale:100)
        try out.value(w.calories,2)
        out.append(UInt32(w.laps.count),2)
        try out.value(w.durations.moving,4,scale:1000)
        out.define(5,34,[(253,4,0x86),(0,4,0x86),(1,2,0x84),(2,1,0),(5,4,0x86)])
        out.bytes.append(5)
        try out.value(last,4)
        try out.value(timer,4,scale:1000)
        out.bytes += [1,0,0]
        try out.value(w.timeZoneOffset.map { last + Double($0) },4)
        let data = out.finish()
        let check = try FIT(data).workout
        guard check.sport == w.sport, check.samples.count == w.samples.count,
              check.laps.count == w.laps.count, check.events.count == events.count,
              check.start == FIT.epoch.addingTimeInterval(first.rounded()),
              check.end == FIT.epoch.addingTimeInterval(last.rounded()),
              check.distance == w.distance.map({ ($0 * 100).rounded() / 100 }) else {
            throw WorkoutError.invalid("The rebuilt FIT did not pass validation.")
        }
        var notes = [losses]
        if revision.kind == .manual { notes.append("Summary only. No track, laps or timer estimated. Some services require records.") }
        if w.editedPositions > 0 && streams.gps { notes.append(FIT.positionWarning) }
        return ExportArtifact(data: data, disclosures: notes)
    }
}
