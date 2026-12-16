import XCTest
@testable import PaceCore

final class HealthTests: XCTestCase {
    func testHealthPermissionFailureAndUnknownDuration() throws {
        let source = Revision(workout: try FIT(Demo.data(.partial)).workout)
        XCTAssertThrowsError(try HealthWrite.validate(source.workout, permissionsGranted: false))
        let draft = try Editing.manual(from: source, distance: 5149.9, duration: nil, start: Date())
        XCTAssertThrowsError(try HealthWrite.validate(draft.workout, permissionsGranted: true))
        let known = try Editing.manual(from: source, distance: 5149.9, duration: 1830, start: Date())
        XCTAssertNoThrow(try HealthWrite.validate(known.workout, permissionsGranted: true))
    }

    func testSyncCheckpointsAndInterruptedPageReplay() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("workouts.db")
        let store = try Library(url: url)
        let rule = HealthRule(sport: .run, routes: false, heart: true)
        let workout = Workout(sport: .run, start: rule.since.addingTimeInterval(5))
        XCTAssertTrue(rule.includes(workout))
        XCTAssertFalse(rule.includes(Workout(sport: .ride, start: workout.start)))
        XCTAssertFalse(rule.includes(Workout(sport: .run, start: rule.since.addingTimeInterval(-1))))
        try await store.setHealthRule(rule)
        let original = try await store.importWorkout(workout, healthID: "example")
        guard case let .imported(id) = original.status else { return XCTFail() }
        let reopened = try Library(url: url)
        let replay = try await reopened.importWorkout(workout, healthID: "example")
        XCTAssertEqual(replay.status, .duplicate(id))
        try await reopened.advanceHealthRule(rule, anchor: Data([1]))
        let saved = try await store.healthRule()
        XCTAssertEqual(saved?.anchor, Data([1]))
        try await store.setHealthRule(nil)
        do {
            try await reopened.advanceHealthRule(rule, anchor: Data([2]))
            XCTFail("A stale sync page must not restart a stopped rule")
        } catch is CancellationError {}
        let cleared = try await reopened.healthRule()
        XCTAssertNil(cleared)
    }
}
