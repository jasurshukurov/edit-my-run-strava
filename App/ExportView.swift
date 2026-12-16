import PaceCore
import SwiftUI
import UIKit

struct ExportView: View {
    let ids: [UUID]
    var revisionID: UUID?
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [LibraryEntry] = []
    @State private var format: ExportFormat = .original
    @State private var prepared: [Prepared] = []
    @State private var issue: String?
    @State private var working = true
    @State private var active: Delivery?
    @State private var status: String?
    @State private var strava = false
    @State private var web = false
    @State private var streams = StreamSelection.all
    @State private var preparedFor: Request?
    @State private var healthCopy: Revision?
    @State private var verified = false

    private struct Request: Equatable {
        let format: ExportFormat
        let streams: StreamSelection
    }

    private var request: Request { Request(format: format, streams: streams) }
    private var ready: Bool {
        !working && preparedFor == request && issue == nil && !prepared.isEmpty && prepared.count == selectedEntries.count
    }

    private struct Prepared {
        let title: String
        let name: String
        let revision: UUID
        let artifact: ExportArtifact
    }

    private struct Delivery: Identifiable {
        let id = UUID()
        let folder: URL
        let files: [URL]
        let destination: Destination
    }

    private enum Destination: String {
        case files = "Files", share = "iOS share sheet"
    }

    private var selectedEntries: [(LibraryEntry, Revision)] {
        entries.map { entry in
            (entry, entry.revisions.first { $0.id == revisionID } ?? entry.current)
        }
    }

    private var formats: [ExportFormat] {
        guard !entries.isEmpty else { return [.original] }
        return ExportFormat.allCases.filter { candidate in
            switch candidate {
            case .routeGPX: selectedEntries.allSatisfy { $0.1.reconstruction != nil }
            case .sourceGPX: selectedEntries.allSatisfy { $0.1.reconstruction?.sourceHash != nil }
            case .original: selectedEntries.allSatisfy { $0.0.source.hash != nil }
            case .archive: selectedEntries.allSatisfy { $0.0.source.containerHash != nil }
            case .fit: selectedEntries.allSatisfy { $0.0.source.format == .fit && $0.1.edit != nil && $0.1.timelineEdit == nil }
            default: true
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Workouts") {
                    LabeledContent("Selection", value: "\(ids.count) \(ids.count == 1 ? "workout" : "workouts")")
                    ForEach(selectedEntries, id: \.0.id) { _, revision in
                        Text(revision.workout.title)
                    }
                }
                if !entries.isEmpty {
                    Section {
                        Picker("Format", selection: $format) {
                            ForEach(formats) { Text($0.rawValue).tag($0) }
                        }.accessibilityIdentifier("export.format")
                        if format == .filteredFIT {
                            Toggle("GPS and elevation", isOn: $streams.gps)
                            Toggle("Heart rate", isOn: $streams.heart)
                            Toggle("Cadence", isOn: $streams.cadence)
                            Toggle("Power", isOn: $streams.power)
                            Text("Only available samples are included. These switches affect this file only. Health uses its own settings.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } header: {
                        TipHeading("File format", "Choose Edited FIT for a corrected Garmin recording when available. Filtered FIT lets you choose sensors. GPX is mainly for routes. JSON keeps a local summary even without a duration. Original file and Original ZIP skip your edits.")
                    }
                }
                Section("Preview") {
                    if selectedEntries.contains(where: { $0.1.reconstruction != nil }) {
                        Text(format == .json ? "Includes the reconstructed map separately from sensor data." :
                                format == .routeGPX ? "An untimed route for viewing. Strava and Health activity transfers exclude this map." :
                                "Your reconstructed map is excluded. Choose Reconstructed GPX for a route or JSON for the workout with its map.")
                            .font(.subheadline)
                    }
                    if working { ProgressView("Validating files") }
                    if let issue { Label(issue, systemImage: "exclamationmark.circle") }
                    if verified && ready {
                        Label("FIT validation passed", systemImage: "checkmark.seal")
                    }
                    let descriptions = prepared.flatMap { item in
                        item.artifact.disclosures.map { description in
                            prepared.count > 1 ? "\(item.title) · \(description)" : description
                        }
                    }
                    ForEach(Array(descriptions.enumerated()), id: \.offset) { _, description in
                        Text(description).font(.subheadline)
                    }
                }
                if !entries.isEmpty { destinations }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    PrimaryButton(title: ids.count == 1 ? "Save file to Files" : "Save files to Files", icon: "folder") { deliver(.files) }
                    Button("Open share sheet", systemImage: "square.and.arrow.up") { deliver(.share) }
                        .padding(.vertical, 5)
                    if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
                }
                .disabled(!ready)
                .padding(.horizontal, 20).padding(.vertical, 10).background(.regularMaterial)
            }
            .navigationTitle("Export workouts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    if !entries.isEmpty, manualOnly || ready, stravaIssue == nil {
                        Button("Strava") { web = true }
                            .accessibilityIdentifier("export.strava.quick")
                            .accessibilityHint("Review a manual upload on the Strava website.")
                    }
                }
            }
            .task {
                do {
                    guard let library = model.library else { throw WorkoutError.storage }
                    var loaded: [LibraryEntry] = []
                    for id in ids { loaded.append(try await library.entry(id)) }
                    entries = loaded
                    format = formats.contains(.routeGPX) ? .routeGPX : formats.contains(.fit) ? .fit : formats.contains(.original) &&
                        selectedEntries.allSatisfy({ $0.1.kind == .original }) ? .original : .json
                } catch {
                    working = false
                    issue = error.localizedDescription
                }
            }
            .task(id: entries.isEmpty ? nil : request) { if !entries.isEmpty { await prepare() } }
            .sheet(isPresented: $web) { WebUpload(items: webItems) }
            .sheet(item: $active, onDismiss: { }) { delivery in
                ExportController(files: delivery.files, saveToFiles: delivery.destination == .files) { completed in
                    if completed {
                        status = delivery.destination == .files ? "Saved to Files." : "Share completed."
                        let records = prepared.map(\.revision)
                        let chosenFormat = format
                        Task {
                            if let library = model.library {
                                for revision in records {
                                    do { try await library.recordExport(revision: revision, format: chosenFormat.rawValue, destination: delivery.destination.rawValue) }
                                    catch { status = "Export completed. The local history could not be updated." }
                                }
                            }
                        }
                    }
                    try? FileManager.default.removeItem(at: delivery.folder)
                    active = nil
                }.interactiveDismissDisabled()
            }
        }
    }

    @ViewBuilder
    private var destinations: some View {
        if selectedEntries.count == 1, let revision = selectedEntries.first?.1,
           revision.kind != .original || entries.first?.source.format != .health {
            Section("Apple Health") {
                if revision.kind == .manual && (revision.workout.start == nil || revision.workout.durations.reported == nil) {
                    Text("Enter the full duration and actual start time before saving to Health.")
                } else {
                    Button("Review Apple Health copy", systemImage: "heart.text.square") { healthCopy = revision }
                    Text("Uses the saved workout version above, independent of the file format.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.sheet(item: $healthCopy) { HealthWriteView(revision: $0) }
        }
        stravaSection
        DisclosureGroup("Garmin Connect and other apps") {
            Text("For Garmin Connect, save an activity FIT, TCX or GPX to Files and use Import Data on a computer. JSON, CSV and ZIP are for local use.")
            DestinationLinks.garmin
            Text("For TrainingPeaks, upload the activity file to your calendar. For other compatible apps, use Open share sheet.")
            DestinationLinks.trainingPeaks
        }.font(.subheadline)
    }

    private var manualOnly: Bool { selectedEntries.allSatisfy { $0.1.kind == .manual } }

    private var webItems: [WebUpload.Item] {
        if manualOnly {
            return selectedEntries.map { entry, revision in
                WebUpload.Item(revision: revision, data: Data(), suffix: "", example: entry.source.demo != nil, disclosures: [])
            }
        }
        guard ready else { return [] }
        return zip(selectedEntries, prepared).compactMap { pair, file in
            let (entry, revision) = pair
            guard file.revision == revision.id else { return nil }
            let suffix = format == .original ? entry.source.format.rawValue : format.suffix
            return WebUpload.Item(revision: revision, data: file.artifact.data, suffix: suffix,
                                  example: entry.source.demo != nil, disclosures: file.artifact.disclosures)
        }
    }

    private var stravaIssue: String? {
        if format == .routeGPX || format == .sourceGPX {
            return "A reference map can’t be posted as a timed activity. Choose JSON for manual entry or an activity format for recorded data."
        }
        if manualOnly {
            return selectedEntries.contains { $0.1.workout.start == nil || $0.1.workout.durations.reported == nil }
                ? "Enter the actual start and full duration before posting a manual summary." : nil
        }
        if selectedEntries.contains(where: { $0.1.kind == .manual }) {
            return "Select manual summaries separately. They have no recorded track to upload."
        }
        guard [.original, .fit, .filteredFIT, .tcx, .gpx].contains(format) else {
            return "Choose a FIT, TCX or timed GPX for Strava."
        }
        if format == .original && selectedEntries.contains(where: { $0.1.kind != .original }) {
            return "The original file excludes corrections. Choose an edited or filtered FIT, TCX or timed GPX to send the selected version."
        }
        if prepared.contains(where: { $0.artifact.data.count > 25_000_000 }) {
            return "A file exceeds Strava’s 25 MB limit. Try filtered FIT or a smaller selection."
        }
        for (entry, revision) in selectedEntries {
            let isGPX = format == .gpx || (format == .original && entry.source.format == .gpx)
            let points = revision.workout.samples.lazy.filter { !isGPX || ($0.latitude != nil && $0.longitude != nil) }
            if !points.contains(where: { $0.time != nil }) || (isGPX && points.contains(where: { $0.time == nil })) {
                return "Strava requires a timed recording. Check missing timestamps before uploading."
            }
        }
        return nil
    }

    private var stravaSection: some View {
        Section("Strava") {
            if let stravaIssue {
                Text(stravaIssue)
            } else if manualOnly || ready {
                Button(manualOnly ? "Review manual entry" : "Upload on Strava’s website", systemImage: "safari") { web = true }
                    .accessibilityIdentifier("export.strava.web")
                Text(manualOnly
                     ? "Use the full summary. The partial recording stays separate."
                     : "Prepare local copies and choose them on Strava without leaving Pacefolio. You control the upload.")
                    .font(.footnote).foregroundStyle(.secondary)
                if StravaAccount.Configuration.current != nil, let uploadFormat = manualOnly ? "manual" : stravaFormat {
                    Button(manualOnly ? "Review manual Strava post" : "Review direct Strava upload",
                           systemImage: "arrow.up.circle") { strava = true }
                        .sheet(isPresented: $strava) {
                            StravaUploadView(items: webItems.map { StravaUploadItem(revision: $0.revision, data: $0.data) },
                                             format: uploadFormat)
                        }
                }
            }
        }
    }

    private var stravaFormat: String? {
        if format == .fit || format == .filteredFIT { return "fit" }
        if format == .tcx || format == .gpx { return format.suffix }
        if format == .original, let source = selectedEntries.first?.0.source.format,
           source != .health, selectedEntries.allSatisfy({ $0.0.source.format == source && $0.1.kind == .original }) {
            return source.rawValue
        }
        return nil
    }

    private func prepare() async {
        guard let library = model.library, !entries.isEmpty else { return }
        let snapshot = request
        let requested = snapshot.format
        preparedFor = nil
        working = true
        verified = false
        prepared = []
        issue = nil
        status = nil
        do {
            var results: [Prepared] = []
            for (entry, revision) in selectedEntries {
                try Task.checkCancellation()
                let artifact: ExportArtifact
                let sourceName: String
                do {
                    switch requested {
                    case .sourceGPX:
                        guard let hash = revision.reconstruction?.sourceHash else { throw WorkoutError.storage }
                        let data = try await library.original(hash: hash)
                        artifact = ExportArtifact(data: data, disclosures: ["Exact attached file. May include times, locations, metadata and other private data from its original source."])
                        sourceName = "attached-original.gpx"
                    case .routeGPX:
                        artifact = try WorkoutExport.make(.routeGPX, revision: revision)
                        sourceName = safeName(revision.workout.title) + "-reconstructed.gpx"
                    case .original, .archive:
                        let archive = requested == .archive
                        guard let hash = archive ? entry.source.containerHash : entry.source.hash else {
                            throw WorkoutError.unsupported("This workout has no original file for this format.")
                        }
                        sourceName = (archive ? entry.source.containerName : entry.source.name) ?? "workout"
                        let data = try await library.original(hash: hash)
                        artifact = ExportArtifact(data: data, disclosures: [
                            "Includes the byte-for-byte original \(archive ? "archive" : "file"). Library edits are omitted."
                        ])
                    case .fit:
                        guard let hash = entry.source.hash, revision.edit != nil else {
                            throw WorkoutError.unsupported("An edited FIT requires a correction based on a FIT recording.")
                        }
                        let original = try await library.original(hash: hash)
                        artifact = try await Task.detached(priority: .userInitiated) { try FIT(original).editedRevision(revision) }.value
                        sourceName = safeName(revision.workout.title) + "-corrected.fit"
                    case .filteredFIT:
                        artifact = try await Task.detached(priority: .userInitiated) {
                            try FilteredFIT.make(revision, streams: snapshot.streams)
                        }.value
                        sourceName = safeName(revision.workout.title) + "-filtered.fit"
                    default:
                        artifact = try await Task.detached(priority: .userInitiated) {
                            let result = try WorkoutExport.make(requested, revision: revision)
                            guard revision.workout.editedPositions > 0, !result.disclosures.contains(FIT.positionWarning) else { return result }
                            return ExportArtifact(data: result.data, disclosures: [FIT.positionWarning] + result.disclosures)
                        }.value
                        sourceName = safeName(revision.workout.title) + "." + requested.suffix
                    }
                } catch {
                    throw WorkoutError.unsupported("\(revision.workout.title) · \(error.localizedDescription)")
                }
                let filename = URL(fileURLWithPath: sourceName)
                let stem = safeName(filename.deletingPathExtension().lastPathComponent)
                let suffix = safeName(filename.pathExtension)
                let exportedID = requested == .original || requested == .archive ? entry.original.id : revision.id
                results.append(Prepared(title: revision.workout.title, name: stem + "." + suffix, revision: exportedID, artifact: artifact))
            }
            guard !Task.isCancelled, request == snapshot else { return }
            prepared = results
            preparedFor = snapshot
            verified = requested == .fit || requested == .filteredFIT
        } catch {
            guard !Task.isCancelled, request == snapshot else { return }
            issue = error.localizedDescription
        }
        if request == snapshot { working = false }
    }

    private func safeName(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ._-"))
        let value = String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return value.isEmpty ? "workout" : String(value.prefix(100))
    }

    private func deliver(_ destination: Destination) {
        guard ready else { return }
        let folder = FileManager.default.temporaryDirectory.appending(path: "Pacefolio-" + UUID().uuidString, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType.complete])
            var used: Set<String> = []
            var urls: [URL] = []
            for item in prepared {
                let original = URL(fileURLWithPath: item.name)
                let stem = original.deletingPathExtension().lastPathComponent
                let suffix = original.pathExtension.isEmpty ? "" : "." + original.pathExtension
                var name = item.name
                var duplicate = 1
                while !used.insert(name.lowercased()).inserted {
                    duplicate += 1
                    name = "\(stem)-\(duplicate)\(suffix)"
                }
                let url = folder.appending(path: name)
                try item.artifact.data.write(to: url, options: [.atomic, .completeFileProtection])
                urls.append(url)
            }
            active = Delivery(folder: folder, files: urls, destination: destination)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            status = "Could not prepare files for sharing. Check available storage and try again."
        }
    }
}

private struct ExportController: UIViewControllerRepresentable {
    let files: [URL]
    let saveToFiles: Bool
    let result: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(result: result) }

    func makeUIViewController(context: Context) -> UIViewController {
        if saveToFiles {
            let controller = UIDocumentPickerViewController(forExporting: files, asCopy: true)
            controller.delegate = context.coordinator
            return controller
        }
        let controller = UIActivityViewController(activityItems: files, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in result(completed) }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let result: (Bool) -> Void
        init(result: @escaping (Bool) -> Void) { self.result = result }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { result(!urls.isEmpty) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { result(false) }
    }
}
