import BackgroundTasks
import HealthKit
import PaceCore
import SwiftUI

extension LibraryModel {
    static let refreshID = "com.pacefolio.refresh"

    func scheduleSync() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshID)
        guard rule != nil || awaitingStrava || outbox.contains(where: { $0.state == .pending }) else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 3600)
        do { try BGTaskScheduler.shared.submit(request) }
        catch { syncStatus = "Background refresh unavailable. Open Pacefolio to resume." }
    }

    func resumeSync() async {
        guard let library, !syncing else { return }
        syncing = true
        defer {
            syncing = false
            scheduleSync()
        }
        await runOutbox()
        await resumeUploads(library)
        do {
            rule = try await library.healthRule()
            guard var current = rule else { return }
            let access = HealthAccess()
            let predicate = HKQuery.predicateForSamples(withStart: current.since, end: nil, options: .strictStartDate)
            var count = 0
            while !Task.isCancelled {
                let anchor = try current.anchor.flatMap {
                    try NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: $0)
                }
                let query = HKAnchoredObjectQueryDescriptor(predicates: [.workout(predicate)], anchor: anchor, limit: 20)
                let page = try await query.result(for: access.store)
                for source in page.addedSamples where access.isExternal(source) {
                    try Task.checkCancellation()
                    guard rule?.id == current.id else { return }
                    let sport = access.sport(from: source.workoutActivityType)
                    if let selected = current.sport, selected != sport { continue }
                    let workout = try await access.read(source, routes: current.routes, heart: current.heart)
                    guard rule?.id == current.id, current.includes(workout) else { continue }
                    let result = try await library.importWorkout(workout, healthID: source.uuid.uuidString)
                    if case .imported = result.status { count += 1 }
                }
                let bytes = try NSKeyedArchiver.archivedData(withRootObject: page.newAnchor, requiringSecureCoding: true)
                try await library.advanceHealthRule(current, anchor: bytes)
                current.anchor = bytes
                if page.addedSamples.count + page.deletedObjects.count < 20 { break }
            }
            syncStatus = count == 0 ? "No new readable workouts. Check Health access if workouts are missing." : "Imported \(count) new workouts."
        } catch is CancellationError {
            syncStatus = "Paused. Import will resume from the last saved page."
        } catch {
            syncStatus = "Sync paused. Unlock your iPhone and check Health access to resume."
        }
        await refresh()
    }

    // Resume only provider-issued upload IDs. File submissions always require a tap.
    private func resumeUploads(_ library: Library) async {
        do {
            let account = StravaAccount.Configuration.current.map { StravaAccount(config: $0) }
            let session = try account?.existing()
            let pending = try await library.pendingStrava(account: session?.account)
            awaitingStrava = !pending.isEmpty
            guard let session, !pending.isEmpty, session.expires_at > Date().timeIntervalSince1970 + 60 else { return }
            let api = StravaAPI()
            for receipt in pending.prefix(5) {
                try Task.checkCancellation()
                let updated = try await api.reconcile(library: library, receipt: receipt,
                                                      accessToken: session.access_token, start: nil)
                if updated.retryAfter != nil { break }
                try await Task.sleep(for: .seconds(1))
            }
            awaitingStrava = try await !library.pendingStrava(account: session.account).isEmpty
        } catch {
            syncStatus = "Upload status is pending. Check Strava in the workout’s export screen."
        }
    }

    func receiveSharedFiles() async {
        guard !receiving, let group = Bundle.main.object(forInfoDictionaryKey: "InboxGroup") as? String,
              let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group),
              let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        receiving = true
        defer { receiving = false }
        for folder in folders where folder.lastPathComponent.hasPrefix("Ready-") {
            guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil),
                  files.count == 1, let file = files.first else { continue }
            await importURLs([file], inbox: true)
        }
    }
}

struct SyncView: View {
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var sport: Sport?
    @State private var routes = false
    @State private var heart = false
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let rule = model.rule {
                        Text("Importing \(rule.sport?.rawValue.lowercased() ?? "all") workouts starting \(rule.since.formatted()).")
                        LabeledContent("Routes", value: rule.routes ? "Included" : "Off")
                        LabeledContent("Heart rate", value: rule.heart ? "Included" : "Off")
                        Button("Check for new workouts") { Task { await model.resumeSync() } }.disabled(model.syncing)
                        Button("Stop automatic import", role: .destructive) { save(enable: false) }
                    } else {
                        Picker("Sport", selection: $sport) {
                            Text("All sports").tag(Sport?.none)
                            ForEach(Sport.allCases) { Text($0.rawValue).tag(Optional($0)) }
                        }
                        Toggle("Workout routes", isOn: $routes)
                        Toggle("Heart rate", isOn: $heart)
                        Button("Authorize and import future workouts") { save(enable: true) }
                    }
                } header: {
                    Text("Apple Health → Library")
                } footer: {
                    Text("Pacefolio saves local copies of new authorized workouts when you open the app and when iOS allows background refresh. Deleting a Health workout or stopping sync keeps copies already imported. Uploads to Strava require separate confirmation.")
                }
                if model.syncing || saving { ProgressView() }
                if let status = model.syncStatus { Text(status).font(.subheadline) }
            }
            .disabled(saving)
            .navigationTitle("Sync rules")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func save(enable: Bool) {
        guard let library = model.library else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                if enable { try await HealthAccess().requestRead(routes: routes, heart: heart) }
                let rule = enable ? HealthRule(sport: sport, routes: routes, heart: heart) : nil
                try await library.setHealthRule(rule)
                model.rule = rule
                model.syncStatus = nil
                model.scheduleSync()
                if enable { await model.resumeSync() }
            } catch { model.syncStatus = "Could not update sync. Check permissions and available storage." }
        }
    }
}
