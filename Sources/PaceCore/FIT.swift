import Foundation

struct FITField {
    let number: UInt8
    let size: Int
    let type: UInt8
}

struct FITValue {
    let offset: Int
    let field: FITField
    let bigEndian: Bool

    func integer(in bytes: [UInt8]) -> UInt64? {
        let width: Int
        switch field.type {
        case 0, 1, 2, 10: width = 1
        case 0x83, 0x84, 0x8B: width = 2
        case 0x85, 0x86, 0x8C: width = 4
        default: return nil
        }
        guard width == field.size else { return nil }
        let raw = FIT.integer(bytes, offset, width, bigEndian)
        let invalid: UInt64
        switch field.type {
        case 1, 0x83, 0x85: invalid = (1 << (width * 8 - 1)) - 1
        case 10, 0x8B, 0x8C: invalid = 0
        default: invalid = (1 << (width * 8)) - 1
        }
        return raw == invalid ? nil : raw
    }
}

struct FITMessage {
    let global: Int
    let fields: [UInt8: FITValue]
    let timestamp: UInt32?
    let developerCount: Int
}

public struct FIT {
    public static let maximumBytes = 32 * 1024 * 1024
    static let epoch = Date(timeIntervalSince1970: 631_065_600)
    let bytes: [UInt8]
    let messages: [FITMessage]
    let primaryEnd: Int

    public init(_ data: Data) throws {
        guard data.count >= 14, data.count <= Self.maximumBytes else {
            throw WorkoutError.invalid("The FIT file is incomplete or exceeds 32 MB.")
        }
        let bytes = Array(data)
        var offset = 0
        var messages: [FITMessage] = []
        var endOfPrimary = 0
        var segmentCount = 0
        var fieldBudget = 2_500_000
        while offset < bytes.count {
            guard bytes.count - offset >= 14, segmentCount < 128 else {
                throw WorkoutError.invalid("A chained FIT section is truncated or exceeds the section limit.")
            }
            let size = Int(bytes[offset]) + Int(Self.integer(bytes, offset + 4, 4)) + 2
            guard size >= 14, size <= bytes.count - offset else {
                throw WorkoutError.invalid("A FIT section is incomplete. Download the original file again.")
            }
            let part = try Self.parseSection(Array(bytes[offset..<(offset + size)]), offset: offset,
                                             fieldBudget: &fieldBudget)
            guard messages.count + part.count <= 250_000 else {
                throw WorkoutError.invalid("This workout exceeds the message limit.")
            }
            if offset == 0 {
                endOfPrimary = size - 2
            } else if part.contains(where: { [0, 18, 19, 20, 34].contains($0.global) }) {
                throw WorkoutError.unsupported("This file joins multiple activities. Import each recording separately.")
            }
            messages += part
            offset += size
            segmentCount += 1
        }
        self.primaryEnd = endOfPrimary
        self.bytes = bytes
        self.messages = messages
        guard messages.contains(where: { $0.global == 0 && uint($0, 0) == 4 }),
              messages.contains(where: { $0.global == 18 }) else {
            throw WorkoutError.unsupported("This FIT file does not contain a completed activity session.")
        }
    }

    private static func parseSection(_ bytes: [UInt8], offset: Int, fieldBudget: inout Int) throws -> [FITMessage] {
        let headerSize = Int(bytes[0])
        guard (headerSize == 12 || headerSize == 14), bytes[1] >> 4 <= 2,
              Array(bytes[8..<12]) == Array(".FIT".utf8) else {
            throw WorkoutError.invalid("The file has an unsupported FIT header.")
        }
        let end = headerSize + Int(Self.integer(bytes, 4, 4))
        guard end + 2 == bytes.count else {
            throw WorkoutError.invalid("The FIT length is wrong or contains multiple concatenated files.")
        }
        if headerSize == 14 {
            let expected = UInt16(Self.integer(bytes, 12, 2))
            guard expected == 0 || expected == Self.crc(bytes.prefix(12)) else {
                throw WorkoutError.invalid("The FIT header checksum failed.")
            }
        }
        let fileCRC = UInt16(Self.integer(bytes, end, 2))
        let expectedCRC = Self.crc(bytes.prefix(end))
        // Garmin permits CRC over the data section when the 14-byte header omits its CRC.
        let omitsHeaderCRC = headerSize == 14 && Self.integer(bytes, 12, 2) == 0
        guard fileCRC == expectedCRC || (omitsHeaderCRC && fileCRC == Self.crc(bytes[headerSize..<end])) else {
            throw WorkoutError.invalid("The FIT file checksum failed. Try downloading the original again.")
        }
        var definitions: [Int: (global: Int, big: Bool, fields: [FITField], developer: [Int])] = [:]
        var messages: [FITMessage] = []
        var lastTimestamp: UInt32?
        var cursor = headerSize

        func require(_ count: Int) throws {
            guard cursor + count <= end else { throw WorkoutError.invalid("A FIT message ends unexpectedly.") }
        }

        while cursor < end {
            try require(1)
            let header = bytes[cursor]
            cursor += 1
            let compressed = header & 0x80 != 0
            let local = compressed ? Int((header >> 5) & 3) : Int(header & 15)
            if !compressed && header & 0x40 != 0 {
                try require(5)
                guard bytes[cursor + 1] <= 1 else {
                    throw WorkoutError.invalid("A FIT definition has an invalid byte order.")
                }
                let big = bytes[cursor + 1] == 1
                let global = Int(Self.integer(bytes, cursor + 2, 2, big))
                let count = Int(bytes[cursor + 4])
                cursor += 5
                try require(count * 3)
                var fields: [FITField] = []
                for _ in 0..<count {
                    fields.append(FITField(number: bytes[cursor], size: Int(bytes[cursor + 1]), type: bytes[cursor + 2]))
                    cursor += 3
                }
                guard Set(fields.map(\.number)).count == count, fields.allSatisfy({ $0.size > 0 }) else {
                    throw WorkoutError.invalid("A FIT definition has repeated or empty fields.")
                }
                var developer: [Int] = []
                if header & 0x20 != 0 {
                    try require(1)
                    let count = Int(bytes[cursor])
                    cursor += 1
                    try require(count * 3)
                    for _ in 0..<count {
                        developer.append(Int(bytes[cursor + 1]))
                        cursor += 3
                    }
                }
                definitions[local] = (global, big, fields, developer)
                continue
            }
            guard let definition = definitions[local], messages.count < 250_000 else {
                throw WorkoutError.invalid("A FIT message has no definition or the file has too many messages.")
            }
            if compressed {
                guard definition.fields.first?.number == 253, definition.fields.first?.size == 4,
                      definition.fields.first?.type == 0x86, let previous = lastTimestamp else {
                    throw WorkoutError.invalid("A compressed FIT timestamp has no valid starting timestamp.")
                }
                let offset = UInt32(header & 31)
                let candidate = UInt64(previous & ~31) + UInt64(offset) + (offset < previous & 31 ? 32 : 0)
                guard candidate < UInt32.max else { throw WorkoutError.invalid("A FIT timestamp overflowed.") }
                lastTimestamp = UInt32(candidate)
            }
            fieldBudget -= definition.fields.count + definition.developer.count
            guard fieldBudget >= 0 else { throw WorkoutError.invalid("The FIT file contains too many fields.") }
            var fields: [UInt8: FITValue] = [:]
            for field in definition.fields.dropFirst(compressed ? 1 : 0) {
                try require(field.size)
                fields[field.number] = FITValue(offset: cursor, field: field, bigEndian: definition.big)
                cursor += field.size
            }
            let developerBytes = definition.developer.reduce(0, +)
            try require(developerBytes)
            cursor += developerBytes
            let fullTimestamp = fields[253]?.integer(in: bytes).flatMap(UInt32.init(exactly:))
            if let fullTimestamp { lastTimestamp = fullTimestamp }
            if offset != 0 {
                fields = fields.mapValues { FITValue(offset: $0.offset + offset, field: $0.field, bigEndian: $0.bigEndian) }
            }
            messages.append(FITMessage(global: definition.global, fields: fields,
                                       timestamp: compressed ? lastTimestamp : fullTimestamp,
                                       developerCount: definition.developer.count))
        }
        return messages
    }

    static func integer(_ bytes: [UInt8], _ offset: Int, _ length: Int, _ big: Bool = false) -> UInt64 {
        var value: UInt64 = 0
        for index in 0..<length {
            let byte = bytes[offset + (big ? index : length - 1 - index)]
            value = value << 8 | UInt64(byte)
        }
        return value
    }

    static func crc(_ bytes: some Sequence<UInt8>) -> UInt16 {
        let table: [UInt16] = [0x0000, 0xCC01, 0xD801, 0x1400, 0xF001, 0x3C00, 0x2800, 0xE401,
                               0xA001, 0x6C00, 0x7800, 0xB401, 0x5000, 0x9C01, 0x8801, 0x4400]
        var crc: UInt16 = 0
        for byte in bytes {
            crc = crc >> 4 ^ table[Int(crc & 15)] ^ table[Int(byte & 15)]
            crc = crc >> 4 ^ table[Int(crc & 15)] ^ table[Int(byte >> 4)]
        }
        return crc
    }

    func uint(_ message: FITMessage, _ field: UInt8) -> UInt64? {
        message.fields[field]?.integer(in: bytes)
    }

    func number(_ message: FITMessage, _ field: UInt8, scale: Double = 1) -> Double? {
        uint(message, field).map { Double($0) / scale }
    }

    func date(_ message: FITMessage, _ field: UInt8 = 253) -> Date? {
        let raw = field == 253 ? message.timestamp.map(UInt64.init) : uint(message, field)
        return raw.flatMap { $0 >= 0x10000000 ? Self.epoch.addingTimeInterval(Double($0)) : nil }
    }

    func durations(_ message: FITMessage, elapsed: UInt8 = 7, timer: UInt8 = 8, moving: UInt8) -> Durations {
        Durations(elapsed: number(message, elapsed, scale: 1000), timer: number(message, timer, scale: 1000),
                  moving: number(message, moving, scale: 1000))
    }

    func coordinate(_ message: FITMessage, _ field: UInt8, limit: Double) -> Double? {
        guard let raw = uint(message, field).flatMap(UInt32.init(exactly:)) else { return nil }
        let degrees = Double(Int32(bitPattern: raw)) * 180 / 2_147_483_648
        return abs(degrees) <= limit ? degrees : nil
    }

    public var workout: Workout {
        let sessions = messages.filter { $0.global == 18 }
        let session = sessions[0]
        let sport = sessions.count == 1 ? Sport(fit: uint(session, 5)) : .other
        func total(_ field: UInt8, scale: Double) -> Double? {
            let parts = sessions.compactMap { number($0, field, scale: scale) }
            return parts.count == sessions.count ? parts.reduce(0, +) : nil
        }
        var packedDistance: UInt64?
        let samples = messages.filter { $0.global == 20 }.map { message in
            var distance = number(message, 5, scale: 100)
            var speed = number(message, 73, scale: 1000) ?? number(message, 6, scale: 1000)
            if let packed = message.fields[8], packed.field.size == 3 {
                let raw = Self.integer(bytes, packed.offset, 3)
                if raw & 0xfff != 0xfff { speed = speed ?? Double(raw & 0xfff) / 100 }
                let component = raw >> 12
                if component != 0xfff {
                    let last = packedDistance ?? 0
                    packedDistance = (last & ~0xfff) + component + (component < last & 0xfff ? 4096 : 0)
                    distance = distance ?? packedDistance.map { Double($0) / 16 }
                }
            }
            return Sample(time: date(message), latitude: coordinate(message, 0, limit: 90),
                          longitude: coordinate(message, 1, limit: 180),
                          altitude: (number(message, 78, scale: 5) ?? number(message, 2, scale: 5)).map { $0 - 500 },
                          distance: distance, speed: speed, heartRate: number(message, 3),
                          cadence: number(message, 4), power: number(message, 7))
        }
        let laps = messages.filter { $0.global == 19 }.map {
            Interval(start: date($0, 2), end: date($0), durations: durations($0, moving: 52),
                     distance: number($0, 9, scale: 100), calories: number($0, 11))
        }
        let start = sessions.compactMap { date($0, 2) }.min() ?? samples.compactMap(\.time).min()
        let end = sessions.compactMap { date($0) }.max() ?? samples.compactMap(\.time).max()
        let elapsed = sessions.count == 1 ? number(session, 7, scale: 1000) :
            start.flatMap { first in end.map { $0.timeIntervalSince(first) } }
        var workout = Workout(sport: sport, title: sessions.count > 1 ? "Multisport activity" : "Recorded \(sport.rawValue.lowercased())",
                              start: start, end: end, durations: Durations(elapsed: elapsed, timer: total(8, scale: 1000),
                                                                        moving: total(59, scale: 1000)),
                              distance: total(9, scale: 100), calories: total(11, scale: 1), samples: samples, laps: laps)
        workout.splits = messages.filter { $0.global == 312 }.map {
            Interval(start: date($0, 9), end: date($0, 27) ?? date($0),
                     durations: durations($0, elapsed: 1, timer: 2, moving: 110),
                     distance: number($0, 3, scale: 100), calories: number($0, 28))
        }
        workout.events = messages.filter { $0.global == 21 }.map {
            WorkoutEvent(time: date($0), kind: uint($0, 0).flatMap(UInt8.init(exactly:)),
                         action: uint($0, 1).flatMap(UInt8.init(exactly:)))
        }
        if let activity = messages.last(where: { $0.global == 34 }),
           let local = uint(activity, 5), let utc = activity.timestamp {
            let difference = Int(local) - Int(utc)
            if (-50_400...50_400).contains(difference) { workout.timeZoneOffset = difference }
        }
        return workout
    }
}

extension Sport {
    init(fit: UInt64?) {
        switch fit {
        case 1: self = .run
        case 2: self = .ride
        case 5: self = .swim
        case 11: self = .walk
        case 17: self = .hike
        default: self = .other
        }
    }

    var fitCode: UInt64 {
        switch self {
        case .run: 1
        case .ride: 2
        case .swim: 5
        case .walk: 11
        case .hike: 17
        case .other: 0
        }
    }
}
