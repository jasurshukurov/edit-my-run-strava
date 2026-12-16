import Foundation
@testable import PaceCore
import XCTest

final class RecoveryTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)
    private func time(_ t: TimeInterval) -> Date { start.addingTimeInterval(t) }

    func testWholePhoneIntervalsOnlyAndNoDoubleCounting() throws {
        let data = try MovementEvidence(start: start, end: time(600), samples: [
            MovementSample(.steps, start: time(540), end: time(605), amount: 50),
            MovementSample(.steps, start: time(-6), end: time(30), amount: 80),
            MovementSample(.steps, start: time(30), end: time(120), amount: 155),
            MovementSample(.steps, start: time(120), end: time(150), amount: 22),
            MovementSample(.steps, start: time(125), end: time(210), amount: 200),
            MovementSample(.steps, start: time(210), end: time(360), amount: 350),
            MovementSample(.meters, start: time(30), end: time(210), amount: 120),
            MovementSample(.meters, start: time(210), end: time(360), amount: 200)
        ])
        XCTAssertEqual(data.excluded, 4)
        XCTAssertEqual(data.total(.steps), 505)
        XCTAssertEqual(data.total(.steps, after: time(100)), 350)
        XCTAssertEqual(data.total(.meters), 320)
        XCTAssertNil(data.total(.meters, after: time(230)))
        XCTAssertEqual(try data.estimate().distanceMeters, 320)
        XCTAssertEqual(try data.estimate(stepLengthMeters: 0.8).distanceMeters, 404, accuracy: 0.001)
    }

    func testMissingDistanceDoesNotInventLengthOrDuration() throws {
        let source = try MovementEvidence(start: start, end: time(60), samples: [
            MovementSample(.steps, start: start, end: time(60), amount: 170)
        ])
        XCTAssertNil(source.total(.meters))
        XCTAssertThrowsError(try source.estimate())
        XCTAssertThrowsError(try source.estimate(stepLengthMeters: 0))
        XCTAssertThrowsError(try source.estimate(stepLengthMeters: Double.infinity))
        XCTAssertThrowsError(try MovementEvidence(start: time(80), end: start, samples: []))
        XCTAssertThrowsError(try MovementEvidence(start: start, end: time(86_401), samples: []))
        let estimate = try source.estimate(stepLengthMeters: 1.1)
        var summary = try Editing.manual(from: Revision(workout: Workout(sport: .run)),
                                         distance: estimate.distanceMeters, duration: nil, start: nil)
        summary.phoneRecovery = estimate
        summary.distanceOrigin = .derived
        let restored = try JSONDecoder().decode(Revision.self, from: JSONEncoder().encode(summary))
        XCTAssertEqual(restored.phoneRecovery, estimate)
        XCTAssertEqual(restored.workout.durations, Durations())
        XCTAssertNil(restored.workout.start)
        XCTAssertNil(restored.workout.end)
        XCTAssertTrue(restored.workout.samples.isEmpty)
    }

    func testExamplePhoneMovementIncludesOnlyTimedEvidence() throws {
        let data = try MovementEvidence(start: start, end: time(3600), samples: MovementEvidence.demonstration(start: start))
        let estimate = try data.estimate(synthetic: true)
        XCTAssertEqual(estimate.steps, 5280)
        XCTAssertEqual(estimate.distanceMeters, 5088)
        XCTAssertTrue(estimate.synthetic)
        XCTAssertEqual(data.total(.steps, after: time(652)), 3300)
    }

    func testTrimmedVersionKeepsRouteFixWhenReeditingSummary() throws {
        let fit = try FIT(Demo.data(.full))
        let original = Revision(workout: fit.workout)
        let first = try XCTUnwrap(original.workout.samples[10].time)
        let end = try XCTUnwrap(original.workout.samples[50].time)
        let trimmed = try Editing.trim(original, start: first, end: end)
        let corrected = try Editing.correction(from: trimmed, edit: Correction(distance: 1800))
        let moved = try Editing.repairRoute(corrected, changes: [
            .move(index: 3, latitude: 38.1, longitude: -122.6), .exclude(6...8)
        ])
        let entry = LibraryEntry(source: WorkoutSource(name: "Test", format: .fit),
                                 revisions: [original, trimmed, corrected, moved])
        let base = Editing.correctionBaseline(moved, in: entry)
        XCTAssertEqual(base.workout.distance, trimmed.workout.distance)
        XCTAssertEqual(base.workout.samples.count, trimmed.workout.samples.count)
        XCTAssertEqual(base.workout.samples[3].latitude, 38.1)
        XCTAssertNil(base.workout.samples[8].longitude)
        XCTAssertEqual(base.workout.samples[8].positionOrigin, .userEntered)
        XCTAssertEqual(base.workout.samples.map(\.time), trimmed.workout.samples.map(\.time))
    }
}
