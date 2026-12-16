import XCTest
@testable import PaceCore

final class AutomationTests: XCTestCase {
    func testRepairRoundTripPreservesOtherFields() throws {
        let fit = try FIT(Demo.data(.full))
        let original = Revision(workout: fit.workout)
        let corrected = try Editing.correction(from: original, edit: Correction(distance: 5149.9008, rescale: true))
        let repaired = try Editing.repairRoute(corrected, changes: [
            .move(index: 3, latitude: 37.804, longitude: -122.4503), .exclude(6...8)
        ])
        XCTAssertEqual(repaired.parent, corrected.id)
        XCTAssertEqual(repaired.workout.editedPositions, 4)
        XCTAssertEqual(Editing.gpsSections(repaired.workout).count, 2)
        XCTAssertNotNil(original.workout.samples[6].latitude)
        let data = try fit.editedRevision(repaired).data
        let roundTrip = try FIT(data).workout
        XCTAssertEqual(try XCTUnwrap(roundTrip.samples[3].latitude), 37.804, accuracy: 0.0000001)
        XCTAssertNil(roundTrip.samples[6].latitude)
        XCTAssertNil(roundTrip.samples[8].longitude)
        XCTAssertEqual(roundTrip.samples.map(\.heartRate), original.workout.samples.map(\.heartRate))
        XCTAssertEqual(roundTrip.samples.map(\.time), original.workout.samples.map(\.time))
        XCTAssertEqual(roundTrip.samples.map(\.speed), original.workout.samples.map(\.speed))
        XCTAssertEqual(roundTrip.laps, corrected.workout.laps)
        XCTAssertEqual(roundTrip.distance, 5149.9)
        XCTAssertEqual(roundTrip.events, original.workout.events)
        let gpx = try WorkoutExport.make(.gpx, revision: repaired)
        XCTAssertEqual(String(decoding: gpx.data, as: UTF8.self).components(separatedBy: "<trkseg>").count, 3)
        try fixture("repaired.fit", data)
    }

    func testRejectFabricatedPositionsAndDetectSpike() throws {
        let original = Revision(workout: try FIT(Demo.data(.full)).workout)
        XCTAssertThrowsError(try Editing.repairRoute(original, changes: [.move(index: 1, latitude: .nan, longitude: 0)]))
        XCTAssertThrowsError(try Editing.repairRoute(original, changes: [.exclude(-1...2)]))
        XCTAssertThrowsError(try Editing.repairRoute(original, changes: [.exclude(0...(original.workout.samples.count-1))]))
        let missing = try Editing.repairRoute(original, changes: [.exclude(4...4)])
        XCTAssertThrowsError(try Editing.repairRoute(missing, changes: [.move(index: 4, latitude: 1, longitude: 0)]))
        let spike = try Editing.repairRoute(original, changes: [.move(index: 4, latitude: 39, longitude: -122)])
        XCTAssertEqual(Editing.suspectPositions(spike.workout), [4])
    }

    func testFilteredPrivacyAndSummary() throws {
        var source = Revision(workout: try FIT(Demo.data(.full)).workout)
        source.workout.samples[0].power = 299
        let file = try FilteredFIT.make(source, streams: StreamSelection()).data
        let decoded = try FIT(file)
        XCTAssertEqual(decoded.workout.distance, source.workout.distance)
        XCTAssertEqual(decoded.workout.laps, source.workout.laps)
        XCTAssertEqual(decoded.workout.events, source.workout.events)
        XCTAssertTrue(decoded.workout.samples.allSatisfy {
            $0.latitude == nil && $0.longitude == nil && $0.altitude == nil &&
            $0.heartRate == nil && $0.power == nil && $0.cadence == nil
        })
        XCTAssertTrue(decoded.messages.allSatisfy { $0.developerCount == 0 })
        let all = try FilteredFIT.make(source, streams: .all).data
        XCTAssertEqual(try FIT(all).workout.samples, source.workout.samples)
        let summary = try Editing.manual(from: source, distance: 5149.9, duration: 1872, start: source.workout.start)
        let summaryFile = try FilteredFIT.make(summary, streams: .all).data
        let manual = try FIT(summaryFile).workout
        XCTAssertTrue(manual.samples.isEmpty && manual.laps.isEmpty && manual.events.isEmpty)
        XCTAssertEqual(manual.durations.elapsed, 1872)
        XCTAssertNil(manual.durations.timer)
        let draft = try Editing.manual(from: source, distance: 5149.9, duration: nil, start: source.workout.start)
        XCTAssertThrowsError(try FilteredFIT.make(draft, streams: .all))
        try fixture("filtered.fit", file)
        try fixture("summary.fit", summaryFile)
    }

    func testQueueIsDurableAndNeverOverwritesOrLoops() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "database")
        let db = try Library(url: url)
        var rule = ExportRule()
        rule.folder = true
        rule.imports = true
        try await db.configureExports(rule)
        let data = Demo.data(.full)
        let batch = await db.importData(data, name: "source.fit")
        guard case let .imported(id) = batch[0].status else { return XCTFail() }
        _ = await db.importData(data, name: "again.fit")
        let reopened = try Library(url: url)
        let jobs = try await reopened.exportJobs(openOnly: true)
        XCTAssertEqual(jobs.count, 1)
        let job = try XCTUnwrap(jobs.first)
        XCTAssertEqual(job.state, .pending)
        let original = try await reopened.entry(id).original
        let filtered = try FilteredFIT.make(original, streams: rule.streams).data
        try LocalOutput.write(filtered, filename: job.filename, directory: folder)
        try LocalOutput.write(filtered, filename: job.filename, directory: folder)
        XCTAssertThrowsError(try LocalOutput.write(data, filename: job.filename, directory: folder))
        try await reopened.setExportState(job, state: .done, digest: Library.hash(filtered))
        _ = await db.importData(filtered, name: "return.fit")
        let pending = try await db.exportJobs(openOnly: true)
        XCTAssertTrue(pending.isEmpty)
        let corrected = try Editing.correction(from: original, edit: Correction(distance: 5149.9))
        _ = try await db.append(corrected, to: id)
        let open = try await db.exportJobs(openOnly: true)
        XCTAssertEqual(open.first?.state, .review)
        let latest = try await db.shortcutRevision(correctedOnly: true)
        XCTAssertEqual(latest.id, corrected.id)
        try await db.configureExports(ExportRule())
        let closed = try await db.exportJobs(openOnly: true)
        XCTAssertTrue(closed.isEmpty)
    }

    func testNoBackfillHealthLoopOrDraftExports() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try Library(url: folder.appending(path:"db"))
        let result = await db.importData(Demo.data(.partial), name: "test.fit")
        guard case let .imported(id) = result[0].status else { return XCTFail() }
        var rule = ExportRule()
        rule.health = true
        rule.folder = true
        rule.imports = true
        try await db.configureExports(rule)
        _ = await db.importData(Demo.data(.full), name:"example.fit", demo:.full)
        let source = try await db.entry(id).original
        _ = try await db.importWorkout(source.workout, healthID: "mock")
        let draft = try Editing.manual(from: source, distance: 5149.9, duration: nil, start: source.workout.start)
        _ = try await db.append(draft, to: id)
        let none = try await db.exportJobs()
        XCTAssertTrue(none.isEmpty)
        let manual = try Editing.manual(from: source, distance: 5149.9, duration: 1800, start: source.workout.start)
        _ = try await db.append(manual, to: id)
        let review = try await db.exportJobs(openOnly: true)
        XCTAssertEqual(review.count, 2)
        XCTAssertTrue(review.allSatisfy { $0.state == .review })
        let job = try XCTUnwrap(review.first)
        try await db.setExportState(job, state: .pending)
        let pending = try await db.exportJobs(openOnly: true)
        XCTAssertEqual(pending.filter { $0.state == .pending }.count, 1)
    }

    func testPermissionAndPolicyChangesRequireExplicitRetry() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "library")
        let db = try Library(url: url)
        var rule = ExportRule()
        rule.health = true
        rule.folder = true
        try await db.configureExports(rule)
        let input = await db.importData(Demo.data(.full), name: "input.fit")
        guard case let .imported(id) = input[0].status else { return XCTFail() }
        let original = try await db.entry(id).original
        let correction = try Editing.correction(from: original, edit: Correction(distance: 5149.9))
        _ = try await db.append(correction, to: id)
        let open = try await db.exportJobs(openOnly: true)
        XCTAssertEqual(open.count, 2)
        let health = try XCTUnwrap(open.first { $0.target == .health })
        let file = try XCTUnwrap(open.first { $0.target == .folder })
        try await db.setExportState(health, state: .failed, detail: "Denied")
        try await db.setExportState(file, state: .done)
        let reopened = try Library(url: url)
        let pending = try await reopened.exportJobs(openOnly: true)
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.detail, "Denied")
        rule.streams.heart = true
        try await reopened.configureExports(rule)
        let held = try await db.exportJobs(openOnly: true)
        XCTAssertEqual(held.first?.state, .review)
        do {
            try await db.setExportState(health, state: .pending)
            XCTFail("A stale confirmation should not authorize a new stream.")
        } catch is CancellationError { }
        let approved = try XCTUnwrap(held.first)
        try await reopened.setExportState(approved, state: .pending)
        let updated = try await db.exportJobs(openOnly: true)
        XCTAssertEqual(updated.first?.state, .pending)
    }

    private func fixture(_ name: String, _ data: Data) throws {
        if let folder = ProcessInfo.processInfo.environment["PACEFOLIO_FIXTURES_DIR"] {
            let url = URL(fileURLWithPath: folder)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try data.write(to: url.appendingPathComponent(name))
        }
    }
}
