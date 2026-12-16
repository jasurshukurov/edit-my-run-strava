import Foundation

public enum Sport: String, Codable, CaseIterable, Identifiable {
    case run = "Run", ride = "Ride", walk = "Walk", swim = "Swim", hike = "Hike", other = "Other"
    public var id: Self { self }
    public var icon: String {
        switch self {
        case .run: "figure.run"
        case .ride: "bicycle"
        case .walk: "figure.walk"
        case .swim: "figure.pool.swim"
        case .hike: "figure.hiking"
        case .other: "figure.mixed.cardio"
        }
    }
}

public enum Basis: String, Codable, CaseIterable, Identifiable {
    case timer = "Timer", elapsed = "Elapsed", moving = "Moving", reported = "Entered duration"
    public var id: Self { self }
}

public struct Durations: Codable, Equatable {
    public var elapsed: Double?
    public var timer: Double?
    public var moving: Double?
    public var reported: Double?
    public init(elapsed: Double? = nil, timer: Double? = nil, moving: Double? = nil, reported: Double? = nil) {
        self.elapsed = elapsed
        self.timer = timer
        self.moving = moving
        self.reported = reported
    }
    public subscript(basis: Basis) -> Double? {
        switch basis {
        case .timer: timer
        case .elapsed: elapsed
        case .moving: moving
        case .reported: reported
        }
    }
    public var preferred: Basis {
        [.timer, .elapsed, .moving, .reported].first { self[$0] != nil } ?? .reported
    }
}

public enum ValueOrigin: String, Codable { case measured, userEntered, derived }

public struct Sample: Codable, Equatable {
    public var time: Date?
    public var latitude: Double?
    public var longitude: Double?
    public var altitude: Double?
    public var distance: Double?
    public var speed: Double?
    public var heartRate: Double?
    public var cadence: Double?
    public var power: Double?
    public var segment: Int?
    public var positionOrigin: ValueOrigin?
    public var sourceRevision: UUID?
    public init(time: Date? = nil, latitude: Double? = nil, longitude: Double? = nil,
                altitude: Double? = nil, distance: Double? = nil, speed: Double? = nil,
                heartRate: Double? = nil, cadence: Double? = nil, power: Double? = nil, segment: Int? = nil) {
        self.time = time
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.distance = distance
        self.speed = speed
        self.heartRate = heartRate
        self.cadence = cadence
        self.power = power
        self.segment = segment
    }
}

public struct Interval: Codable, Equatable {
    public var start: Date?
    public var end: Date?
    public var durations: Durations
    public var distance: Double?
    public var calories: Double?
    public init(start: Date? = nil, end: Date? = nil, durations: Durations = .init(),
                distance: Double? = nil, calories: Double? = nil) {
        self.start = start
        self.end = end
        self.durations = durations
        self.distance = distance
        self.calories = calories
    }
}

public struct WorkoutEvent: Codable, Equatable {
    public var time: Date?
    public var kind: UInt8?
    public var action: UInt8?
}

public struct Workout: Codable, Equatable {
    public var sport: Sport
    public var title: String
    public var notes: String?
    public var start: Date?
    public var end: Date?
    public var timeZoneOffset: Int?
    public var durations: Durations
    public var distance: Double?
    public var calories: Double?
    public var samples: [Sample]
    public var laps: [Interval]
    public var splits: [Interval]
    public var events: [WorkoutEvent]
    public init(sport: Sport = .other, title: String = "Workout", notes: String? = nil, start: Date? = nil,
                end: Date? = nil, durations: Durations = .init(), distance: Double? = nil, calories: Double? = nil,
                samples: [Sample] = [], laps: [Interval] = []) {
        self.sport = sport
        self.title = title
        self.notes = notes
        self.start = start
        self.end = end
        self.durations = durations
        self.distance = distance
        self.calories = calories
        self.samples = samples
        self.laps = laps
        self.splits = []
        self.events = []
    }
    public func pace(for basis: Basis) -> Double? {
        guard let duration = durations[basis], duration > 0, let distance, distance > 0 else { return nil }
        return duration / distance
    }
}

public enum DistanceUnit: String, Codable, CaseIterable, Identifiable {
    case miles = "mi", kilometers = "km"
    public var id: Self { self }
    public var meters: Double { self == .miles ? 1609.344 : 1000 }
}

public enum RevisionKind: String, Codable { case original, correction, manual }

public struct Revision: Codable, Equatable, Identifiable {
    public var id: UUID
    public var parent: UUID?
    public var created: Date
    public var kind: RevisionKind
    public var workout: Workout
    public var basis: Basis
    public var distanceOrigin: ValueOrigin?
    public var calorieOrigin: ValueOrigin?
    public var seriesOrigin: ValueOrigin?
    public var edit: Correction?
    public var phoneRecovery: PhoneRecovery?
    public var timelineEdit: TimelineEdit?
    public var reconstruction: ReconstructedRoute?
    public init(workout: Workout, kind: RevisionKind = .original, parent: UUID? = nil) {
        id = UUID()
        created = Date()
        self.parent = parent
        self.kind = kind
        self.workout = workout
        basis = workout.durations.preferred
        distanceOrigin = workout.distance == nil ? nil : .measured
        calorieOrigin = workout.calories == nil ? nil : .measured
        seriesOrigin = workout.samples.contains { $0.distance != nil } ? .measured : nil
    }
}

public struct Correction: Codable, Equatable {
    public var distance: Double?
    public var calories: Double?
    public var rescale: Bool
    public var sport: Sport?
    public var title: String?
    public var notes: String?
    public var basis: Basis
    public init(distance: Double? = nil, calories: Double? = nil, rescale: Bool = false, sport: Sport? = nil,
                title: String? = nil, notes: String? = nil, basis: Basis = .timer) {
        self.distance = distance
        self.calories = calories
        self.rescale = rescale
        self.sport = sport
        self.title = title
        self.notes = notes
        self.basis = basis
    }
}

public enum WorkoutError: LocalizedError, Equatable {
    case invalid(String), unsupported(String), storage
    public var errorDescription: String? {
        switch self {
        case let .invalid(message), let .unsupported(message): message
        case .storage: "The local workout library could not be updated."
        }
    }
}
