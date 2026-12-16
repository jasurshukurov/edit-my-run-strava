import HealthKit
import PaceCore
import SwiftUI

enum ConnectionAction { case health, sync, files }

struct ConnectionsView: View {
    let open: (ConnectionAction) -> Void
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var account: StravaAccount?
    @State private var athlete: Int64?
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { AutomaticExportView() } label: {
                        Label("Automatic export", systemImage: "arrow.up.forward.app")
                    }.accessibilityIdentifier("automation.settings")
                    if !model.outbox.isEmpty {
                        Text("\(model.outbox.count) pending or awaiting review").font(.footnote)
                    }
                }
                Section {
                    if HKHealthStore.isHealthDataAvailable() {
                        Button("Import from Apple Health", systemImage: "heart.text.square") { choose(.health) }
                        Button(model.rule == nil ? "Set up Health sync" : "Manage Health sync",
                               systemImage: "arrow.triangle.2.circlepath") { choose(.sync) }
                        Text("To write a workout, open an imported file, saved correction or manual summary and tap Export. Read and write permissions are separate.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else { Text("Health data is unavailable on this device.") }
                } header: { Text("Apple Health") }
                Section("Strava") {
                    if let account {
                        if let athlete {
                            LabeledContent("Connected athlete", value: String(athlete))
                            Button("Disconnect Strava", role: .destructive) { authorize(account, disconnect: true) }
                        } else {
                            Button("Connect Strava", systemImage: "link") { authorize(account, disconnect: false) }
                        }
                        Text("Review each upload in Export. Pacefolio requests write access and activity read access to verify the result, including private activities.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("File upload available").font(.headline)
                        Text("Save a FIT, TCX or timed GPX from Export. Direct sign-in requires a registered Strava app and an OAuth server.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if busy { ProgressView() }
                    if let message { Text(message).font(.footnote) }
                    DestinationLinks.strava
                }.disabled(busy)
                BridgeGuide()
                Section("Garmin Connect") {
                    Button("Import FIT or Garmin ZIP", systemImage: "tray.and.arrow.down") { choose(.files) }
                    Text("For a completed workout, save the file from Export and use Import Data in Garmin Connect on a computer. Direct account import requires Garmin approval.")
                        .font(.footnote).foregroundStyle(.secondary)
                    DestinationLinks.garmin
                }
                Section("TrainingPeaks and other apps") {
                    Text("Open a workout, tap Export and choose Open share sheet. If the app is missing, save to Files and use its file importer.")
                    DestinationLinks.trainingPeaks
                }
            }
            .navigationTitle("Connections")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(busy) } }
            .task {
                guard let config = StravaAccount.Configuration.current else { return }
                let client = StravaAccount(config: config)
                account = client
                do { athlete = try client.existing()?.athlete_id }
                catch { message = "Unable to read the Strava session. Unlock your iPhone and try again." }
            }
        }.interactiveDismissDisabled(busy)
    }

    private func choose(_ action: ConnectionAction) {
        open(action)
        dismiss()
    }

    private func authorize(_ client: StravaAccount, disconnect: Bool) {
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                if disconnect {
                    try await client.disconnect()
                    athlete = nil
                    try await model.library?.clearStravaIDs()
                } else { athlete = try await client.connect().athlete_id }
            } catch let error as WorkoutError { message = error.localizedDescription }
            catch { message = "Strava connection change was cancelled or interrupted. Check your network and try again." }
        }
    }
}

enum DestinationLinks {
    static var strava: some View {
        Link("Open Strava upload page", destination: URL(string: "https://www.strava.com/upload/select")!)
    }
    static var garmin: some View {
        Link("Garmin Connect import instructions", destination: URL(string: "https://support.garmin.com/en-US/?faq=Ht3ZP52Kju075uKvqTqu99")!)
    }
    static var trainingPeaks: some View {
        Link("TrainingPeaks upload instructions", destination: URL(string: "https://help.trainingpeaks.com/hc/en-us/articles/204072994-How-do-I-manually-upload-a-workout-file-into-TrainingPeaks")!)
    }
}
