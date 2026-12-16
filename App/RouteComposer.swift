import MapKit
import SwiftUI
import UniformTypeIdentifiers
import PaceCore

struct RouteComposer: View {
    let entry: LibraryEntry
    let revision: Revision
    let didSave: (LibraryEntry) -> Void
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ReconstructedRoute.drawing()
    @State private var sourceBytes: Data?
    @State private var reviewing = false
    @State private var importing = false
    @State private var choosing = false
    @State private var busy = false
    @State private var error: String?

    private var recording: Revision { revision.kind == .manual ? entry.original : revision }
    private var hasGPS: Bool { recording.workout.samples.contains { $0.latitude != nil && $0.longitude != nil } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let existing = revision.reconstruction {
                        option("Edit this map", "Continue drawing or undo points you added.", "pencil", "edit") { open(existing) }
                    }
                    if hasGPS {
                        option("Complete route", "Start at the last GPS point and draw the missing stretch.", "point.topleft.down.to.point.bottomright.curvepath", "extend") {
                            do { open(try .fromRecording(recording, extend: true)) }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                    option("Draw a route", "Tap your starting spot and each turn directly on the map.", "pencil.and.outline", "draw") {
                        open(.drawing())
                    }
                    option("Reuse a workout", "Copy the path from a run, ride or walk in your library.", "square.on.square", "reuse") {
                        choosing = true
                    }
                    option("Import GPX", "Use one track or route from Files, up to 12 MB.", "folder", "import") {
                        importing = true
                    }
                } header: {
                    Text("Where did you go?")
                } footer: {
                    Text("The map is saved on a copy as a reconstruction. It won’t change the workout total or add any timed GPS or sensor readings.")
                }
                if busy { ProgressView("Reading route") }
                if let error { Label(error, systemImage: "exclamationmark.circle") }
            }
            .disabled(busy)
            .navigationTitle("Add route").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .sheet(isPresented: $choosing, onDismiss: {
                if let picked { open(picked); self.picked = nil }
            }) {
                RoutePicker(excluding: entry.id) { picked = $0; choosing = false }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
                switch result {
                case .success(let url): read(url)
                case .failure: error = "Couldn’t open that file. Choose a GPX saved in Files."
                }
            }
            .navigationDestination(isPresented: $reviewing) {
                RouteCanvas(route: draft, entry: entry, revision: revision, sourceBytes: sourceBytes) { updated in
                    didSave(updated)
                    dismiss()
                }
            }
        }
    }

    @State private var picked: ReconstructedRoute?

    private func option(_ title: String, _ caption: String, _ icon: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).frame(width: 24).font(.title3).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.headline)
                    Text(caption).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.contentShape(Rectangle()).padding(.vertical, 7)
        }.buttonStyle(.plain).accessibilityIdentifier("compose." + id)
    }

    private func open(_ route: ReconstructedRoute, bytes: Data? = nil) {
        error = nil
        sourceBytes = bytes
        draft = route
        reviewing = true
    }

    private func read(_ url: URL) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let secured = url.startAccessingSecurityScopedResource()
                    defer { if secured { url.stopAccessingSecurityScopedResource() } }
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    let bytes = try file.read(upToCount: ReconstructedRoute.maximumBytes + 1) ?? Data()
                    return (try ReconstructedRoute.importGPX(bytes), bytes)
                }.value
                open(result.0, bytes: result.1)
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct RoutePicker: View {
    let excluding: UUID
    let choose: (ReconstructedRoute) -> Void
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var error: String?
    @State private var working = false

    private var options: [LibraryRow] {
        model.rows.filter {
            $0.id != excluding && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Latest version with a route") {
                    ForEach(options) { row in
                        Button {
                            Task {
                                working = true
                                defer { working = false }
                                do {
                                    guard let library = model.library else { throw WorkoutError.storage }
                                    let entry = try await library.entry(row.id)
                                    guard let source = entry.revisions.reversed().first(where: {
                                        $0.reconstruction != nil || $0.workout.samples.contains { $0.latitude != nil && $0.longitude != nil }
                                    }) else { throw WorkoutError.invalid("No route in this workout. Try another or draw one.") }
                                    choose(try .reuse(source))
                                } catch { self.error = error.localizedDescription }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.title).font(.headline)
                                Text([row.sport.rawValue, row.start?.formatted(date: .abbreviated, time: .shortened),
                                      row.source.demo == nil ? nil : "Example"].compactMap { $0 }.joined(separator: " · "))
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain).accessibilityIdentifier("reuse.workout")
                    }
                }
            }
            .disabled(working)
            .overlay {
                if options.isEmpty {
                    ContentUnavailableView("No matching workouts", systemImage: "map",
                                           description: Text("Try a different search, import a GPX or draw a route."))
                }
            }
            .searchable(text: $search, prompt: "Workout name")
            .navigationTitle("Reuse a workout").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .alert("Route unavailable", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
    }
}
