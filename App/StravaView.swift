import AuthenticationServices
import Foundation
import PaceCore
import Security
import SwiftUI

@MainActor
final class StravaAccount: NSObject, ASWebAuthenticationPresentationContextProviding {
    struct Configuration {
        let clientID: String
        let server: URL
        let callbackHost: String
        static var current: Self? {
            guard let id = Bundle.main.object(forInfoDictionaryKey: "PacefolioStravaClientID") as? String,
                  Int(id).map({ $0 > 0 }) == true,
                  let address = Bundle.main.object(forInfoDictionaryKey: "PacefolioStravaOAuthServer") as? String,
                  let url = URL(string: address), url.scheme == "https", url.user == nil, url.password == nil,
                  let host = url.host, url.query == nil, url.fragment == nil else { return nil }
            return Self(clientID: id, server: url, callbackHost: host)
        }
    }

    struct Tokens: Codable {
        let access_token: String
        let refresh_token: String
        let expires_at: Double
        var athlete_id: Int64?
        var account: String {
            Library.hash(Data("strava:\(athlete_id ?? 0)".utf8))
        }
    }

    private struct State: Decodable { let state: String }
    private var authentication: ASWebAuthenticationSession?
    private let config: Configuration
    private let key: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                     kSecAttrService as String: "com.pacefolio.app.strava",
                                     kSecAttrAccount as String: "athlete"]

    init(config: Configuration) { self.config = config }

    func existing() throws -> Tokens? {
        var query = key
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var output: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &output)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = output as? Data else {
            throw WorkoutError.unsupported("The Strava Keychain entry is unavailable.")
        }
        return try JSONDecoder().decode(Tokens.self, from: data)
    }

    private func save(_ tokens: Tokens) throws {
        let bytes = try JSONEncoder().encode(tokens)
        let updates = [kSecValueData as String: bytes]
        var status = SecItemUpdate(key as CFDictionary, updates as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = key
            attributes[kSecValueData as String] = bytes
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw WorkoutError.unsupported("The Strava session could not be saved to Keychain.") }
    }

    func token() async throws -> Tokens {
        guard let old = try existing() else { throw WorkoutError.unsupported("Connect a Strava account first.") }
        guard old.expires_at < Date().timeIntervalSince1970 + 60 else { return old }
        var tokens: Tokens = try await post("oauth/refresh", values: ["refresh_token": old.refresh_token])
        tokens.athlete_id = old.athlete_id
        try save(tokens)
        return tokens
    }

    func connect() async throws -> Tokens {
        let verifier = UUID().uuidString.replacingOccurrences(of: "-", with: "") +
            UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let state: State = try await post("oauth/prepare", values: ["challenge": Library.hash(Data(verifier.utf8))])
        var auth = URLComponents(string: "https://www.strava.com/oauth/mobile/authorize")!
        let callback = "pacefolio://\(config.callbackHost)/oauth"
        auth.queryItems = [
            URLQueryItem(name: "client_id", value: config.clientID), URLQueryItem(name: "redirect_uri", value: callback),
            URLQueryItem(name: "response_type", value: "code"), URLQueryItem(name: "approval_prompt", value: "auto"),
            URLQueryItem(name: "scope", value: "activity:write,activity:read_all"), URLQueryItem(name: "state", value: state.state)
        ]
        let returned = try await authorize(auth.url!)
        guard let components = URLComponents(url: returned, resolvingAgainstBaseURL: false),
              components.scheme == "pacefolio", components.host == config.callbackHost, components.path == "/oauth",
              let query = components.queryItems,
              query.filter({ $0.name == "state" }).map(\.value) == [state.state],
              query.filter({ $0.name == "code" }).count == 1,
              let code = query.first(where: { $0.name == "code" })?.value, !code.isEmpty,
              let scope = query.first(where: { $0.name == "scope" })?.value,
              Set(scope.split(whereSeparator: { $0 == "," || $0 == " " }))
                .isSuperset(of: ["activity:write", "activity:read_all"]) else {
            throw WorkoutError.unsupported("Strava authorization was declined, lost its session, or omitted upload and activity read access.")
        }
        let tokens: Tokens = try await post("oauth/exchange", values: ["code": code, "state": state.state, "verifier": verifier])
        guard tokens.athlete_id != nil else { throw WorkoutError.unsupported("The OAuth response did not identify the connected athlete.") }
        try save(tokens)
        return tokens
    }

    func disconnect() async throws {
        let current = try await token()
        var request = URLRequest(url: URL(string: "https://www.strava.com/oauth/deauthorize")!)
        request.httpMethod = "POST"
        request.setValue("Bearer " + current.access_token, forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) || http.statusCode == 401 else {
            throw WorkoutError.unsupported("Strava did not confirm disconnection.")
        }
        let result = SecItemDelete(key as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else {
            throw WorkoutError.unsupported("Could not remove the disconnected session from Keychain.")
        }
    }

    private func authorize(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "pacefolio") { url, _ in
                if let url { continuation.resume(returning: url) }
                else { continuation.resume(throwing: WorkoutError.unsupported("Strava sign-in was cancelled or unavailable.")) }
            }
            authentication = session
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = true
            if !session.start() {
                authentication = nil
                continuation.resume(throwing: WorkoutError.unsupported("Could not open the Strava sign-in page."))
            }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }

    private func post<T: Decodable>(_ path: String, values: [String: String]) async throws -> T {
        var request = URLRequest(url: config.server.appending(path: path))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(values)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 15
        let (bytes, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw WorkoutError.unsupported("The Strava sign-in service could not complete the request. Reconnect if authorization has expired.")
        }
        return try JSONDecoder().decode(T.self, from: bytes)
    }
}

struct StravaUploadItem {
    let revision: Revision
    let data: Data
}

struct StravaUploadView: View {
    let items: [StravaUploadItem]
    let format: String
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @State private var account: StravaAccount?
    @State private var accountID: String?
    @State private var athlete: Int64?
    @State private var receipts: [UUID: UploadReceipt] = [:]
    @State private var distances: [UUID: Double] = [:]
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Destination · Strava") {
                    Text("\(items.count) \(items.count == 1 ? "workout" : "workouts") · \(format.uppercased())")
                    if let athlete {
                        LabeledContent("Connected athlete", value: String(athlete))
                    }
                    if format == "manual" {
                        Text("Only Me · Sends the title, sport, start time, elapsed seconds and distance. The partial file, GPS and sensor readings stay on your phone.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("Strava receives the previewed file, workout title and notes. Pacefolio reads the resulting activity to verify its distance and reconcile uncertain uploads. You will see the actual distance if Strava makes it available.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("Selection") {
                    ForEach(items, id: \.revision.id) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.revision.workout.title)
                            if format == "manual", let start = item.revision.workout.start,
                               let duration = item.revision.workout.durations.reported {
                                let workout = item.revision.workout
                                Text("\(workout.sport.rawValue) · \(Display.distance(workout.distance, unit: unit)) \(unit.rawValue) · \(Int(duration.rounded())) seconds")
                                Text(start.formatted(date: .abbreviated, time: .standard))
                            }
                            Text(status(for: item.revision.id)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if accountID == nil {
                    Button("Connect Strava") { run(.connect) }.disabled(busy)
                } else {
                    Button("Confirm upload to Strava") { run(.upload) }.disabled(busy || !canSubmit)
                    if format == "manual" {
                        Link("Review activities on Strava", destination: URL(string: "https://www.strava.com/athlete/training")!)
                    } else {
                        Button("Check upload status") { run(.reconcile) }.disabled(busy || receipts.isEmpty)
                    }
                    Button("Disconnect Strava", role: .destructive) { run(.disconnect) }.disabled(busy)
                }
                if busy { ProgressView() }
                if let message { Text(message).font(.footnote) }
            }
            .navigationTitle("Upload to Strava")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.disabled(busy) } }
            .task {
                guard let configuration = StravaAccount.Configuration.current else { return }
                let access = StravaAccount(config: configuration)
                account = access
                do {
                    let stored = try access.existing()
                    athlete = stored?.athlete_id
                    accountID = stored?.account
                    try await loadReceipts()
                    if receipts.values.contains(where: { $0.state == .processing }) { run(.reconcile) }
                } catch { message = "Could not open the Strava session or upload history." }
            }
        }.interactiveDismissDisabled(busy)
    }

    private enum Action { case connect, upload, reconcile, disconnect }

    private var canSubmit: Bool {
        items.contains { item in
            guard let receipt = receipts[item.revision.id] else { return true }
            return receipt.state == .rateLimited && receipt.retryAfter.map { $0 <= Date() } == true
        }
    }

    private func loadReceipts() async throws {
        guard let library = model.library, let accountID else { return }
        for item in items {
            receipts[item.revision.id] = try await library.stravaReceipt(revision: item.revision.id, account: accountID)
        }
    }

    private func status(for revision: UUID) -> String {
        guard let receipt = receipts[revision] else { return "Ready to upload" }
        switch receipt.state {
        case .accepted:
            if let distance = distances[revision] { return "Accepted · \(Display.distance(distance, unit: unit)) \(unit.rawValue) on Strava" }
            return "Accepted by Strava · distance unavailable"
        case .duplicate: return "Strava identified a duplicate"
        case .rejected: return "Strava rejected the upload. Review the activity and the file format."
        case .rateLimited: return "Rate limited · retry after \(receipt.retryAfter?.formatted(date: .omitted, time: .shortened) ?? "the limit resets")"
        case .processing: return "Processing on Strava"
        case .submitting, .unknown:
            if format == "manual" { return "Post uncertain. Review your activities in Strava. Automatic reposting is blocked." }
            return "Acceptance uncertain. Check status or review your activities before another upload."
        }
    }

    private func run(_ action: Action) {
        guard let account, let library = model.library else { return }
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                if action == .disconnect {
                    try await account.disconnect()
                    try await library.clearStravaIDs()
                    athlete = nil
                    accountID = nil
                    receipts = [:]
                    distances = [:]
                    return
                }
                if action == .connect {
                    let connected = try await account.connect()
                    athlete = connected.athlete_id
                    accountID = connected.account
                    try await loadReceipts()
                    return
                }
                let tokens = try await account.token()
                guard tokens.account == accountID else {
                    message = "The connected account changed. Reopen this screen to confirm the destination."
                    return
                }
                let api = StravaAPI()
                for item in items {
                    let id = item.revision.id
                    var receipt = receipts[id]
                    if action == .upload {
                        if format == "manual" {
                            receipt = try await api.createManual(library: library, revision: item.revision,
                                                                 account: tokens.account, accessToken: tokens.access_token)
                        } else {
                            receipt = try await api.submit(library: library, revision: id, account: tokens.account,
                                                       accessToken: tokens.access_token, data: item.data, format: format,
                                                       title: item.revision.workout.title, notes: item.revision.workout.notes)
                        }
                        receipts[id] = receipt
                        if receipt?.state == .rateLimited { break }
                    }
                    if var current = receipt {
                        if current.state == .processing {
                            for _ in 0..<4 where current.state == .processing {
                                try await Task.sleep(for: .seconds(2))
                                current = try await api.reconcile(library: library, receipt: current, accessToken: tokens.access_token,
                                                                  start: item.revision.workout.start)
                                receipts[id] = current
                                if current.retryAfter.map({ $0 > Date() }) == true { break }
                            }
                        } else if action == .reconcile && format != "manual" {
                            current = try await api.reconcile(library: library, receipt: current, accessToken: tokens.access_token,
                                                              start: item.revision.workout.start)
                            receipts[id] = current
                        }
                        if current.state == .processing {
                            model.awaitingStrava = true
                            model.scheduleSync()
                        }
                        if current.retryAfter.map({ $0 > Date() }) == true { break }
                        if let activity = current.activityID {
                            distances[id] = try await api.distance(activityID: activity, accessToken: tokens.access_token)
                        }
                    }
                }
            } catch let error as WorkoutError { message = error.localizedDescription }
            catch { message = "The Strava request could not be completed. Your recorded upload status is available when you reopen this screen." }
        }
    }
}
