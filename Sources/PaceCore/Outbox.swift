import Foundation

public enum ExportTarget: String, Codable, CaseIterable, Identifiable {
    case folder = "FIT folder", health = "Apple Health"
    public var id: Self { self }
}

public struct ExportRule: Codable, Equatable {
    public var folder = false
    public var health = false
    public var corrections = true
    public var summaries = true
    public var imports = false
    public var healthImports = false
    public var streams = StreamSelection()
    public var folderBookmark: Data?
    public var folderName: String?
    public init() {}
    public func enabled(_ target: ExportTarget) -> Bool { target == .health ? health : folder }
    public func matches(_ entry: LibraryEntry, target: ExportTarget) -> Bool {
        guard enabled(target), entry.source.demo == nil, entry.current.phoneRecovery?.synthetic != true else { return false }
        if entry.source.format == .health && (target == .health || !healthImports) { return false }
        switch entry.current.kind {
        case .manual: return summaries
        case .original: return imports
        case .correction: return corrections
        }
    }
}

public struct ExportJob: Codable, Identifiable, Equatable {
    public enum State: String, Codable {
        case pending, review, failed, done, cancelled
    }
    public let workout: UUID
    public let revision: UUID
    public let target: ExportTarget
    public let created: Date
    public internal(set) var state: State
    public internal(set) var detail: String
    public var id: String { revision.uuidString + target.rawValue }
    public var filename: String { "Pacefolio-" + revision.uuidString + ".fit" }
}

public enum LocalOutput {
    // Reconcile a previous write even if the process died before updating SQLite.
    public static func write(_ data: Data, filename: String, directory: URL) throws {
        guard !filename.isEmpty, !filename.contains("/"), filename.hasSuffix(".fit") else {
            throw WorkoutError.invalid("Invalid export name.")
        }
        let url = directory.appendingPathComponent(filename)
        if FileManager.default.fileExists(atPath: url.path) {
            let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true, info.fileSize == data.count,
                  try Data(contentsOf: url) == data else {
                throw WorkoutError.invalid("Another file already uses this name. Move that file and retry.")
            }
            return
        }
        let staging = directory.appendingPathComponent(".pacefolio-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staging) }
        #if os(iOS)
        try data.write(to: staging, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: staging, options: .withoutOverwriting)
        #endif
        var item = staging
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try item.setResourceValues(flags)
        try FileManager.default.moveItem(at: staging, to: url)
    }
}
