import Foundation
import PaceCore
import SwiftUI
import UniformTypeIdentifiers

enum ExportFolder {
    static func check(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isUbiquitousItemKey, .isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true,
              values.isUbiquitousItem != true, !url.path.contains("/Mobile Documents/"),
              !url.path.contains("com~apple~CloudDocs") else {
            throw WorkoutError.unsupported("Choose a local folder in On My iPhone. Automatic health exports cannot use iCloud.")
        }
    }

    static func prepareOutbox() throws -> URL {
        var folder = URL.documentsDirectory.appending(path: "Outbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        try check(folder)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        return folder
    }

    static func save(_ bytes: Data, filename: String, rule: ExportRule) throws {
        let folder: URL
        if let bookmark = rule.folderBookmark {
            var stale = false
            folder = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
            guard !stale else { throw WorkoutError.unsupported("Select the export folder again in Automatic export.") }
        } else {
            folder = try prepareOutbox()
        }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        try check(folder)
        var coordination: NSError?
        var failure: Error?
        NSFileCoordinator().coordinate(writingItemAt: folder, options: .forMerging, error: &coordination) { destination in
            do {
                try check(destination)
                try LocalOutput.write(bytes, filename: filename, directory: destination)
            } catch { failure = error }
        }
        if let coordination { throw coordination }
        if let failure { throw failure }
    }
}

extension LibraryModel {
    func runOutbox() async {
        guard let library else { return }
        guard !exporting else { moreExports = true; return }
        exporting = true
        defer { exporting = false }
        do {
            repeat {
                moreExports = false
                autoRule = try await library.exportRule()
                outbox = try await library.exportJobs(openOnly: true)
                for job in outbox where job.state == .pending {
                    try Task.checkCancellation()
                    do {
                        let rule = autoRule
                        let entry = try await library.entry(job.workout)
                        guard entry.current.id == job.revision, rule.matches(entry, target: job.target),
                              try await library.exportRule() == rule else { continue }
                        let current = entry.current
                        var detail: String
                        var digest: String?
                        switch job.target {
                        case .folder:
                            let file = try await Task.detached(priority: .utility) {
                                try FilteredFIT.make(current, streams: rule.streams).data
                            }.value
                            try Task.checkCancellation()
                            guard try await library.exportJobs(openOnly: true, workout: job.workout).contains(job) else { continue }
                            digest = try await Task.detached(priority: .utility) {
                                try ExportFolder.save(file, filename: job.filename, rule: rule)
                                return Library.hash(file)
                            }.value
                            detail = "Saved to \(rule.folderName ?? "Outbox"). Delivery to other apps is unverified."
                        case .health:
                            detail = try await HealthAccess().write(current, heart: rule.streams.heart,
                                                                   includeRoute: rule.streams.gps, prompt: false)
                        }
                        try await library.setExportState(job, state: .done, detail: detail, digest: digest)
                    } catch is CancellationError {
                        try Task.checkCancellation()
                    } catch {
                        let reason = (error as? WorkoutError)?.localizedDescription ??
                            (job.target == .folder ? "Check local storage and select the folder again." : "Check Apple Health permissions and unlock your phone.")
                        try? await library.setExportState(job, state: .failed, detail: reason)
                    }
                }
                outbox = try await library.exportJobs(openOnly: true)
            } while moreExports && !Task.isCancelled
        } catch is CancellationError { scheduleSync() }
        catch { message = "Could not refresh the export queue. Reopen Pacefolio to resume." }
    }
}

struct AutomaticExportView: View {
    @EnvironmentObject private var model: LibraryModel
    @State private var draft = ExportRule()
    @State private var choosing = false
    @State private var saving = false
    @State private var loaded = false
    @State private var status: String?
    @State private var review: ExportJob?
    @State private var recent: [ExportJob] = []

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $draft.folder) { Label("Automatic FIT export", systemImage: "folder") }
                    .accessibilityIdentifier("automation.folder")
                if draft.folder {
                    Button { choosing = true } label: {
                        LabeledContent("Choose folder", value: draft.folderName ?? "Outbox")
                    }
                    if draft.folderBookmark != nil {
                        Button("Use local Outbox") { draft.folderBookmark = nil; draft.folderName = nil }
                    } else {
                        Text("On My iPhone → Pacefolio → Outbox").font(.footnote)
                    }
                }
                Toggle(isOn: $draft.health) { Label("Apple Health", systemImage: "heart") }
            } header: { Text("Destinations") } footer: {
                Text("Only future saves trigger these rules. Choose a private local folder. Any app you let watch that folder can read the files. Health copies can affect totals. Enable one downstream sync path to avoid duplicates.")
            }

            if draft.health || draft.folder {
                Section {
                    Toggle("Corrected workouts", isOn: $draft.corrections)
                    Toggle("New file imports", isOn: $draft.imports)
                    Toggle("Manual and recovered summaries", isOn: $draft.summaries)
                    if draft.folder {
                        Toggle("Allow Health sources in FIT folder", isOn: $draft.healthImports)
                    }
                } header: { Text("When to export") } footer: {
                    Text("Health imports never automatically return to Health. Timed manual summaries, map edits and possible repeats wait for review. Demos and incomplete summaries stay local.")
                }
            }
            Section {
                Toggle("GPS and elevation", isOn: $draft.streams.gps)
                Toggle("Heart rate", isOn: $draft.streams.heart)
                Toggle("Cadence · FIT", isOn: $draft.streams.cadence)
                Toggle("Power · FIT", isOn: $draft.streams.power)
            } header: { Text("Optional data · automation and Shortcuts") } footer: {
                Text(FilteredFIT.losses + " Health writes include the summary, available timer events and selected heart rate and route. Shortcuts use these options too.")
            }
            Section {
                if let status { Text(status).font(.footnote) }
            }
            Section("Outbox") {
                if model.exporting { ProgressView("Exporting") }
                if model.outbox.isEmpty { Text("No pending exports").foregroundStyle(.secondary) }
                ForEach(model.outbox) { job in
                    Button { review = job } label: { row(job) }
                        .disabled(model.exporting || model.autoRule != draft)
                }
                if model.autoRule != draft && !model.outbox.isEmpty { Text("Save your settings before reviewing queued workouts.") }
            }
            if !recent.isEmpty {
                Section("Recent transfers") { ForEach(recent) { row($0) } }
            }
            Section("Apple Shortcuts") {
                Text("In Shortcuts, search for Pacefolio. Pass a workout ID from Get Latest Corrected Workout to Export Workout as FIT, Save Workout to Folder or Save Workout to Health. Leave it blank for the most recently saved version. Get Pending Exports lists open jobs.")
                    .font(.footnote)
            }
        }
        .navigationTitle("Automatic export").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if loaded && draft != model.autoRule {
                PrimaryButton(title: saving ? "Saving…" : "Save settings", icon: "checkmark") { save() }
                    .disabled(saving || model.exporting).padding(16).background(.regularMaterial)
            }
        }
        .task {
            await model.runOutbox()
            draft = model.autoRule
            loaded = true
            await history()
        }
        .onChange(of: model.exporting) { _, running in if !running { Task { await history() } } }
        .sheet(item: $review) { ExportReview(job: $0) }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            do {
                let url = try result.get()
                let granted = url.startAccessingSecurityScopedResource()
                defer { if granted { url.stopAccessingSecurityScopedResource() } }
                try ExportFolder.check(url)
                draft.folderBookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
                draft.folderName = url.lastPathComponent
            } catch { status = "Choose a local folder under On My iPhone, or use Outbox." }
        }
    }

    private func history() async {
        guard let jobs = try? await model.library?.exportJobs() else { return }
        recent = Array(jobs.filter { $0.state == .done }.prefix(8))
    }
    private func row(_ job: ExportJob) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let title = model.rows.first(where: { $0.id == job.workout })?.title ?? "Workout"
            Text(title).font(.headline)
            Text("\(job.target.rawValue) · \(job.state.rawValue.capitalized) · \(job.created.formatted())").font(.caption)
            if !job.detail.isEmpty { Text(job.detail).font(.caption).foregroundStyle(.secondary) }
        }
    }
    private func save() {
        saving = true
        let selected = draft
        Task {
            defer { saving = false }
            do {
                guard let library = model.library else { throw WorkoutError.storage }
                if selected.folder && selected.folderBookmark == nil { _ = try ExportFolder.prepareOutbox() }
                if selected.health { try await HealthAccess().requestAutomaticWrites(selected.streams) }
                try await library.configureExports(selected)
                model.autoRule = selected
                await model.runOutbox()
                status = "Settings saved."
            } catch { status = (error as? WorkoutError)?.localizedDescription ?? "Unable to save. Review Health access and try again." }
        }
    }
}

struct ExportReview: View {
    let job: ExportJob
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @State private var version: Revision?
    @State private var busy = false
    @State private var errorMessage: String?
    var body: some View {
        NavigationStack {
            Form {
                Section("One workout · " + job.target.rawValue) {
                    if let version {
                        let w = version.workout
                        Text(w.title).font(.headline)
                        if let start = w.start { Text(start.formatted()) }
                        LabeledContent("Distance", value: Display.distance(w.distance, unit: unit) + " " + unit.rawValue)
                        LabeledContent("Duration", value: Display.time(w.durations.reported ?? w.durations.elapsed))
                        if version.phoneRecovery != nil { Text("Distance estimated from phone history. Confirm it matches the actual workout.") }
                        if w.editedPositions > 0 { Text(FIT.positionWarning) }
                    }
                    Text(job.detail).foregroundStyle(.secondary)
                    if job.target == .folder { Text(model.autoRule.folderName ?? "On My iPhone → Pacefolio → Outbox") }
                    let streams = model.autoRule.streams
                    let fields = [streams.gps ? "GPS" : nil, streams.heart ? "Heart rate" : nil,
                        streams.cadence && job.target == .folder ? "Cadence" : nil,
                        streams.power && job.target == .folder ? "Power" : nil].compactMap { $0 }.joined(separator: ", ")
                    Text(fields.isEmpty ? "No optional sensors selected." : "Optional fields · " + fields).font(.footnote)
                }
                Button("Confirm export") { set(.pending) }.disabled(version == nil || busy)
                Button("Skip this copy", role: .destructive) { set(.cancelled) }.disabled(busy)
                if let errorMessage { Text(errorMessage) }
            }.navigationTitle("Review export").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Close") { dismiss() } }
            .task { version = try? await model.library?.entry(job.workout).revisions.first { $0.id == job.revision } }
        }
    }
    private func set(_ state: ExportJob.State) {
        busy = true
        Task {
            defer { busy = false }
            do {
                guard let library = model.library else { throw WorkoutError.storage }
                try await library.setExportState(job, state: state)
                await model.runOutbox()
                dismiss()
            } catch { errorMessage = "Check your rules and reopen the queue. This item may have changed." }
        }
    }
}
