import Foundation
import PaceCore
import SafariServices
import SwiftUI

/// A human-selected handoff. Only Safari can see the account and the result.
struct WebUpload: View {
    struct Item {
        let revision: Revision
        let data: Data
        let suffix: String
        let example: Bool
        let disclosures: [String]
    }

    let items: [Item]
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @State private var batch = 0
    @State private var code = Self.nextCode()
    @State private var staged: [UploadCopy.Token] = []
    @State private var preparing = false
    @State private var browser = false
    @State private var visited = false
    @State private var issue: String?

    private static func nextCode() -> String { String(UUID().uuidString.prefix(6)) }
    // The lower web limit is supported on both subscription tiers.
    private static let limit = 15
    private var manual: Bool { items.first?.revision.kind == .manual }
    private var groupSize: Int { manual ? 1 : Self.limit }
    private var groupCount: Int { (items.count + groupSize - 1) / groupSize }
    private var group: [Item] { Array(items.dropFirst(batch * groupSize).prefix(groupSize)) }
    private var page: URL {
        URL(string: manual ? "https://www.strava.com/upload/manual" : "https://www.strava.com/upload/select")!
    }

    private var files: [UploadCopy] {
        group.enumerated().map { index, item in
            UploadCopy(name: "Pacefolio-\(code)-\(String(format: "%02d", index + 1)).\(item.suffix)", data: item.data)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if groupCount > 1 {
                        Text("Group \(batch + 1) of \(groupCount) · \(items.count) workouts in total")
                            .font(.headline)
                    }
                    Label(manual ? "Enter the summary by hand" : "Select your files on Strava",
                          systemImage: manual ? "pencil" : "folder")
                        .font(.headline)
                    if manual {
                        Text("Use the details below on Strava. If needed, open the plus menu and choose Add manual entry. No partial recording will be attached.")
                    } else {
                        Text("On Strava, tap Choose Files, then Browse. Look for this group in Files.")
                        Text("On My iPhone → Pacefolio → Uploads")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                        Text("Select files starting with Pacefolio-\(code). Check your account and visibility before saving.")
                    }
                    if group.contains(where: \.example) {
                        Label("This selection includes synthetic workout data.", systemImage: "testtube.2")
                    }
                } header: { Text("Strava website") }

                Section(group.count == 1 ? "1 workout" : "\(group.count) workouts") {
                    ForEach(group.indices, id: \.self) { index in
                        summary(group[index], name: files[index].name)
                    }
                }
                if !manual {
                    Text("Temporary copies can include your route and sensor data. They stay in Files until you finish or advance to the next group. Only choose files you want to share.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    if let issue { Label(issue, systemImage: "exclamationmark.circle") }
                    if preparing {
                        ProgressView("Preparing files")
                    } else {
                        PrimaryButton(title: actionTitle, icon: "safari") { open() }
                            .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
                            .listRowBackground(Color.clear)
                    }
                    if visited {
                        Link("Open in default browser", destination: page)
                        Text("Check the result on Strava before trying again. Strava can detect a duplicate or calculate a different distance. Pacefolio cannot verify website uploads.")
                            .font(.footnote).foregroundStyle(.secondary)
                        if batch + 1 < groupCount {
                            Button("Next group", systemImage: "arrow.right.circle") { advance() }
                        }
                    }
                } footer: {
                    if !manual {
                        Text("If the mobile page does not show the file picker, request the desktop website in Safari or use Save to Files and upload from a computer.")
                    }
                }
            }
            .navigationTitle("Upload on Strava")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if cleanUp() { dismiss() }
                    }.disabled(preparing)
                }
            }
            .fullScreenCover(isPresented: $browser) {
                UploadBrowser(page: page, presented: $browser).ignoresSafeArea()
            }
        }
        .interactiveDismissDisabled(preparing || !staged.isEmpty)
    }

    private var actionTitle: String {
        if manual { return "Open manual entry" }
        return staged.isEmpty ? "Prepare files and open Strava" : "Reopen Strava"
    }

    private func summary(_ item: Item, name: String) -> some View {
        let workout = item.revision.workout
        return VStack(alignment: .leading, spacing: 4) {
            Text(workout.title).font(.headline)
            if !manual { Text(name).font(.caption.monospaced()) }
            if let start = workout.start { Text(start.formatted(date: .abbreviated, time: .standard)) }
            HStack {
                Text(workout.sport.rawValue)
                if let distance = workout.distance { Text("\(Display.distance(distance, unit: unit)) \(unit.rawValue)") }
                if let seconds = workout.durations[item.revision.basis] { Text(Display.time(seconds)) }
            }.foregroundStyle(.secondary)
            if !item.disclosures.isEmpty {
                DisclosureGroup("What’s in this file") {
                    ForEach(Array(item.disclosures.enumerated()), id: \.offset) { _, info in
                        Text(info).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }.font(.subheadline).textSelection(.enabled)
    }

    private func open() {
        guard !preparing else { return }
        issue = nil
        if manual || !staged.isEmpty {
            visited = true
            browser = true
            return
        }
        let copies = files
        let selected = group
        preparing = true
        Task {
            defer { preparing = false }
            do {
                staged = try await Task.detached(priority: .userInitiated) {
                    try UploadCopy.prepare(copies)
                }.value
                if let library = model.library {
                    for item in selected {
                        do {
                            try await library.recordExport(revision: item.revision.id, format: item.suffix.uppercased(),
                                                           destination: "Local copies for Strava website")
                        } catch { issue = "Copies are ready. Export history could not be updated." }
                    }
                }
                visited = true
                browser = true
            } catch {
                code = Self.nextCode()
                issue = "Could not prepare temporary copies. Check iPhone storage or use Save to Files."
            }
        }
    }

    private func cleanUp() -> Bool {
        do {
            for file in staged { try file.removeIfUnchanged() }
            staged = []
            return true
        } catch {
            // Avoid trapping the user if Files access has been interrupted.
            staged = []
            issue = "Some copies remain in Files. Remove them from Pacefolio → Uploads when finished."
            return false
        }
    }

    private func advance() {
        guard cleanUp() else { return }
        batch += 1
        code = Self.nextCode()
        issue = nil
        visited = false
    }
}

/// Never use workout titles or imported file names as paths in the Files-visible folder.
private struct UploadCopy: Sendable {
    let name: String
    let data: Data

    // Files can move or replace a staged copy while Safari is open. Do not
    // delete a different item subsequently placed at the same path.
    struct Token: Sendable, Equatable {
        let url: URL
        let inode: UInt64
        let modified: Date

        init(_ url: URL) throws {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let number = attributes[.systemFileNumber] as? NSNumber,
                  let date = attributes[.modificationDate] as? Date else { throw WorkoutError.storage }
            self.url = url
            self.inode = number.uint64Value
            self.modified = date
        }

        func removeIfUnchanged() throws {
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            guard try Token(url) == self else { throw WorkoutError.storage }
            try FileManager.default.removeItem(at: url)
        }
    }

    static func prepare(_ copies: [UploadCopy]) throws -> [Token] {
        let manager = FileManager.default
        let documents = URL.documentsDirectory
        var folder = documents.appending(path: "Uploads", directoryHint: .isDirectory)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                    attributes: [.protectionKey: FileProtectionType.complete])
        guard folder.resolvingSymlinksInPath().deletingLastPathComponent().path == documents.resolvingSymlinksInPath().path,
              try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw WorkoutError.storage
        }
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try folder.setResourceValues(options)
        var staged: [Token] = []
        do {
            for copy in copies {
                let url = folder.appending(path: copy.name)
                try copy.data.write(to: url, options: [.withoutOverwriting, .completeFileProtection])
                staged.append(try Token(url))
            }
            return staged
        } catch {
            for file in staged { try? file.removeIfUnchanged() }
            throw error
        }
    }
}

private struct UploadBrowser: UIViewControllerRepresentable {
    let page: URL
    @Binding var presented: Bool

    func makeCoordinator() -> Coordinator { Coordinator(presented: $presented) }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: page)
        controller.delegate = context.coordinator
        controller.dismissButtonStyle = .done
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}

    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let presented: Binding<Bool>
        init(presented: Binding<Bool>) { self.presented = presented }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
            presented.wrappedValue = false
        }
    }
}
