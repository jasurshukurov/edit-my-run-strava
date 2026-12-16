import Foundation
@testable import PaceCore
import XCTest

final class StravaTests: XCTestCase {
    func testManualActivityIsPrivateAndNeverIncludesPartialRecording() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("db.sqlite")
        let library = try Library(url: url)
        let source = Revision(workout: Workout(sport: .run, title: "Partial run"))
        var revision = try Editing.manual(from: source, distance: 5149.9008, duration: 1872,
                                          start: Date(timeIntervalSince1970: 1_700_000_000))
        revision.workout.timeZoneOffset = 7200
        revision.workout.title = "A & B + café"
        let api = StravaAPI { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/api/v3/activities")
            XCTAssertEqual(request.httpMethod, "POST")
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            XCTAssertEqual(Set(body.components(separatedBy: "&")), [
                "name=A%20%26%20B%20%2B%20caf%C3%A9", "sport_type=Run", "elapsed_time=1872",
                "start_date_local=2023-11-15T00%3A13%3A20%2B02%3A00", "distance=5149.9008", "visibility=only_me"
            ])
            return Self.response(url, 201, "{\"id\":91,\"distance\":5149.9}")
        }
        let accepted = try await api.createManual(library: library, revision: revision, account: "a", accessToken: "mock")
        XCTAssertEqual(accepted.state, .accepted)
        XCTAssertEqual(accepted.activityID, 91)
        XCTAssertNil(accepted.uploadID)
        let blocked = StravaAPI { _ in XCTFail("Unexpected second post"); throw URLError(.timedOut) }
        let prior = try await blocked.createManual(library: Library(url: url), revision: revision, account: "a", accessToken: "mock")
        XCTAssertEqual(prior.activityID, 91)
        let draft = try Editing.manual(from: source, distance: 5149.9008, duration: nil, start: Date())
        do {
            _ = try await blocked.createManual(library: library, revision: draft, account: "a", accessToken: "mock")
            XCTFail("Missing duration was accepted")
        } catch WorkoutError.invalid { }
    }

    func testManualPostTimeoutAndRejectionKeepSeparateAccountReceipts() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("library.sqlite")
        let store = try Library(url: url)
        let source = Revision(workout: Workout(sport: .run))
        let revision = try Editing.manual(from: source, distance: 5149.9, duration: 1840, start: Date())
        let interrupted = StravaAPI { _ in throw URLError(.timedOut) }
        let result = try await interrupted.createManual(library: store, revision: revision, account: "one", accessToken: "mock")
        XCTAssertEqual(result.state, .unknown)
        let reopened = try Library(url: url)
        let blocked = StravaAPI { _ in XCTFail("Timeout must not trigger another post"); throw URLError(.timedOut) }
        let existing = try await blocked.createManual(library: reopened, revision: revision, account: "one", accessToken: "mock")
        XCTAssertEqual(existing.state, .unknown)
        let denied = StravaAPI { request in Self.response(try XCTUnwrap(request.url), 403, "{}") }
        let rejected = try await denied.createManual(library: reopened, revision: revision, account: "two", accessToken: "mock")
        XCTAssertEqual(rejected.state, .rejected)
        let unresolved = try await reopened.stravaReceipt(revision: revision.id, account: "one")
        XCTAssertEqual(unresolved?.state, .unknown)
    }

    func testTimeoutThenReconcileAfterLibraryReopensWithoutCreatingDuplicate() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("library.sqlite")
        let id = UUID()
        let library = try Library(url: url)
        let offline = StravaAPI { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertTrue(String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains(id.uuidString.lowercased()))
            throw URLError(.timedOut)
        }
        let timedOut = try await offline.submit(library: library, revision: id, account: "test-account", accessToken: "mock",
                                               data: Demo.data(.full), format: "fit", title: nil, notes: nil)
        XCTAssertEqual(timedOut.state, .unknown)
        let reopened = try Library(url: url)
        let next = StravaAPI { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.httpMethod, "GET")
            if url.path.contains("athlete/activities") {
                return Self.response(url, 200, "[{\"id\":42,\"external_id\":\"pacefolio-\(id.uuidString.lowercased())\"}]")
            }
            return Self.response(url, 200, "{\"id\":42,\"distance\":4890.25}")
        }
        let repeated = try await next.submit(library: reopened, revision: id, account: "test-account", accessToken: "mock",
                                             data: Demo.data(.full), format: "fit", title: nil, notes: nil)
        XCTAssertEqual(repeated.state, .unknown)
        let resolved = try await next.reconcile(library: reopened, receipt: repeated, accessToken: "mock", start: Date())
        XCTAssertEqual(resolved.state, .accepted)
        XCTAssertEqual(resolved.activityID, 42)
        let actual = try await next.distance(activityID: 42, accessToken: "mock")
        XCTAssertEqual(actual, 4890.25)
    }

    func testAsynchronousRejectionDuplicateAndRateLimit() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try Library(url: folder.appendingPathComponent("library.sqlite"))
        let api = StravaAPI { request in
            let url = try XCTUnwrap(request.url)
            if request.httpMethod == "POST" {
                return Self.response(url, 201, "{\"id_str\":\"799\",\"status\":\"processing\"}")
            }
            return Self.response(url, 200, "{\"id\":799,\"activity_id\":null,\"error\":\"malformed activity data\"}")
        }
        let id = UUID()
        let processing = try await api.submit(library: library, revision: id, account: "test-account", accessToken: "mock",
                                              data: Demo.data(.full), format: "fit", title: "Test", notes: nil)
        XCTAssertEqual(processing.state, .processing)
        XCTAssertEqual(processing.uploadID, 799)
        let rejected = try await api.reconcile(library: library, receipt: processing, accessToken: "mock", start: nil)
        XCTAssertEqual(rejected.state, .rejected)

        let duplicate = StravaAPI { request in
            Self.response(try XCTUnwrap(request.url), 409, "{\"error\":\"This activity is a duplicate of activity 42\"}")
        }
        let found = try await duplicate.submit(library: library, revision: UUID(), account: "test-account", accessToken: "mock",
                                               data: Demo.data(.full), format: "fit", title: nil, notes: nil)
        XCTAssertEqual(found.state, .duplicate)

        let limited = StravaAPI { request in
            Self.response(try XCTUnwrap(request.url), 429, "{}", headers: ["Retry-After": "90"])
        }
        let rate = try await limited.submit(library: library, revision: UUID(), account: "test-account", accessToken: "mock",
                                             data: Demo.data(.full), format: "fit", title: nil, notes: nil)
        XCTAssertEqual(rate.state, .rateLimited)
        XCTAssertGreaterThan(try XCTUnwrap(rate.retryAfter).timeIntervalSinceNow, 85)
    }

    func testProcessingRelaunchAcceptanceAndExpiration() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("library.sqlite")
        let id = UUID()
        let store = try Library(url: url)
        let upload = StravaAPI { request in
            Self.response(try XCTUnwrap(request.url), 201, "{\"id_str\":\"12345\"}")
        }
        _ = try await upload.submit(library: store, revision: id, account: "one", accessToken: "mock",
                                    data: Demo.data(.full), format: "fit", title: nil, notes: nil)
        let reopened = try Library(url: url)
        let other = try await reopened.pendingStrava(account: "two")
        XCTAssertTrue(other.isEmpty)
        let pending = try await reopened.pendingStrava(account: "one")
        let receipt = try XCTUnwrap(pending.first)
        let poll = StravaAPI { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertTrue(url.path.hasSuffix("/uploads/12345"))
            return Self.response(url, 200, "{\"id\":12345,\"activity_id\":77}")
        }
        let accepted = try await poll.reconcile(library: reopened, receipt: receipt, accessToken: "mock", start: nil)
        XCTAssertEqual(accepted.activityID, 77)
        _ = try await reopened.pendingStrava(account: nil, now: Date().addingTimeInterval(7 * 86400))
        let expired = try await reopened.stravaReceipt(revision: id, account: "one")
        XCTAssertNil(expired?.uploadID)
        XCTAssertNil(expired?.activityID)
        XCTAssertEqual(expired?.state, .accepted)
    }

    private static func response(_ url: URL, _ status: Int, _ json: String,
                                 headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
        (Data(json.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }
}
