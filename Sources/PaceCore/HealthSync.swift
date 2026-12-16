import Foundation

public struct HealthRule: Codable, Equatable {
    public let id: UUID
    public let since: Date
    public let sport: Sport?
    public let routes: Bool
    public let heart: Bool
    public var anchor: Data?

    public init(sport: Sport?, routes: Bool, heart: Bool, since: Date = Date()) {
        id = UUID()
        self.since = since
        self.sport = sport
        self.routes = routes
        self.heart = heart
    }

    public func includes(_ workout: Workout) -> Bool {
        guard let start = workout.start, start >= since else { return false }
        return sport == nil || sport == workout.sport
    }
}

public enum HealthWrite {
    public static func validate(_ workout: Workout, permissionsGranted: Bool) throws {
        guard permissionsGranted else {
            throw WorkoutError.unsupported("Enable the selected write permissions in Apple Health or choose fewer samples.")
        }
        guard let start = workout.start,
              let end = workout.end ?? workout.durations.reported.map({ start.addingTimeInterval($0) }),
              end > start else {
            throw WorkoutError.unsupported("A start and full duration are required for an Apple Health copy.")
        }
        if workout.sport == .other && workout.distance != nil {
            throw WorkoutError.unsupported("Choose a supported sport before writing distance to Apple Health.")
        }
    }
}
