import Foundation

public struct UploadReceipt: Codable, Equatable {
    public enum State: String, Codable {
        case submitting, unknown, processing, accepted, duplicate, rejected, rateLimited
    }

    public let revision: UUID
    public let account: String
    public internal(set) var state: State
    public internal(set) var uploadID: Int64?
    public internal(set) var activityID: Int64?
    public internal(set) var retryAfter: Date?
    public internal(set) var updated: Date
    public var externalID: String { "pacefolio-" + revision.uuidString.lowercased() }
}

public struct StravaAPI: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let transport: Transport
    private static let api = URL(string: "https://www.strava.com/api/v3")!

    public init(transport: @escaping Transport = { request in
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }) { self.transport = transport }

    public func submit(library: Library, revision: UUID, account: String, accessToken: String,
                       data: Data, format: String, title: String?, notes: String?) async throws -> UploadReceipt {
        guard ["fit", "tcx", "gpx"].contains(format), !data.isEmpty, data.count <= FIT.maximumBytes else {
            throw WorkoutError.unsupported("Strava upload requires a supported activity file within the size limit.")
        }
        let receipt = try await library.beginStrava(revision: revision, account: account)
        guard let receipt else {
            guard let prior = try await library.stravaReceipt(revision: revision, account: account) else {
                throw WorkoutError.storage
            }
            return prior
        }
        let boundary = "Pacefolio-" + UUID().uuidString
        var request = makeRequest("uploads", token: accessToken)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("data_type", format)
        field("external_id", receipt.externalID)
        if let title, !title.isEmpty { field("name", String(title.prefix(250))) }
        if let notes, !notes.isEmpty { field("description", String(notes.prefix(2000))) }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"workout.\(format)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        request.httpBody = body
        let updated: UploadReceipt
        do {
            let (result, response) = try await transport(request)
            updated = applying(result, response: response, to: receipt, submitting: true)
        } catch {
            var uncertain = receipt
            uncertain.state = .unknown
            updated = uncertain
        }
        return try await library.updateStrava(updated)
    }

    public func createManual(library: Library, revision: Revision, account: String,
                             accessToken: String) async throws -> UploadReceipt {
        let workout = revision.workout
        guard revision.kind == .manual, let start = workout.start,
              let duration = workout.durations.reported, (1...4_294_967).contains(duration),
              let distance = workout.distance, distance > 0, distance.isFinite else {
            throw WorkoutError.invalid("Enter a start time, full duration and distance to post a manual workout.")
        }
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = workout.timeZoneOffset.flatMap(TimeZone.init(secondsFromGMT:)) ?? .current
        let fields = [
            ("name", String(workout.title.prefix(250))),
            ("sport_type", workout.sport == .other ? "Workout" : workout.sport.rawValue),
            ("elapsed_time", String(Int(duration.rounded()))),
            ("start_date_local", formatter.string(from: start)),
            ("distance", String(distance)),
            ("visibility", "only_me")
        ]
        let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let body = try fields.map { key, value in
            guard let encoded = value.addingPercentEncoding(withAllowedCharacters: unreserved) else {
                throw WorkoutError.invalid("Could not encode the manual workout.")
            }
            return key + "=" + encoded
        }.joined(separator: "&")
        var request = makeRequest("activities", token: accessToken)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)
        guard var receipt = try await library.beginStrava(revision: revision.id, account: account) else {
            guard let prior = try await library.stravaReceipt(revision: revision.id, account: account) else {
                throw WorkoutError.storage
            }
            return prior
        }
        // The activity endpoint returns an activity ID directly and has no upload ID.
        do {
            let (data, response) = try await transport(request)
            if (200...299).contains(response.statusCode) {
                if let activity = try? JSONDecoder().decode(Activity.self, from: data), activity.id > 0 {
                    receipt.activityID = activity.id
                    receipt.state = .accepted
                } else { receipt.state = .unknown }
            } else {
                receipt = applying(data, response: response, to: receipt, submitting: true)
            }
        } catch { receipt.state = .unknown }
        return try await library.updateStrava(receipt)
    }

    public func reconcile(library: Library, receipt: UploadReceipt, accessToken: String,
                          start: Date?) async throws -> UploadReceipt {
        guard [.processing, .unknown, .submitting].contains(receipt.state),
              receipt.retryAfter.map({ $0 <= Date() }) ?? true else { return receipt }
        if let id = receipt.uploadID {
            let (body, response) = try await transport(makeRequest("uploads/\(id)", token: accessToken))
            return try await library.updateStrava(applying(body, response: response, to: receipt, submitting: false))
        }
        guard let start else { return receipt }
        var request = makeRequest("athlete/activities", token: accessToken)
        guard let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return receipt
        }
        components.queryItems = [
            URLQueryItem(name: "after", value: String(Int(start.timeIntervalSince1970 - 86_400))),
            URLQueryItem(name: "before", value: String(Int(start.timeIntervalSince1970 + 86_400))),
            URLQueryItem(name: "per_page", value: "100")
        ]
        request.url = components.url
        let (body, response) = try await transport(request)
        var updated = receipt
        if response.statusCode == 429 {
            updated.retryAfter = rateReset(response)
            return try await library.updateStrava(updated)
        }
        guard (200...299).contains(response.statusCode),
              let activities = try? JSONDecoder().decode([Activity].self, from: body) else { return receipt }
        let identifiers = ["", ".fit", ".tcx", ".gpx"].map { receipt.externalID + $0 }
        if let match = activities.first(where: { identifiers.contains($0.external_id ?? "") }) {
            updated.activityID = match.id
            updated.state = .accepted
            return try await library.updateStrava(updated)
        }
        return receipt
    }

    public func distance(activityID: Int64, accessToken: String) async throws -> Double? {
        let (body, response) = try await transport(makeRequest("activities/\(activityID)", token: accessToken))
        guard (200...299).contains(response.statusCode) else { return nil }
        return try JSONDecoder().decode(Activity.self, from: body).distance
    }

    private struct Response: Decodable {
        var id: Int64?
        var id_str: String?
        var activity_id: Int64?
        var status: String?
        var message: String?
        var error: String?
    }

    private struct Activity: Decodable {
        var id: Int64
        var external_id: String?
        var distance: Double?
    }

    private func makeRequest(_ path: String, token: String) -> URLRequest {
        var request = URLRequest(url: Self.api.appending(path: path))
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func applying(_ data: Data, response: HTTPURLResponse, to receipt: UploadReceipt,
                          submitting: Bool) -> UploadReceipt {
        var updated = receipt
        let result = try? JSONDecoder().decode(Response.self, from: data)
        let code = response.statusCode
        if code == 429 {
            updated.retryAfter = rateReset(response)
            if submitting { updated.state = .rateLimited }
            return updated
        }
        updated.retryAfter = nil
        if (result?.error ?? result?.message ?? result?.status ?? "").localizedCaseInsensitiveContains("duplicate") {
            updated.state = .duplicate
        } else if (200...299).contains(code), let activity = result?.activity_id, activity > 0 {
            updated.activityID = activity
            updated.state = .accepted
        } else if (200...299).contains(code), let error = result?.error, !error.isEmpty {
            updated.state = .rejected
        } else if (200...299).contains(code),
                  let upload = result?.id_str.flatMap(Int64.init) ?? result?.id ?? receipt.uploadID, upload > 0 {
            updated.uploadID = upload
            updated.state = .processing
        } else if submitting && [400, 401, 403, 413, 415, 422].contains(code) {
            updated.state = .rejected
        } else if submitting {
            updated.state = .unknown
        }
        return updated
    }

    private func rateReset(_ response: HTTPURLResponse) -> Date {
        if let header = response.value(forHTTPHeaderField: "Retry-After"), let seconds = Double(header), seconds >= 0 {
            return Date().addingTimeInterval(seconds)
        }
        let now = Date().timeIntervalSince1970
        for prefix in ["X-RateLimit", "X-ReadRateLimit"] {
            let limit = response.value(forHTTPHeaderField: prefix + "-Limit")?.split(separator: ",").last
            let used = response.value(forHTTPHeaderField: prefix + "-Usage")?.split(separator: ",").last
            if let limit, let used, let daily = Int(limit), let requests = Int(used), requests >= daily {
                return Date(timeIntervalSince1970: (floor(now / 86400) + 1) * 86400 + 3)
            }
        }
        return Date(timeIntervalSince1970: (floor(now / 900) + 1) * 900 + 3)
    }
}
