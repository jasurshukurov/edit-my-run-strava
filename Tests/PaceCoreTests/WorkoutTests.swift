import Foundation
@testable import PaceCore
import XCTest
import ZIPFoundation

final class WorkoutTests: XCTestCase {
    func testGarminReferenceActivityWhenProvided() throws {
        guard let path = ProcessInfo.processInfo.environment["PACEFOLIO_REFERENCE_FIT"] else {
            throw XCTSkip("Set PACEFOLIO_REFERENCE_FIT to a single-session activity from the Garmin SDK.")
        }
        let fit = try FIT(Data(contentsOf: URL(fileURLWithPath: path)))
        let original = fit.workout
        XCTAssertFalse(original.samples.isEmpty)
        let correction = Correction(distance: 3.2 * DistanceUnit.miles.meters, rescale: true)
        let artifact = try fit.edited(correction)
        let edited = try FIT(artifact.data)
        XCTAssertEqual(edited.workout.distance, 5149.90)
        XCTAssertEqual(edited.workout.samples.map(\.speed), original.samples.map(\.speed))
        XCTAssertEqual(edited.messages.map(\.global), fit.messages.map(\.global))
        if let folder = ProcessInfo.processInfo.environment["PACEFOLIO_FIXTURES_DIR"] {
            let url = URL(fileURLWithPath: folder).appendingPathComponent("reference-edited.fit")
            try artifact.data.write(to: url)
        }
    }

    func testFullRecordingDistanceRoundTrips() throws {
        let original = Demo.data(.full)
        let fit = try FIT(original)
        let workout = fit.workout
        XCTAssertEqual(workout.distance, 1770.28)
        let distance = 3.2 * DistanceUnit.miles.meters
        XCTAssertEqual(distance, 5149.9008, accuracy: 0.000001)
        let edit = Correction(distance: distance, rescale: true, basis: .elapsed)
        let revision = try Editing.correction(from: Revision(workout: workout), edit: edit)
        XCTAssertEqual(try XCTUnwrap(revision.workout.pace(for: .elapsed)) * DistanceUnit.miles.meters, 585, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(revision.workout.pace(for: .timer)) * DistanceUnit.miles.meters, 571.875, accuracy: 0.001)
        let export = try fit.edited(edit)
        let roundTrip = try FIT(export.data).workout
        XCTAssertEqual(try XCTUnwrap(roundTrip.distance), 5149.90, accuracy: 0.000001)
        XCTAssertEqual(roundTrip.samples.last?.distance, roundTrip.distance)
        XCTAssertEqual(roundTrip.laps.compactMap(\.distance).reduce(0, +), 5149.90, accuracy: 0.000001)
        XCTAssertEqual(roundTrip.durations, workout.durations)
        XCTAssertEqual(roundTrip.events, workout.events)
        XCTAssertEqual(roundTrip.samples.map(\.time), workout.samples.map(\.time))
        XCTAssertEqual(roundTrip.samples.map(\.heartRate), workout.samples.map(\.heartRate))
        XCTAssertEqual(roundTrip.samples.map(\.latitude), workout.samples.map(\.latitude))
        XCTAssertEqual(roundTrip.samples.map(\.longitude), workout.samples.map(\.longitude))
        XCTAssertEqual(roundTrip.samples.map(\.speed), workout.samples.map(\.speed))
        XCTAssertEqual(roundTrip.samples.map(\.cadence), workout.samples.map(\.cadence))
        XCTAssertEqual(roundTrip.samples.map(\.altitude), workout.samples.map(\.altitude))
        XCTAssertTrue(export.disclosures.contains { $0.contains("m/s") })
        if let fixturePath = ProcessInfo.processInfo.environment["PACEFOLIO_FIXTURES_DIR"] {
            let dir = URL(fileURLWithPath: fixturePath, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try original.write(to: dir.appendingPathComponent("original.fit"))
            try export.data.write(to: dir.appendingPathComponent("edited.fit"))
            try Demo.data(.partial).write(to: dir.appendingPathComponent("partial.fit"))
        }
    }

    func testSummaryOnlyDistinguishesTrackFromEnteredDistance() throws {
        let source = try FIT(Demo.data(.full))
        let edit = Correction(distance: 3.2 * DistanceUnit.miles.meters, calories: 370, sport: .walk, title: "Custom title")
        let artifact = try source.edited(edit)
        let result = try FIT(artifact.data).workout
        XCTAssertEqual(result.distance, 5149.90)
        XCTAssertEqual(result.calories, 370)
        XCTAssertEqual(result.sport, .walk)
        XCTAssertEqual(result.samples, source.workout.samples)
        XCTAssertEqual(result.laps, source.workout.laps)
        XCTAssertTrue(artifact.disclosures.contains { $0.contains("can disagree") })
        XCTAssertTrue(artifact.disclosures.contains { $0.contains("Title and notes") })
    }

    func testPartialManualSummaryCannotBorrowSourceSamplesOrTime() throws {
        let partial = Revision(workout: try FIT(Demo.data(.partial)).workout)
        XCTAssertFalse(partial.workout.samples.isEmpty)
        XCTAssertTrue(partial.workout.samples.allSatisfy { $0.heartRate == nil })
        let manual = try Editing.manual(from: partial, distance: 5149.9008, duration: 1820, start: nil)
        XCTAssertEqual(manual.parent, partial.id)
        XCTAssertEqual(manual.workout.durations.reported, 1820)
        XCTAssertNil(manual.workout.durations.timer)
        XCTAssertNil(manual.workout.start)
        XCTAssertNil(manual.workout.end)
        XCTAssertTrue(manual.workout.samples.isEmpty)
        XCTAssertTrue(manual.workout.laps.isEmpty)
        XCTAssertTrue(manual.workout.splits.isEmpty)
        XCTAssertTrue(manual.workout.events.isEmpty)
        XCTAssertNil(manual.workout.calories)
        let draft = try Editing.manual(from: partial, distance: 5149.9008, duration: nil, start: nil)
        XCTAssertNil(draft.workout.pace(for: draft.basis))
        XCTAssertNoThrow(try WorkoutExport.make(.json, revision: draft))
        XCTAssertThrowsError(try WorkoutExport.make(.fit, revision: draft))
        XCTAssertThrowsError(try WorkoutExport.make(.gpx, revision: draft))
        XCTAssertThrowsError(try WorkoutExport.make(.tcx, revision: draft))
    }

    func testTrimClipsRecordedSamplesAndLeavesUnsupportedCaloriesUnknown() throws {
        let original = Revision(workout: try FIT(Demo.data(.full)).workout)
        let start = try XCTUnwrap(original.workout.samples[15].time)
        let end = try XCTUnwrap(original.workout.samples[91].time)
        let trimmed = try Editing.trim(original, start: start, end: end)
        XCTAssertEqual(trimmed.workout.samples.first?.time, start)
        XCTAssertEqual(trimmed.workout.samples.last?.time, end)
        XCTAssertEqual(trimmed.workout.samples.first?.distance, 0)
        XCTAssertEqual(trimmed.workout.samples.last?.distance, trimmed.workout.distance)
        XCTAssertEqual(trimmed.workout.durations.elapsed, end.timeIntervalSince(start))
        XCTAssertNil(trimmed.workout.calories)
        XCTAssertNil(trimmed.workout.laps.first?.calories)
        XCTAssertEqual(trimmed.workout.laps.last?.end, end)
        XCTAssertEqual(trimmed.parent, original.id)
    }

    func testGPSRecalculationKeepsGapsAndSkipsUnselectedSections() throws {
        let start = Date(timeIntervalSince1970: 1_750_000_000)
        let points = [0.0, 20, 200, 220].enumerated().map { index, time in
            Sample(time: start.addingTimeInterval(time), latitude: 37,
                   longitude: -122 + Double(index) / 1000, distance: Double(index * 20), speed: 1)
        }
        let source = Revision(workout: Workout(sport: .run, samples: points))
        let sections = Editing.gpsSections(source.workout)
        XCTAssertEqual(sections.count, 2)
        let output = try Editing.recalculateGPS(source, selection: [1])
        XCTAssertNil(output.workout.samples.first?.distance)
        XCTAssertEqual(output.workout.samples[2].distance, 0)
        XCTAssertEqual(output.workout.distance, sections[1].meters)
        XCTAssertEqual(output.workout.samples.map(\.time), points.map(\.time))
        XCTAssertEqual(output.workout.samples.map(\.longitude), points.map(\.longitude))
        XCTAssertEqual(output.workout.samples.map(\.speed), points.map(\.speed))
    }

    func testMergeHonorsOverlapPreferencesAndDoesNotDoubleCountCalories() throws {
        let start = Date(timeIntervalSince1970: 1_750_000_000)
        func source(offset: Int, heart: Double) -> Revision {
            let first = start.addingTimeInterval(Double(offset))
            let samples = [0, 10, 20].map { seconds in
                Sample(time: first.addingTimeInterval(Double(seconds)), latitude: 37,
                       longitude: -122, distance: Double(seconds * 2), heartRate: heart)
            }
            return Revision(workout: Workout(sport: .run, start: first, end: first.addingTimeInterval(20),
                                             durations: Durations(elapsed: 20, timer: 20),
                                             distance: 40, calories: 100, samples: samples))
        }
        let first = source(offset: 0, heart: 110)
        let second = source(offset: 10, heart: 140)
        var preferences = MergePreference()
        preferences.sensors = .second
        let merged = try Editing.merge(first, second, preferences: preferences)
        XCTAssertEqual(merged.timelineEdit?.overlap, 10)
        XCTAssertEqual(merged.timelineEdit?.gap, 0)
        XCTAssertEqual(merged.workout.distance, 60)
        XCTAssertEqual(merged.workout.durations.timer, 30)
        XCTAssertNil(merged.workout.calories)
        XCTAssertEqual(merged.workout.samples.filter { $0.time == start.addingTimeInterval(10) }.compactMap(\.heartRate), [140])
        XCTAssertEqual(merged.workout.samples.first?.sourceRevision, first.id)
        let separated = try Editing.merge(first, source(offset: 40, heart: 130), preferences: preferences)
        XCTAssertEqual(separated.timelineEdit?.gap, 20)
        XCTAssertEqual(separated.workout.durations.timer, 40)
        XCTAssertEqual(separated.workout.calories, 200)
    }

    func testChainedSectionsStayIntactAndAreIndividuallyValidated() throws {
        let source = Demo.data(.full)
        // An independent FIT section with one auxiliary HR message.
        let payload: [UInt8] = [0x40, 0, 0, 132, 0, 1, 6, 1, 2, 0, 141]
        var section: [UInt8] = [12, 32, 0, 0, UInt8(payload.count), 0, 0, 0, 46, 70, 73, 84] + payload
        let crc = FIT.crc(section)
        section += [UInt8(truncatingIfNeeded: crc), UInt8(crc >> 8)]
        let chained = try FIT(source + Data(section))
        let output = try chained.edited(Correction(distance: 5149.90, rescale: true))
        XCTAssertEqual(output.data.suffix(section.count), Data(section))
        XCTAssertEqual(try FIT(output.data).workout.distance, 5149.90)
        section[section.count - 1] ^= 1
        XCTAssertThrowsError(try FIT(source + Data(section)))
        XCTAssertThrowsError(try FIT(source + source))
    }

    func testTruncatedAndMalformedFIT() throws {
        let valid = Demo.data(.full)
        for count in [0, 1, 11, 12, 13, 40, valid.count - 1] {
            XCTAssertThrowsError(try FIT(Data(valid.prefix(count))))
        }
        var damaged = valid
        damaged[100] ^= 0x80
        XCTAssertThrowsError(try FIT(damaged))
        var badHeader = valid
        badHeader[8] = 0
        XCTAssertThrowsError(try FIT(badHeader))
        var undefined = Array(valid)
        undefined[14] = 15
        let checksum = FIT.crc(undefined.dropLast(2))
        undefined[undefined.count - 2] = UInt8(truncatingIfNeeded: checksum)
        undefined[undefined.count - 1] = UInt8(checksum >> 8)
        XCTAssertThrowsError(try FIT(Data(undefined)))
        let fit = try FIT(valid)
        var state: UInt64 = 73
        for _ in 0..<128 {
            state = state &* 2862933555777941757 &+ 3037000493
            let index = 14 + Int(state % UInt64(valid.count - 16))
            var candidate = Array(valid)
            candidate[index] ^= UInt8(truncatingIfNeeded: state >> 32) | 1
            let check = FIT.crc(candidate.dropLast(2))
            candidate[candidate.count - 2] = UInt8(truncatingIfNeeded: check)
            candidate[candidate.count - 1] = UInt8(check >> 8)
            _ = try? FIT(Data(candidate)).workout
        }
        XCTAssertThrowsError(try fit.edited(.init(distance: .infinity)))
        XCTAssertThrowsError(try fit.edited(.init(distance: 0.00001)))
    }

    func testPracticeRecognizesSampleImportedThroughFiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try Library(url: folder.appendingPathComponent("sample.sqlite"))
        let data = Demo.data(.partial)
        let imported = await library.importData(data, name: "my renamed sample.fit")
        guard case .imported(let id) = imported.first?.status else { return XCTFail("Expected a new recording") }
        let before = try await library.entry(id)
        let demo = await library.importData(data, name: Demo.Scenario.partial.filename, demo: .partial)
        XCTAssertEqual(demo.first?.status, .duplicate(id))
        let after = try await library.entry(id)
        XCTAssertEqual(after.source.demo, Demo.Scenario.partial.rawValue)
        XCTAssertEqual(after.source.name, before.source.name)
        XCTAssertEqual(after.revisions, before.revisions)
        let rows = try await library.rows()
        XCTAssertEqual(rows.map(\.source.demo), [Demo.Scenario.partial.rawValue])
    }

    func testZIPMemberErrorsDoNotPreventImportsAndExactDuplicatesSurviveReopen() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = folder.appendingPathComponent("library.sqlite")
        let library = try Library(url: db)
        let archive = try Archive(accessMode: .create)
        let good = Demo.data(.full)
        let bad = Data([0, 1, 2])
        for (name, bytes) in [("../up.fit", good), ("broken.fit", bad)] {
            try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(bytes.count), compressionMethod: .deflate) { offset, size in
                bytes.subdata(in: Int(offset)..<(Int(offset) + size))
            }
        }
        let zip = try XCTUnwrap(archive.data)
        let results = await library.importData(zip, name: "Garmin.zip")
        XCTAssertEqual(results.count, 2)
        guard case let .imported(id) = results[0].status else { return XCTFail("Expected valid member") }
        guard case .failed = results[1].status else { return XCTFail("Expected corrupt member") }
        let container = try await library.original(hash: Library.hash(zip))
        XCTAssertEqual(container, zip)
        let reopened = try Library(url: db)
        let duplicate = await reopened.importData(good, name: "renamed.fit")
        XCTAssertEqual(duplicate.first?.status, .duplicate(id))
        let entry = try await reopened.entry(id)
        let draft = try Editing.manual(from: entry.original, distance: 5149.90, duration: nil, start: nil)
        let updated = try await reopened.append(draft, to: id)
        XCTAssertEqual(updated.original, entry.original)
        let rows = try await library.rows()
        XCTAssertEqual(rows.first?.kind, .manual)
        XCTAssertEqual(rows.first?.revisionCount, 2)
    }

    func testGPXAndTCXRoundTripAndExternalEntityRejected() throws {
        let revision = Revision(workout: try FIT(Demo.data(.full)).workout)
        let gpx = try WorkoutExport.make(.gpx, revision: revision)
        let imported = try WorkoutXML.read(gpx.data, format: .gpx)
        XCTAssertEqual(imported.samples.map(\.latitude), revision.workout.samples.map(\.latitude))
        XCTAssertNil(imported.distance)
        let tcx = try WorkoutExport.make(.tcx, revision: revision)
        let read = try WorkoutXML.read(tcx.data, format: .tcx)
        XCTAssertEqual(read.distance, revision.workout.distance)
        XCTAssertEqual(read.samples.count, revision.workout.samples.count)
        XCTAssertEqual(read.samples.first?.heartRate, revision.workout.samples.first?.heartRate)
        let entity = Data("""
            <?xml version="1.0"?><!DOCTYPE gpx [<!ENTITY x SYSTEM "file:///etc/hosts">]><gpx>&x;</gpx>
            """.utf8)
        XCTAssertThrowsError(try WorkoutXML.read(entity, format: .gpx))
    }
}
