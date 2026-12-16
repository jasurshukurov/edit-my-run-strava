import PaceCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct PacefolioApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = LibraryModel()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(model)
                .tint(Theme.accent)
                .onOpenURL { url in
                    guard url.isFileURL else { return }
                    Task { await model.importURLs([url]) }
                }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                Task {
                    await model.receiveSharedFiles()
                    await model.resumeSync()
                }
            }
        }
        .backgroundTask(.appRefresh(LibraryModel.refreshID)) { await model.resumeSync() }
    }
}

enum Theme {
    static let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 1, green: 0.64, blue: 0.44, alpha: 1) :
            UIColor(red: 0.71, green: 0.25, blue: 0.11, alpha: 1)
    })
    static let canvas = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.065, green: 0.085, blue: 0.095, alpha: 1) :
            UIColor(red: 0.96, green: 0.95, blue: 0.92, alpha: 1)
    })
    static let surface = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.105, green: 0.13, blue: 0.15, alpha: 1) :
            UIColor(red: 1, green: 0.995, blue: 0.979, alpha: 1)
    })
    static let navy = Color(red: 0.10, green: 0.16, blue: 0.19)
    static let peach = Color(red: 1, green: 0.65, blue: 0.45)
    static let mutedWhite = Color(red: 0.78, green: 0.84, blue: 0.83)
}

struct Panel<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        content.frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(.primary.opacity(0.07)) }
    }
}

struct Pill: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title).font(.caption.weight(.semibold))
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(.primary.opacity(0.07), in: Capsule())
    }
}

struct PrimaryButton: View {
    let title: String
    let icon: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .foregroundStyle(.white)
                .background(Color(red: 0.64, green: 0.22, blue: 0.10), in: RoundedRectangle(cornerRadius: 15))
                .opacity(enabled ? 1 : 0.45)
        }.buttonStyle(.plain)
    }
}

struct LibraryView: View {
    @EnvironmentObject private var model: LibraryModel
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @State private var path: [UUID] = []
    @State private var search = ""
    @State private var sport: Sport?
    @State private var range = DateRange.all
    @State private var importer = false
    @State private var demos = false
    @State private var guide = false
    @State private var guideChoice: QuickGuide.Action?
    @State private var practice: (id: UUID, lesson: Lesson)?
    @State private var health = false
    @State private var sync = false
    @State private var connections = false
    @State private var showQueue = false
    @State private var followUp: ConnectionAction?
    @State private var selecting = false
    @State private var selection: Set<UUID> = []
    @State private var export = false

    private enum DateRange: String, CaseIterable {
        case all = "Any date", week = "Last 7 days", month = "Last 30 days"
        var days: Int? { self == .all ? nil : self == .week ? 7 : 30 }
    }

    private var filtered: [LibraryRow] {
        model.rows.filter { row in
            let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchesText = text.isEmpty || [row.title, row.source.name, row.sport.rawValue]
                .contains { $0.localizedCaseInsensitiveContains(text) }
            let matchesDate = range.days.map { days in
                guard let start = row.start, let minimum = Calendar.current.date(byAdding: .day, value: -days, to: Date()) else { return false }
                return start >= minimum
            } ?? true
            return matchesText && matchesDate && (sport == nil || sport == row.sport)
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 6) {
                            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath.fill")
                            Text("PACEFOLIO").tracking(2)
                        }
                        .font(.caption.weight(.bold)).foregroundStyle(Theme.accent)
                        Text("Library").font(.system(.largeTitle, design: .serif, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        if model.rows.isEmpty {
                            Text("Add a workout, fix it and export a copy. Your original stays safe.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !model.outbox.isEmpty {
                        Button { showQueue = true } label: {
                            HStack {
                                Image(systemName: "tray.full")
                                Text("Review exports (\(model.outbox.count))").font(.subheadline.weight(.semibold))
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption)
                            }.padding(14).background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                        }
                    }
                    if !selecting {
                        VStack(alignment: .leading, spacing: 4) {
                            importPanel
                            Button("Import from Apple Health", systemImage: "heart") { health = true }
                                .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    if model.rows.isEmpty {
                        Panel {
                            VStack(alignment: .leading, spacing: 10) {
                                Label("Try it first", systemImage: "lightbulb").font(.headline)
                                Text("Practice fixing a distance, recovering a partial run or cleaning up a route.")
                                    .font(.subheadline).foregroundStyle(.secondary)
                                Button("Choose a guided example", systemImage: "arrow.right") { guide = true }
                                    .buttonStyle(.bordered)
                            }
                        }
                    } else {
                        filters
                        collection
                    }
                }
                .padding(20)
            }
            .background(Theme.canvas.ignoresSafeArea())
            .navigationTitle(selecting ? "Select workouts" : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Connections") { connections = true }
                        .accessibilityIdentifier("library.connections")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Guide", systemImage: "questionmark.circle") { guide = true }
                        .labelStyle(.titleAndIcon)
                        .accessibilityIdentifier("library.guide")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Synthetic examples", systemImage: "testtube.2") { demos = true }
                        Button("Import from Apple Health", systemImage: "heart.text.square") { health = true }
                        Button("Sync rules", systemImage: "arrow.triangle.2.circlepath") { sync = true }
                        if !filtered.isEmpty {
                            Button(selecting ? "Done selecting" : "Select workouts", systemImage: "checkmark.circle") {
                                selecting.toggle()
                                selection.removeAll()
                            }
                            if selecting {
                                Button("Select filtered workouts", systemImage: "checklist") {
                                    selection = Set(filtered.map(\.id))
                                }
                            }
                        }
                        Picker("Distance units", selection: $unit) {
                            ForEach(DistanceUnit.allCases) { Text($0.rawValue).tag($0) }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.title3)
                            .accessibilityLabel("Library options")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if selecting && !selection.isEmpty {
                    PrimaryButton(title: "Export \(selection.count) workouts", icon: "square.and.arrow.up") { export = true }
                        .padding(16).background(.regularMaterial)
                }
            }
            .navigationDestination(for: UUID.self) { id in
                DetailView(id: id, lesson: practice?.id == id ? practice?.lesson : nil)
            }
            .onChange(of: path) { _, newPath in
                if newPath.isEmpty { practice = nil }
            }
            .sheet(isPresented: $guide, onDismiss: openGuideChoice) {
                QuickGuide { action in
                    guideChoice = action
                    guide = false
                }
            }
            .fileImporter(isPresented: $importer, allowedContentTypes: [.data, .zip],
                          allowsMultipleSelection: true) { result in
                switch result {
                case let .success(urls): Task { await model.importURLs(urls) }
                case let .failure(error): model.message = error.localizedDescription
                }
            }
            .sheet(isPresented: $connections, onDismiss: {
                switch followUp {
                case .health: health = true
                case .sync: sync = true
                case .files: importer = true
                case nil: break
                }
                followUp = nil
            }) { ConnectionsView { followUp = $0 } }
            .sheet(isPresented: $showQueue) {
                NavigationStack {
                    AutomaticExportView().toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { showQueue = false } }
                    }
                }
            }
            .sheet(isPresented: $demos) { demoSheet }
            .sheet(isPresented: $sync) { SyncView() }
            .sheet(isPresented: $health) { HealthImportView() }
            .sheet(isPresented: $export) { ExportView(ids: model.rows.filter { selection.contains($0.id) }.map(\.id)) }
            .sheet(isPresented: Binding(get: { !model.results.isEmpty }, set: { if !$0 { model.results = [] } })) {
                importResults
            }
            .alert("Pacefolio", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(model.message ?? "") }
        }
        .task { await model.refresh() }
    }

    private func openGuideChoice() {
        defer { guideChoice = nil }
        switch guideChoice {
        case let .lesson(lesson):
            Task {
                if let id = await model.loadDemo(lesson.scenario) {
                    practice = (id, lesson)
                    path.append(id)
                }
            }
        case .files: importer = true
        case .health: health = true
        case .connections: connections = true
        case nil: break
        }
    }

    private var importPanel: some View {
        Button { importer = true } label: {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "tray.and.arrow.down").font(.title2.weight(.medium))
                    .frame(width: 47, height: 47)
                    .background(Theme.peach.opacity(0.16), in: RoundedRectangle(cornerRadius: 13))
                    .foregroundStyle(Theme.peach)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Import workouts").font(.headline)
                    Text("FIT, TCX, GPX and Garmin ZIP").font(.subheadline).foregroundStyle(Theme.mutedWhite)
                }
                Spacer(minLength: 8)
                if model.busy { ProgressView().tint(.white) }
                else { Image(systemName: "arrow.up.right").font(.subheadline.weight(.semibold)) }
            }
            .foregroundStyle(.white).padding(16)
            .background(Theme.navy, in: RoundedRectangle(cornerRadius: 20))
        }.buttonStyle(.plain).disabled(model.busy)
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search workouts", text: $search).accessibilityLabel("Search workouts")
                if !search.isEmpty {
                    Button("Clear search", systemImage: "xmark.circle.fill") { search = "" }.labelStyle(.iconOnly)
                }
            }
            .padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            ViewThatFits(in: .horizontal) {
                HStack { sportFilter; dateFilter }
                VStack(alignment: .leading) { sportFilter; dateFilter }
            }
            .font(.subheadline.weight(.medium))
        }
    }

    private var sportFilter: some View {
        Menu {
            Button("All sports") { sport = nil }
            ForEach(Sport.allCases) { item in Button(item.rawValue) { sport = item } }
        } label: { Label(sport?.rawValue ?? "All sports", systemImage: "line.3.horizontal.decrease") }
            .buttonStyle(.bordered)
    }

    private var dateFilter: some View {
        Menu {
            ForEach(DateRange.allCases, id: \.self) { item in Button(item.rawValue) { range = item } }
        } label: { Label(range.rawValue, systemImage: "calendar") }
            .buttonStyle(.bordered)
    }

    private var collection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Workouts").font(.system(.title2, design: .serif, weight: .bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(filtered.count.formatted()).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    .accessibilityLabel("\(filtered.count) workouts")
            }
            if filtered.isEmpty {
                Panel {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No matching workouts").font(.headline)
                        Button("Clear filters") { sport = nil; range = .all; search = "" }
                    }
                }
            }
            ForEach(filtered) { row in
                Button {
                    if selecting {
                        if selection.contains(row.id) { selection.remove(row.id) } else { selection.insert(row.id) }
                    } else { path.append(row.id) }
                } label: {
                    Panel {
                        HStack(spacing: 12) {
                            Image(systemName: selecting ? (selection.contains(row.id) ? "checkmark.circle.fill" : "circle") : row.sport.icon)
                                .font(.title3).foregroundStyle(Theme.accent)
                                .frame(width: 40, height: 40)
                                .background(Theme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(row.title).font(.headline)
                                Text(row.start?.formatted(date: .abbreviated, time: .omitted) ?? "Date unknown")
                                    .font(.caption).foregroundStyle(.secondary)
                                HStack(spacing: 6) {
                                    Pill(row.source.demo == nil ? row.source.format.label : "Example")
                                    if row.kind != .original { Pill(row.kind == .manual ? "Manual" : "Corrected") }
                                }
                            }
                            Spacer(minLength: 4)
                            VStack(alignment: .trailing, spacing: 4) {
                                Text(Display.distance(row.distance, unit: unit) + (row.distance == nil ? "" : " " + unit.rawValue))
                                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                                Text(Display.time(row.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(selection.contains(row.id) ? [.isSelected] : [])
            }
        }
    }

    private var demoSheet: some View {
        NavigationStack {
            List {
                ForEach(Demo.Scenario.allCases) { demo in
                    Button {
                        Task {
                            if let id = await model.loadDemo(demo) {
                                demos = false
                                path.append(id)
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(demo.rawValue).font(.headline).foregroundStyle(.primary)
                            Text(demo.summary).font(.subheadline).foregroundStyle(.secondary)
                        }.padding(.vertical, 6)
                    }
                }
            }
            .navigationTitle("Synthetic examples")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { demos = false } } }
        }
    }

    private var importResults: some View {
        NavigationStack {
            List(model.results) { result in
                switch result.status {
                case let .imported(id), let .duplicate(id):
                    Button {
                        model.results = []
                        path.append(id)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(result.name).font(.headline).foregroundStyle(.primary)
                            Text(result.status == .imported(id) ? "Imported · Open workout" : "Already in library · Open workout")
                                .font(.subheadline)
                        }
                    }
                case let .failed(message):
                    VStack(alignment: .leading, spacing: 5) {
                        Text(result.name).font(.headline)
                        Text(message).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Import results")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { model.results = [] } } }
        }
    }
}
