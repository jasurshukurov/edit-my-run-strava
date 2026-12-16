import CryptoKit
import CSQLite
import Foundation
import ZIPFoundation

public enum SourceFormat: String, Codable, CaseIterable {
    case fit, tcx, gpx, health
    public var label: String { self == .health ? "Apple Health" : rawValue.uppercased() }
}

public struct WorkoutSource: Codable, Equatable {
    public var name: String
    public var format: SourceFormat
    public var hash: String?
    public var providerID: String?
    public var containerHash: String?
    public var containerName: String?
    public var demo: String?
}

public struct LibraryEntry: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var source: WorkoutSource
    public var revisions: [Revision]
    public var current: Revision { revisions[revisions.count - 1] }
    public var original: Revision { revisions[0] }
}

public struct LibraryRow: Identifiable, Equatable {
    public let id: UUID
    public let source: WorkoutSource
    public let title: String
    public let sport: Sport
    public let start: Date?
    public let distance: Double?
    public let duration: Double?
    public let kind: RevisionKind
    public let revisionCount: Int
}

public struct ImportResult: Identifiable {
    public enum Status: Equatable { case imported(UUID), duplicate(UUID), failed(String) }
    public let id = UUID()
    public let name: String
    public let status: Status
    public init(name: String, status: Status) {
        self.name = name
        self.status = status
    }
}

public actor Library {
    private final class Connection: @unchecked Sendable {
        let handle: OpaquePointer
        init(_ url: URL) throws {
            var handle: OpaquePointer?
            guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
                    == SQLITE_OK, let handle else {
                sqlite3_close(handle)
                throw WorkoutError.storage
            }
            self.handle = handle
        }
        deinit { sqlite3_close(handle) }
    }

    private let connection: Connection
    private var db: OpaquePointer { connection.handle }
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        connection = try Connection(url)
        let handle = connection.handle
        let schema = """
            PRAGMA busy_timeout = 4000;
            CREATE TABLE IF NOT EXISTS automation (id INTEGER PRIMARY KEY, rule BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS outbox (
                revision TEXT NOT NULL, destination TEXT NOT NULL, workout TEXT NOT NULL,
                status TEXT NOT NULL, job BLOB NOT NULL, digest TEXT,
                PRIMARY KEY(revision, destination)
            );
            CREATE INDEX IF NOT EXISTS outbox_workout ON outbox(workout);
            CREATE INDEX IF NOT EXISTS outbox_digest ON outbox(digest);
            CREATE TABLE IF NOT EXISTS health_sync (id INTEGER PRIMARY KEY, rule BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS originals (hash TEXT PRIMARY KEY, bytes BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS workouts (
                id TEXT PRIMARY KEY, hash TEXT UNIQUE, providerID TEXT UNIQUE, entry BLOB NOT NULL, row BLOB NOT NULL
            );
            CREATE TABLE IF NOT EXISTS strava_transfer (
                revision TEXT NOT NULL, account TEXT NOT NULL, receipt BLOB NOT NULL,
                PRIMARY KEY(revision, account)
            );
            CREATE TABLE IF NOT EXISTS export_history (
                id TEXT PRIMARY KEY, revision TEXT NOT NULL, format TEXT NOT NULL, destination TEXT NOT NULL,
                created REAL NOT NULL
            );
            """
        guard sqlite3_exec(handle, schema, nil, nil, nil) == SQLITE_OK else { throw WorkoutError.storage }
    }

    public static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func query<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw WorkoutError.storage
        }
        defer { sqlite3_finalize(statement) }
        return try body(statement)
    }

    private func bind(_ string: String?, _ statement: OpaquePointer, _ position: Int32) throws {
        let result = string.map { sqlite3_bind_text(statement, position, $0, -1, Self.transient) }
            ?? sqlite3_bind_null(statement, position)
        guard result == SQLITE_OK else { throw WorkoutError.storage }
    }

    private func bind(_ data: Data, _ statement: OpaquePointer, _ position: Int32) throws {
        let result = data.withUnsafeBytes {
            sqlite3_bind_blob(statement, position, $0.baseAddress, Int32($0.count), Self.transient)
        }
        guard result == SQLITE_OK else { throw WorkoutError.storage }
    }

    private func blob(_ statement: OpaquePointer, _ column: Int32 = 0) -> Data {
        guard let pointer = sqlite3_column_blob(statement, column) else { return Data() }
        return Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, column)))
    }

    private func finish(_ statement: OpaquePointer) throws {
        guard sqlite3_step(statement) == SQLITE_DONE else { throw WorkoutError.storage }
    }

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { throw WorkoutError.storage }
        do {
            let result = try body()
            guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw WorkoutError.storage }
            return result
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    private func existing(hash: String?, providerID: String?) throws -> UUID? {
        try query("SELECT id FROM workouts WHERE hash = ? OR providerID = ?") { statement in
            try bind(hash, statement, 1)
            try bind(providerID, statement, 2)
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return nil
            case SQLITE_ROW:
                guard let text = sqlite3_column_text(statement, 0),
                      let id = UUID(uuidString: String(cString: text)) else { throw WorkoutError.storage }
                return id
            default: throw WorkoutError.storage
            }
        }
    }

    public func rows() throws -> [LibraryRow] {
        try query("SELECT row FROM workouts") { statement in
            var rows: [LibraryRow] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_DONE:
                    return rows.sorted { ($0.start ?? .distantPast, $0.title, $0.id.uuidString) >
                        ($1.start ?? .distantPast, $1.title, $1.id.uuidString) }
                case SQLITE_ROW: rows.append(try decoder.decode(LibraryRow.self, from: blob(statement)))
                default: throw WorkoutError.storage
                }
            }
        }
    }

    public func entry(_ id: UUID) throws -> LibraryEntry {
        try query("SELECT entry FROM workouts WHERE id = ?") { statement in
            try bind(id.uuidString, statement, 1)
            guard sqlite3_step(statement) == SQLITE_ROW else { throw WorkoutError.storage }
            return try decoder.decode(LibraryEntry.self, from: blob(statement))
        }
    }

    public func original(hash: String) throws -> Data {
        try query("SELECT bytes FROM originals WHERE hash = ?") { statement in
            try bind(hash, statement, 1)
            guard sqlite3_step(statement) == SQLITE_ROW else { throw WorkoutError.storage }
            return blob(statement)
        }
    }

    public func append(_ revision: Revision, to id: UUID, attachedGPX: Data? = nil) throws -> LibraryEntry {
        try transaction {
            var entry = try entry(id)
            guard let parent = revision.parent, entry.revisions.contains(where: { $0.id == parent }),
                  !entry.revisions.contains(where: { $0.id == revision.id }) else { throw WorkoutError.storage }
            if let attachedGPX {
                let imported = try ReconstructedRoute.importGPX(attachedGPX)
                guard let route = revision.reconstruction, let hash = imported.sourceHash,
                      hash == route.sourceHash, imported.base == route.base else {
                    throw WorkoutError.invalid("The selected GPX does not match the reference route.")
                }
                try retain(attachedGPX, hash: hash)
            }
            if let reconstruction = revision.reconstruction {
                try reconstruction.validate()
                if let hash = reconstruction.sourceHash, attachedGPX == nil { _ = try original(hash: hash) }
            }
            entry.revisions.append(revision)
            try save(entry)
            return entry
        }
    }

    private func save(_ entry: LibraryEntry) throws {
        let revision = entry.current
        let workout = revision.workout
        let row = LibraryRow(id: entry.id, source: entry.source, title: workout.title, sport: workout.sport,
                             start: workout.start, distance: workout.distance, duration: workout.durations[revision.basis],
                             kind: revision.kind, revisionCount: entry.revisions.count)
        let entryBytes = try encoder.encode(entry)
        let rowBytes = try encoder.encode(row)
        try query("""
            INSERT INTO workouts(id, hash, providerID, entry, row) VALUES(?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET entry = excluded.entry, row = excluded.row
            """) { statement in
            try bind(entry.id.uuidString, statement, 1)
            try bind(entry.source.hash, statement, 2)
            try bind(entry.source.providerID, statement, 3)
            try bind(entryBytes, statement, 4)
            try bind(rowBytes, statement, 5)
            try finish(statement)
        }
        try enqueue(entry)
    }

    private func retain(_ bytes: Data, hash: String) throws {
        try query("INSERT OR IGNORE INTO originals VALUES(?, ?)") { statement in
            try bind(hash, statement, 1)
            try bind(bytes, statement, 2)
            try finish(statement)
        }
    }

    public func healthRule() throws -> HealthRule? {
        try query("SELECT rule FROM health_sync WHERE id = 1") { statement in
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return nil
            case SQLITE_ROW: return try decoder.decode(HealthRule.self, from: blob(statement))
            default: throw WorkoutError.storage
            }
        }
    }

    public func setHealthRule(_ rule: HealthRule?) throws {
        guard let rule else {
            try query("DELETE FROM health_sync") { try finish($0) }
            return
        }
        try query("INSERT OR REPLACE INTO health_sync VALUES(1,?)") { statement in
            try bind(try encoder.encode(rule), statement, 1)
            try finish(statement)
        }
    }

    // The anchor only advances after the page has committed. A replay uses source UUIDs.
    public func advanceHealthRule(_ rule: HealthRule, anchor: Data) throws {
        try transaction {
            guard try healthRule() == rule else { throw CancellationError() }
            var newRule = rule
            newRule.anchor = anchor
            try setHealthRule(newRule)
        }
    }

    public func importWorkout(_ workout: Workout, healthID: String) throws -> ImportResult {
        let key = "health:" + healthID
        return try transaction {
            if let id = try existing(hash: nil, providerID: key) {
                return ImportResult(name: workout.title, status: .duplicate(id))
            }
            let source = WorkoutSource(name: "Apple Health", format: .health, providerID: key)
            let entry = LibraryEntry(source: source, revisions: [Revision(workout: workout)])
            try save(entry)
            return ImportResult(name: workout.title, status: .imported(entry.id))
        }
    }

    public func importData(_ data: Data, name: String, demo: Demo.Scenario? = nil) -> [ImportResult] {
        guard data.count <= FIT.maximumBytes else {
            return [ImportResult(name: name, status: .failed("The file exceeds the 32 MB import limit."))]
        }
        if URL(fileURLWithPath: name).pathExtension.lowercased() == "zip" {
            return importZIP(data, name: name)
        }
        let result = importFile(data, name: name, demo: demo)
        // A bundled fixture can already exist via Files. Practice must use synthetic
        // movement evidence and stay out of automatic export even after deduplication.
        if let demo, case .duplicate(let id) = result.status, data == Demo.data(demo) {
            do {
                try transaction {
                    var existing = try entry(id)
                    guard existing.source.demo == nil else { return }
                    existing.source.demo = demo.rawValue
                    try save(existing)
                }
            } catch { return [ImportResult(name: name, status: .failed(error.localizedDescription))] }
        }
        return [result]
    }

    private func importFile(_ data: Data, name: String, demo: Demo.Scenario? = nil,
                            container: (name: String, bytes: Data, hash: String)? = nil) -> ImportResult {
        do {
            let suffix = URL(fileURLWithPath: name).pathExtension.lowercased()
            guard let format = SourceFormat(rawValue: suffix), format != .health else {
                throw WorkoutError.unsupported("Choose a FIT, TCX, GPX or Garmin ZIP file.")
            }
            let hash = Self.hash(data)
            if let id = try existing(hash: hash, providerID: nil) {
                return ImportResult(name: name, status: .duplicate(id))
            }
            var workout = try format == .fit ? FIT(data).workout : WorkoutXML.read(data, format: format)
            if let demo { workout.title = demo.filename.replacingOccurrences(of: ".fit", with: "") }
            let source = WorkoutSource(name: name, format: format, hash: hash,
                                       containerHash: container?.hash, containerName: container?.name, demo: demo?.rawValue)
            let entry = LibraryEntry(source: source, revisions: [Revision(workout: workout)])
            return try transaction {
                if let id = try existing(hash: hash, providerID: nil) {
                    return ImportResult(name: name, status: .duplicate(id))
                }
                try retain(data, hash: hash)
                if let container { try retain(container.bytes, hash: container.hash) }
                try save(entry)
                return ImportResult(name: name, status: .imported(entry.id))
            }
        } catch {
            return ImportResult(name: name, status: .failed(error.localizedDescription))
        }
    }

    private func importZIP(_ bytes: Data, name: String) -> [ImportResult] {
        do {
            let archive = try Archive(data: bytes, accessMode: .read)
            let hash = Self.hash(bytes)
            var results: [ImportResult] = []
            var total: UInt64 = 0
            for (index, entry) in archive.enumerated() {
                guard index < 200 else {
                    results.append(ImportResult(name: name, status: .failed("The archive exceeds 200 entries.")))
                    break
                }
                // ZIP Foundation's in-memory extraction never resolves a filesystem path.
                guard entry.type == .file else { continue }
                let member = URL(fileURLWithPath: entry.path).lastPathComponent
                guard ["fit", "tcx", "gpx"].contains(URL(fileURLWithPath: member).pathExtension.lowercased()) else { continue }
                guard entry.uncompressedSize <= UInt64(FIT.maximumBytes), total <= 64_000_000 - entry.uncompressedSize else {
                    results.append(ImportResult(name: member, status: .failed("The archive expansion limit was reached.")))
                    continue
                }
                var data = Data()
                do {
                    let crc = try archive.extract(entry, bufferSize: 32_768) { chunk in
                        let size = UInt64(chunk.count)
                        guard total <= 64_000_000 - size, UInt64(data.count) + size <= entry.uncompressedSize else {
                            throw WorkoutError.invalid("The archive expanded beyond its declared size.")
                        }
                        total += size
                        data.append(chunk)
                    }
                    guard crc == entry.checksum, data.count == entry.uncompressedSize else {
                        throw WorkoutError.invalid("The archived workout failed its checksum.")
                    }
                    results.append(importFile(data, name: member, container: (name, bytes, hash)))
                } catch {
                    results.append(ImportResult(name: member, status: .failed("Could not extract and verify this workout.")))
                }
            }
            return results.isEmpty ? [ImportResult(name: name, status: .failed("The ZIP contains no supported workout files."))] : results
        } catch {
            return [ImportResult(name: name, status: .failed("The ZIP archive could not be opened."))]
        }
    }

    public func stravaReceipt(revision: UUID, account: String) throws -> UploadReceipt? {
        try query("SELECT receipt FROM strava_transfer WHERE revision = ? AND account = ?") { statement in
            try bind(revision.uuidString, statement, 1)
            try bind(account, statement, 2)
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return nil
            case SQLITE_ROW:
                var receipt = try decoder.decode(UploadReceipt.self, from: blob(statement))
                if receipt.updated < Date().addingTimeInterval(-6 * 86_400) {
                    receipt.uploadID = nil
                    receipt.activityID = nil
                    if receipt.state == .processing { receipt.state = .unknown }
                    // Keep only the local decision to prevent another submission of this revision.
                    try storeStrava(receipt)
                }
                return receipt
            default: throw WorkoutError.storage
            }
        }
    }

    func beginStrava(revision: UUID, account: String) throws -> UploadReceipt? {
        try transaction {
            if let until = try allReceipts().compactMap(\.retryAfter).max(), until > Date() {
                throw WorkoutError.unsupported("Strava’s request limit was reached. Try again after " + until.formatted() + ".")
            }
            if let prior = try stravaReceipt(revision: revision, account: account),
               !(prior.state == .rateLimited && prior.retryAfter.map({ $0 <= Date() }) == true) { return nil }
            let receipt = UploadReceipt(revision: revision, account: account, state: .submitting, updated: Date())
            try storeStrava(receipt)
            return receipt
        }
    }

    func updateStrava(_ receipt: UploadReceipt) throws -> UploadReceipt {
        try transaction {
            if let current = try stravaReceipt(revision: receipt.revision, account: receipt.account) {
                if [.accepted, .duplicate, .rejected].contains(current.state) { return current }
                if current.updated > receipt.updated && receipt.state != .accepted { return current }
            }
            var latest = receipt
            latest.updated = Date()
            try storeStrava(latest)
            return latest
        }
    }

    // Refresh pending status without submitting another file. Expired remote IDs
    // are removed even if the user never visits the workout's export panel again.
    public func pendingStrava(account: String?, now: Date = Date()) throws -> [UploadReceipt] {
        let receipts = try allReceipts()
        let cutoff = now.addingTimeInterval(-6 * 86_400)
        let expired = receipts.filter { $0.updated < cutoff && ($0.activityID != nil || $0.uploadID != nil) }
        if !expired.isEmpty { try removeIdentifiers(expired) }
        return receipts.filter {
            $0.account == account && $0.updated >= cutoff && $0.state == .processing &&
                $0.uploadID != nil && ($0.retryAfter ?? .distantPast) <= now
        }
    }

    public func clearStravaIDs() throws {
        try removeIdentifiers(allReceipts())
    }

    private func allReceipts() throws -> [UploadReceipt] {
        try query("SELECT receipt FROM strava_transfer") { statement in
            var receipts: [UploadReceipt] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_DONE: return receipts
                case SQLITE_ROW: receipts.append(try decoder.decode(UploadReceipt.self, from: blob(statement)))
                default: throw WorkoutError.storage
                }
            }
        }
    }

    private func removeIdentifiers(_ receipts: [UploadReceipt]) throws {
        try transaction {
            for var receipt in receipts {
                receipt.activityID = nil
                receipt.uploadID = nil
                if receipt.state == .processing { receipt.state = .unknown }
                try storeStrava(receipt)
            }
        }
    }

    private func storeStrava(_ receipt: UploadReceipt) throws {
        try query("INSERT OR REPLACE INTO strava_transfer VALUES(?,?,?)") { statement in
            try bind(receipt.revision.uuidString, statement, 1)
            try bind(receipt.account, statement, 2)
            try bind(try encoder.encode(receipt), statement, 3)
            try finish(statement)
        }
    }

    public func recordExport(revision: UUID, format: String, destination: String) throws {
        try query("INSERT INTO export_history VALUES(?,?,?,?,?)") { statement in
            try bind(UUID().uuidString, statement, 1)
            try bind(revision.uuidString, statement, 2)
            try bind(format, statement, 3)
            try bind(destination, statement, 4)
            guard sqlite3_bind_double(statement, 5, Date().timeIntervalSince1970) == SQLITE_OK else {
                throw WorkoutError.storage
            }
            try finish(statement)
        }
    }
}

extension LibraryRow: Codable {}

extension Library {
    public func exportRule() throws -> ExportRule {
        try query("SELECT rule FROM automation WHERE id = 1") { statement in
            switch sqlite3_step(statement) {
            case SQLITE_ROW: return try decoder.decode(ExportRule.self, from: blob(statement))
            case SQLITE_DONE: return ExportRule()
            default: throw WorkoutError.storage
            }
        }
    }

    public func configureExports(_ rule: ExportRule) throws {
        try transaction {
            guard try exportRule() != rule else { return }
            // Pending work never inherits a more permissive rule without a review.
            for var job in try exportJobs(openOnly: true) {
                job.state = rule.enabled(job.target) ? .review : .cancelled
                job.detail = job.state == .review ? "Settings changed. Review the new destination and fields." : "Destination disabled."
                try storeJob(job)
            }
            try query("INSERT OR REPLACE INTO automation VALUES(1,?)") { statement in
                try bind(try encoder.encode(rule), statement, 1)
                try finish(statement)
            }
        }
    }

    private func storeJob(_ job: ExportJob, digest: String? = nil) throws {
        try query("INSERT OR REPLACE INTO outbox(revision,destination,workout,status,job,digest) VALUES(?,?,?,?,?,?)") { statement in
            try bind(job.revision.uuidString, statement, 1)
            try bind(job.target.rawValue, statement, 2)
            try bind(job.workout.uuidString, statement, 3)
            try bind(job.state.rawValue, statement, 4)
            try bind(try encoder.encode(job), statement, 5)
            try bind(digest, statement, 6)
            try finish(statement)
        }
    }

    public func exportJobs(openOnly: Bool = false, workout: UUID? = nil) throws -> [ExportJob] {
        var sql = "SELECT job FROM outbox WHERE 1"
        if openOnly { sql += " AND status IN ('pending','review','failed')" }
        if workout != nil { sql += " AND workout = ?" }
        sql += " ORDER BY rowid DESC"
        return try query(sql) { statement in
            if let workout { try bind(workout.uuidString, statement, 1) }
            var jobs: [ExportJob] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_DONE: return jobs
                case SQLITE_ROW: jobs.append(try decoder.decode(ExportJob.self, from: blob(statement)))
                default: throw WorkoutError.storage
                }
            }
        }
    }

    private func enqueue(_ entry: LibraryEntry) throws {
        let rule = try exportRule()
        let current = entry.current
        let previous = try exportJobs(workout: entry.id)
        for var old in previous where [.pending, .review, .failed].contains(old.state) && old.revision != current.id {
            old.state = .cancelled
            old.detail = "A newer version was saved."
            try storeJob(old)
        }
        let targets = ExportTarget.allCases.filter { rule.matches(entry, target: $0) }
        guard !targets.isEmpty else { return }
        if let hash = entry.source.hash, current.kind == .original {
            let ownCopy = try query("SELECT 1 FROM outbox WHERE digest=? LIMIT 1") { statement in
                try bind(hash, statement, 1)
                return sqlite3_step(statement) == SQLITE_ROW
            }
            if ownCopy { return }
        }
        let w = current.workout
        guard current.kind != .manual || (w.start != nil && w.durations.reported != nil) else { return }
        let nearby = try rows().contains { row in
            guard row.id != entry.id, row.source.demo == nil, row.sport == w.sport,
                  let other = row.start, let start = w.start else { return false }
            return abs(other.timeIntervalSince(start)) < 120
        }
        for target in targets where !previous.contains(where: { $0.target == target && $0.revision == current.id }) {
            var reason = ""
            if current.kind == .manual { reason = "Confirm the actual start, full duration and distance. Summary only." }
            if current.kind == .original && w.start == nil { reason = "Missing start time. Review this recording." }
            if w.editedPositions > 0 { reason = "Confirm your edited GPS positions before sharing." }
            if current.reconstruction != nil { reason = "Reference maps are excluded. Review the workout before sending." }
            if nearby || previous.contains(where: { $0.target == target && $0.state == .done }) {
                reason = "A related workout may already be present. Another copy can double-count activity."
            }
            try storeJob(ExportJob(workout: entry.id, revision: current.id, target: target, created: Date(),
                                   state: reason.isEmpty ? .pending : .review, detail: reason))
        }
    }

    public func setExportState(_ job: ExportJob, state: ExportJob.State, detail: String = "", digest: String? = nil) throws {
        try transaction {
            guard var item = try exportJobs(openOnly: true, workout: job.workout).first(where: { $0.id == job.id }),
                  item == job else { throw CancellationError() }
            if state == .pending {
                guard try exportRule().matches(entry(job.workout), target: job.target) else {
                    throw WorkoutError.unsupported("This version is outside your current export rules.")
                }
            }
            item.state = state
            item.detail = detail
            try storeJob(item, digest: digest)
            if state == .done {
                try recordExport(revision: item.revision, format: item.target == .health ? "HealthKit" : "FIT",
                                 destination: item.target.rawValue)
            }
        }
    }

    public func shortcutRevision(id: UUID? = nil, correctedOnly: Bool = false) throws -> Revision {
        var best: Revision?
        for row in try rows() where row.source.demo == nil {
            for candidate in try entry(row.id).revisions where candidate.phoneRecovery?.synthetic != true {
                if let id {
                    if id == candidate.id { return candidate }
                    continue
                }
                if correctedOnly && candidate.kind == .original { continue }
                if best == nil || candidate.created > (best?.created ?? .distantPast) { best = candidate }
            }
        }
        guard let best else { throw WorkoutError.unsupported("No matching saved workout. Import a real workout or save a correction first.") }
        return best
    }
}
