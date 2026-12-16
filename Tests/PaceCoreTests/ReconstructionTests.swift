import Foundation
@testable import PaceCore
import XCTest

final class ReconstructionTests: XCTestCase {
    private let gpx = Data("""
    <gpx><trk><trkseg><trkpt lat="10" lon="12"><time>2025-01-01T00:00:00Z</time></trkpt>
    <trkpt lat="10.001" lon="12"/></trkseg><trkseg><trkpt lat="43" lon="16"/>
    <trkpt lat="43.001" lon="16"/></trkseg></trk></gpx>
    """.utf8)

    func testDrawingUndoAndManualCopy() throws {
        let original = Revision(workout: Workout(distance: 500, samples: [Sample(heartRate: 91)]))
        let manual = try Editing.manual(from: original, distance: 5149.9, duration: nil, start: nil)
        var route = ReconstructedRoute.drawing()
        XCTAssertThrowsError(try route.add(.init(.nan, 12)))
        try route.add(.init(0, 0))
        XCTAssertThrowsError(try route.add(.init(0, 0)))
        XCTAssertThrowsError(try route.attaching(to: manual))
        try route.add(.init(0, 0.01))
        XCTAssertEqual(route.meters, 1113.2, accuracy: 1)
        let saved = try route.attaching(to: manual)
        XCTAssertEqual(saved.kind, .manual)
        XCTAssertEqual(saved.parent, manual.id)
        XCTAssertEqual(saved.workout, manual.workout)
        XCTAssertNil(manual.reconstruction)
        XCTAssertTrue(saved.workout.samples.isEmpty)
        let json = try WorkoutExport.make(.json, revision: saved)
        XCTAssertTrue(String(decoding: json.data, as: UTF8.self).contains("reconstruction"))
        XCTAssertThrowsError(try WorkoutExport.make(.gpx, revision: saved))
        route.undo()
        XCTAssertThrowsError(try route.validate())
        route.resetDrawing()
        XCTAssertEqual(route.count, 0)
    }

    func testContinueAndReusePreserveBreaksAndSource() throws {
        let workout = Workout(samples: [
            Sample(time: Date(timeIntervalSince1970: 0), latitude: 0, longitude: 0, heartRate: 98),
            Sample(time: Date(timeIntervalSince1970: 8), latitude: 0, longitude: 0.001),
            Sample(time: Date(timeIntervalSince1970: 92), latitude: 48, longitude: 1)
        ])
        let original = Revision(workout: workout)
        var route = try ReconstructedRoute.fromRecording(original, extend: true)
        XCTAssertThrowsError(try route.attaching(to: original))
        try route.add(.init(48.001, 1))
        XCTAssertEqual(route.sections.map(\.count), [2,2])
        XCTAssertEqual(route.meters, 222, accuracy: 2)
        let copy = try route.attaching(to: original)
        XCTAssertEqual(copy.workout, workout)
        XCTAssertEqual(copy.reconstruction?.sourceRevision, original.id)
        let reused = try ReconstructedRoute.reuse(copy)
        XCTAssertEqual(reused.sections, route.sections)
        XCTAssertEqual(reused.sourceRevision, copy.id)
        let other = try reused.attaching(to: Revision(workout: Workout()))
        XCTAssertNil(other.workout.distance)
        XCTAssertNil(other.workout.start)
        XCTAssertTrue(other.workout.samples.isEmpty)
        let edited = try Editing.correction(from: other, edit: Correction(distance: 500))
        XCTAssertEqual(edited.reconstruction, reused)
    }

    func testGPXTrackAndRouteRoundTripWithoutSampleTimes() throws {
        let route = try ReconstructedRoute.importGPX(gpx)
        XCTAssertEqual(route.sections.map(\.count), [2,2])
        XCTAssertEqual(route.meters, 222, accuracy: 2)
        let saved = try route.attaching(to: Revision(workout: Workout()))
        let artifact = try WorkoutExport.make(.routeGPX, revision: saved)
        XCTAssertFalse(String(decoding: artifact.data, as: UTF8.self).contains("<time>"))
        let parsed = try ReconstructedRoute.importGPX(artifact.data)
        XCTAssertEqual(parsed.sections, route.sections)
        let planned = try ReconstructedRoute.importGPX(Data("<gpx><rte><rtept lat='0' lon='1'/><rtept lat='0' lon='2'/></rte></gpx>".utf8))
        XCTAssertEqual(planned.count, 2)
        for bad in ["<gpx/>", "<gpx><rte><rtept lat='0' lon='1'/><rtept lat='91' lon='1'/></rte></gpx>", "<!DOCTYPE gpx><gpx/>", "<gpx><trk>"] {
            XCTAssertThrowsError(try ReconstructedRoute.importGPX(Data(bad.utf8)))
        }
    }

    func testAttachedGPXAndOriginalSurviveRelaunch() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("store.sqlite")
        let db = try Library(url: url)
        let fit = Demo.data(.partial)
        let result = await db.importData(fit, name: "partial.fit")
        guard case .imported(let id) = result.first?.status else { return XCTFail() }
        let entry = try await db.entry(id)
        let copy = try ReconstructedRoute.importGPX(gpx).attaching(to: entry.original)
        do {
            _ = try await db.append(copy, to: id, attachedGPX: Data())
            XCTFail("Wrong source accepted")
        } catch {}
        _ = try await db.append(copy, to: id, attachedGPX: gpx)
        let again = try Library(url: url)
        let reloaded = try await again.entry(id)
        XCTAssertEqual(reloaded.revisions.count, 2)
        XCTAssertEqual(reloaded.current.reconstruction, copy.reconstruction)
        let retainedGPX = try await again.original(hash: Library.hash(gpx))
        let retainedFIT = try await again.original(hash: Library.hash(fit))
        XCTAssertEqual(retainedGPX, gpx)
        XCTAssertEqual(retainedFIT, fit)
    }
}
