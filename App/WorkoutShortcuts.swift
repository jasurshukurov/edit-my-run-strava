import AppIntents
import Foundation
import PaceCore
import UniformTypeIdentifiers

private struct ShortcutContext {
    let library: Library
    let rule: ExportRule

    init() async throws {
        guard let store = await LibraryModel().library else { throw WorkoutError.storage }
        library = store
        rule = try await store.exportRule()
    }

    func workout(_ identifier: String?) async throws -> Revision {
        let key = identifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let id = UUID(uuidString: key)
        guard key.isEmpty || id != nil else { throw WorkoutError.invalid("Choose a Pacefolio workout ID.") }
        return try await library.shortcutRevision(id: id)
    }
}

private extension AppIntent {
    func confirm(_ dialog: IntentDialog) async throws {
        if #available(iOS 18, *) { try await requestConfirmation(dialog: dialog) }
        else { try await requestConfirmation(result: .result(dialog: dialog)) }
    }
}

struct LatestCorrectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Latest Corrected Workout"
    static let description = IntentDescription("Returns the ID of your last saved correction or manual summary. Pass it to a Pacefolio export action.")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let context = try await ShortcutContext()
        let value = try await context.library.shortcutRevision(correctedOnly: true)
        return .result(value: value.id.uuidString)
    }
}

struct WorkoutFileIntent: AppIntent {
    static let title: LocalizedStringResource = "Export Workout as FIT"
    static let description = IntentDescription("Returns a filtered FIT file. Uses Automatic export sensor settings and the most recently saved workout if no ID is provided.")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    @Parameter(title: "Workout ID") var workoutID: String?
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let context = try await ShortcutContext()
        let version = try await context.workout(workoutID)
        let data = try FilteredFIT.make(version, streams: context.rule.streams).data
        try await confirm("Share a filtered FIT for \(version.workout.title) with this shortcut?")
        return .result(value: IntentFile(data: data, filename: "Pacefolio-\(version.id.uuidString).fit", type: .data))
    }
}

struct WorkoutFolderIntent: AppIntent {
    static let title: LocalizedStringResource = "Save Workout to Folder"
    static let description = IntentDescription("Saves a filtered FIT using your Automatic export folder and sensor settings. Leave the ID blank for the last saved workout.")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    @Parameter(title: "Workout ID") var workoutID: String?
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let context = try await ShortcutContext()
        let version = try await context.workout(workoutID)
        let filename = "Pacefolio-\(version.id.uuidString).fit"
        let folder = context.rule.folderName ?? "Outbox"
        let data = try FilteredFIT.make(version, streams: context.rule.streams).data
        try await confirm("Save \(version.workout.title) to \(folder)? Apps watching the folder may upload the file.")
        try ExportFolder.save(data, filename: filename, rule: context.rule)
        try await context.library.recordExport(revision: version.id, format: "FIT", destination: "Shortcuts folder")
        return .result(value: filename)
    }
}

struct WorkoutHealthIntent: AppIntent {
    static let title: LocalizedStringResource = "Save Workout to Health"
    static let description = IntentDescription("Review a workout before writing a Health copy. Uses your route and heart rate choices in Automatic export.")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    static var openAppWhenRun: Bool { true }
    @Parameter(title: "Workout ID") var workoutID: String?
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let context = try await ShortcutContext()
        let version = try await context.workout(workoutID)
        guard version.kind != .original else { throw WorkoutError.unsupported("Choose a saved correction or manual summary to avoid copying an original Health workout.") }
        let options = context.rule.streams
        let fields = (options.gps ? " GPS if available." : "") + (options.heart ? " Heart rate if available." : "")
        try await confirm("Save \(version.workout.title) as a separate workout in Apple Health?\(fields)")
        let message = try await HealthAccess().write(version, heart: options.heart, includeRoute: options.gps)
        return .result(value: message)
    }
}

struct PendingExportsIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Pending Exports"
    static let description = IntentDescription("Returns a list of workout IDs with pending, failed or unconfirmed exports.")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let context = try await ShortcutContext()
        let jobs = try await context.library.exportJobs(openOnly: true)
        var seen = Set<UUID>()
        return .result(value: jobs.compactMap { seen.insert($0.revision).inserted ? $0.revision.uuidString : nil })
    }
}
