import Foundation
import PaceCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class LibraryModel: ObservableObject {
    @Published var rows: [LibraryRow] = []
    @Published var results: [ImportResult] = []
    @Published var busy = false
    @Published var message: String?
    let library: Library?
    @Published var rule: HealthRule?
    @Published var syncStatus: String?
    @Published var syncing = false
    @Published var outbox: [ExportJob] = []
    @Published var exporting = false
    @Published var autoRule = ExportRule()
    var moreExports = false
    var receiving = false
    var awaitingStrava = false
    private var queue: [(url: URL, inbox: Bool)] = []

    init() {
        do {
            let folder = URL.applicationSupportDirectory.appending(path: "Pacefolio", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            var localFolder = folder
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try localFolder.setResourceValues(values)
            library = try Library(url: folder.appending(path: "Workouts.sqlite"))
        } catch {
            library = nil
            message = "The workout library could not be opened. Check available device storage and relaunch."
        }
    }

    func refresh() async {
        guard let library else { return }
        do { rows = try await library.rows(); await runOutbox() }
        catch { message = error.localizedDescription }
    }

    func importURLs(_ urls: [URL], inbox: Bool = false) async {
        guard let library else { return }
        queue.append(contentsOf: urls.map { ($0, inbox) })
        guard !busy else { return }
        busy = true
        var imported: [ImportResult] = []
        while !queue.isEmpty {
            let (url, shared) = queue.removeFirst()
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    let secured = url.startAccessingSecurityScopedResource()
                    defer { if secured { url.stopAccessingSecurityScopedResource() } }
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    guard let data = try file.read(upToCount: FIT.maximumBytes + 1), !data.isEmpty else {
                        throw WorkoutError.invalid("This file is empty.")
                    }
                    return data
                }.value
                let batch = await library.importData(data, name: url.lastPathComponent)
                imported += batch
                if shared && !batch.isEmpty {
                    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                }
            } catch {
                imported.append(ImportResult(name: url.lastPathComponent, status: .failed("Could not read this file. Download it in Files and try again.")))
            }
        }
        busy = false
        results += imported
        await refresh()
    }

    func loadDemo(_ scenario: Demo.Scenario) async -> UUID? {
        guard let library else { return nil }
        let result = await library.importData(Demo.data(scenario), name: scenario.filename, demo: scenario).first
        await refresh()
        switch result?.status {
        case let .imported(id), let .duplicate(id): return id
        case let .failed(error): message = error; return nil
        case nil: return nil
        }
    }
}

enum Display {
    static func distance(_ meters: Double?, unit: DistanceUnit) -> String {
        guard let meters else { return "—" }
        return (meters / unit.meters).formatted(.number.precision(.fractionLength(2)))
    }

    static func time(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0, seconds < Double(Int32.max) else { return "—" }
        let value = Int(seconds.rounded())
        let base = String(format: "%d:%02d", value / 60 % 60, value % 60)
        return value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) : base
    }
}
