import Charts
import MapKit
import PaceCore
import SwiftUI

struct DetailView: View {
    let id: UUID
    var lesson: Lesson? = nil
    @State private var finishedLesson = false
    @EnvironmentObject private var model: LibraryModel
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @State private var entry: LibraryEntry?
    @State private var loadError: String?
    @State private var chosen: UUID?
    @State private var edit = false
    @State private var export = false
    @State private var appleHealth = false
    @State private var exportReview: ExportJob?
    @State private var showMap = false
    @State private var fixingGPS = false
    @State private var composing = false
    @State private var showReferenceMap = false
    @State private var timelineEdit: TimelineEditor.Mode?
    @State private var basis: Basis = .timer

    private var revision: Revision? {
        guard let entry else { return nil }
        return entry.revisions.first { $0.id == chosen } ?? entry.current
    }

    var body: some View {
        Group {
            if let entry, let revision {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let lesson, !finishedLesson {
                            instruction(lesson, revision)
                        }
                        summary(entry: entry, revision: revision)
                        if revision.kind == .manual {
                            Panel {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Partial recording kept separately").font(.headline)
                                    Text("This copy contains only the summary you confirmed. View the original for its recorded route and sensors.")
                                        .font(.subheadline).foregroundStyle(.secondary)
                                    Button("View source recording") { select(entry.original) }
                                }
                            }
                        }
                        ForEach(model.outbox.filter { $0.revision == revision.id }) { job in
                            Button { exportReview = job } label: {
                                HStack {
                                    Label(job.target.rawValue, systemImage: job.target == .folder ? "folder" : "heart")
                                    Spacer()
                                    Text(job.state == .pending ? "Queued" : "Review")
                                    Image(systemName: "chevron.right").font(.caption)
                                }.font(.subheadline.weight(.semibold)).padding()
                                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
                            }.disabled(model.exporting)
                        }
                        if let reconstruction = revision.reconstruction {
                            reconstructedPanel(reconstruction)
                        }
                        if revision.reconstruction == nil || revision.workout.samples.contains(where: { $0.latitude != nil && $0.longitude != nil }) {
                            route(revision)
                        }
                        source(entry, revision)
                        if revision.kind == .original { candidates(entry, revision) }
                        details(revision)
                    }.padding(20)
                }
                .safeAreaInset(edge: .bottom) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { editButton; exportButton }
                        VStack(spacing: 8) { editButton; exportButton }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .background(.regularMaterial)
                }
                .sheet(isPresented: $edit) {
                    EditorView(entry: entry, current: revision) { updated in
                        self.entry = updated
                        select(updated.current)
                        Task { await model.refresh() }
                    }
                }
                .sheet(isPresented: $composing) {
                    RouteComposer(entry: entry, revision: revision) { updated in
                        self.entry = updated
                        select(updated.current)
                        Task { await model.refresh() }
                    }
                }
                .sheet(isPresented: $fixingGPS) {
                    RouteEditor(entry: entry, revision: revision) { updated in
                        self.entry = updated
                        select(updated.current)
                        Task { await model.refresh() }
                    }
                }
                .sheet(item: $timelineEdit) { mode in
                    TimelineEditor(entry: entry, revision: revision, mode: mode) { updated in
                        self.entry = updated
                        select(updated.current)
                        Task { await model.refresh() }
                    }
                }
                .sheet(isPresented: $export) { ExportView(ids: [id], revisionID: revision.id) }
                .sheet(item: $exportReview) { ExportReview(job: $0) }
                .sheet(isPresented: $appleHealth) { HealthWriteView(revision: revision) }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            ForEach(entry.revisions.reversed()) { option in
                                Button {
                                    select(option)
                                } label: {
                                    Label(versionName(option, entry: entry), systemImage: option.id == revision.id ? "checkmark.circle.fill" : "clock")
                                }
                            }
                            Button(revision.reconstruction == nil ? "Add route" : "Edit reference map", systemImage: "map") { composing = true }
                            if revision.kind != .manual {
                                if revision.workout.samples.contains(where: { $0.latitude != nil && $0.longitude != nil }) {
                                    Button("Fix GPS", systemImage: "map") { fixingGPS = true }
                                }
                                Button("Trim timeline", systemImage: "scissors") { timelineEdit = .trim }
                                Button("Recalculate GPS distance", systemImage: "location") { timelineEdit = .gps }
                                Button("Merge recordings", systemImage: "square.on.square") { timelineEdit = .merge }
                            }
                            if revision.kind != .original {
                                Button("Save to Apple Health", systemImage: "heart.text.square") { appleHealth = true }
                            }
                        } label: {
                            Image(systemName: "clock.arrow.circlepath").accessibilityLabel("Version history and actions")
                        }
                    }
                }
            } else if let loadError {
                ContentUnavailableView("Workout unavailable", systemImage: "exclamationmark.circle",
                                       description: Text(loadError))
            } else { ProgressView("Opening workout") }
        }
        .background(Theme.canvas.ignoresSafeArea())
        .navigationTitle("Workout")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                guard let library = model.library else { throw WorkoutError.storage }
                let entry = try await library.entry(id)
                self.entry = entry
                select(lesson == nil ? entry.current : entry.original)
            } catch { loadError = error.localizedDescription }
        }
    }

    private func instruction(_ lesson: Lesson, _ revision: Revision) -> some View {
        let saved = revision.kind != .original
        return Panel {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label(saved ? "Copy saved" : "Practice · " + lesson.title,
                          systemImage: saved ? "checkmark.circle.fill" : lesson.icon)
                        .font(.headline).foregroundStyle(Theme.accent)
                    Spacer(minLength: 0)
                    Button { finishedLesson = true } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("End practice").padding(.trailing, -10)
                }
                Text(saved ? "Review what the file will contain. This is an example, so you can stop at the preview." : lesson.instruction)
                    .font(.subheadline).foregroundStyle(.secondary)
                Button(saved ? "Preview export" : (lesson == .gps ? "Try fixing GPS" : "Try editing")) {
                    if saved { export = true }
                    else if lesson == .gps { fixingGPS = true }
                    else { edit = true }
                }.buttonStyle(.bordered).accessibilityIdentifier("lesson.next")
            }
        }
    }

    private func select(_ revision: Revision) {
        chosen = revision.id
        basis = revision.basis
        showMap = false
        showReferenceMap = false
    }

    private func versionName(_ revision: Revision, entry: LibraryEntry) -> String {
        if revision.kind == .original { return "Original recording" }
        let index = entry.revisions.firstIndex { $0.id == revision.id } ?? 1
        return revision.kind == .manual ? "Version \(index) · Manual summary" : "Version \(index) · Corrected copy"
    }

    private var editButton: some View {
        PrimaryButton(title: "Edit workout", icon: "slider.horizontal.3") { edit = true }
    }

    private var exportButton: some View {
        Button { export = true } label: {
            Label("Export", systemImage: "square.and.arrow.up").font(.body.weight(.semibold))
                .frame(maxWidth: .infinity).padding(.vertical, 13)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 15))
                .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(Theme.accent.opacity(0.3)) }
        }.buttonStyle(.plain)
    }

    private func summary(entry: LibraryEntry, revision: Revision) -> some View {
        let workout = revision.workout
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 7) {
                    Label(workout.sport.rawValue.uppercased(), systemImage: workout.sport.icon)
                        .font(.caption.weight(.bold)).tracking(1.7).foregroundStyle(Theme.peach)
                    Text(workout.title).font(.system(.largeTitle, design: .serif, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text(workout.start?.formatted(date: .abbreviated, time: .shortened) ?? "Date unknown")
                        .font(.subheadline).foregroundStyle(Theme.mutedWhite)
                }
                Spacer(minLength: 0)
            }
            Divider().overlay(.white.opacity(0.17))
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 18) {
                    distanceMetric(revision)
                    timingMetrics(revision)
                }
                VStack(alignment: .leading, spacing: 14) {
                    distanceMetric(revision)
                    timingMetrics(revision)
                }
            }
            if Basis.allCases.filter({ workout.durations[$0] != nil }).count > 1 {
                Menu {
                    ForEach(Basis.allCases.filter { workout.durations[$0] != nil }) { option in
                        Button(option.rawValue) { basis = option }
                    }
                } label: {
                    Label("Pace basis · \(basis.rawValue)", systemImage: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold)).foregroundStyle(Theme.peach)
                }
            }
            if let notes = workout.notes { Text(notes).font(.subheadline).foregroundStyle(Theme.mutedWhite) }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white).background(Theme.navy, in: RoundedRectangle(cornerRadius: 23))
    }

    private func distanceMetric(_ revision: Revision) -> some View {
        let provenance: String
        if let evidence = revision.phoneRecovery, revision.distanceOrigin == .derived {
            provenance = evidence.synthetic ? "Example estimate" : "iPhone estimate"
        } else {
            switch revision.distanceOrigin {
            case .measured: provenance = "Recorded"
            case .userEntered: provenance = "Entered"
            case .derived: provenance = "Derived"
            case nil: provenance = "Unavailable"
            }
        }
        return metric("Distance", Display.distance(revision.workout.distance, unit: unit), unit.rawValue, foot: provenance)
    }

    private func timingMetrics(_ revision: Revision) -> some View {
        let workout = revision.workout
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 18) {
                metric("Duration", Display.time(workout.durations[basis]), "", foot: basis.rawValue)
                metric("Avg. pace", Display.time(workout.pace(for: basis).map { $0 * unit.meters }),
                       "/\(unit.rawValue)", foot: "Derived")
            }
            VStack(alignment: .leading, spacing: 10) {
                metric("Duration", Display.time(workout.durations[basis]), "", foot: basis.rawValue)
                metric("Avg. pace", Display.time(workout.pace(for: basis).map { $0 * unit.meters }),
                       "/\(unit.rawValue)", foot: "Derived")
            }
        }
    }

    private func metric(_ label: String, _ value: String, _ suffix: String, foot: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(Theme.mutedWhite)
            Text(value + (suffix.isEmpty ? "" : " " + suffix))
                .font(.system(.title3, design: .rounded, weight: .semibold)).monospacedDigit()
            Text(foot).font(.caption2).foregroundStyle(Theme.mutedWhite)
        }.fixedSize(horizontal: true, vertical: false).accessibilityElement(children: .combine)
    }

    private func reconstructedPanel(_ sketch: ReconstructedRoute) -> some View {
        let shape = RouteShape(sketch)
        return Panel {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Reconstructed route", systemImage: "map").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(showReferenceMap ? "Offline" : "Map") { showReferenceMap.toggle() }
                }
                Group {
                    if showReferenceMap {
                        Map { RouteLines(route: shape, selection: sketch.highlight) }
                    } else {
                        RoutePlot(route: shape, selection: sketch.highlight)
                    }
                }.frame(height: 190).clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel("Untimed map with \(sketch.count) points in \(sketch.sections.count) sections")
                Text("\(sketch.origin.rawValue) · \(Display.distance(sketch.meters, unit: unit)) \(unit.rawValue) estimated")
                    .font(.subheadline.weight(.medium))
                if sketch.followsRoads {
                    Link("Estimated paths © OpenStreetMap contributors", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                        .font(.footnote)
                }
                if sketch.highlight != nil {
                    Text("Blue shows your addition.").font(.footnote).foregroundStyle(.secondary)
                }
                Text("Reference only. Export as Reconstructed GPX or keep this map with your workout in JSON.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Edit or replace route", systemImage: "pencil") { composing = true }.buttonStyle(.bordered)
                    .accessibilityIdentifier("route.replace")
            }
        }
    }

    private func route(_ revision: Revision) -> some View {
        let workout = revision.workout
        let route = RouteShape(workout.samples)
        let edited = workout.editedPositions
        return Panel {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(edited > 0 ? "Edited route" : "Recorded route", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if !route.points.isEmpty {
                        Button(showMap ? "Offline view" : "Map") { showMap.toggle() }.font(.subheadline)
                    }
                }
                if route.points.isEmpty {
                    Text("No GPS points available for this version.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button("Add route", systemImage: "map") { composing = true }
                        .buttonStyle(.borderedProminent).accessibilityIdentifier("route.add")
                } else {
                    if showMap {
                        Map {
                            RouteLines(route: route)
                            if let first = route.points.first { Marker("Route start", coordinate: first.coordinate) }
                        }.frame(height: 180).clipShape(RoundedRectangle(cornerRadius: 12))
                            .accessibilityLabel("Map of workout route")
                    } else {
                        RoutePlot(route: route)
                            .frame(height: 155).clipShape(RoundedRectangle(cornerRadius: 12))
                            .accessibilityLabel("Offline plot of \(route.points.count) GPS points in \(route.sections.count) sections")
                    }
                    if route.sections.count > 1 {
                        Label("\(route.sections.count) sections · Gaps stay open", systemImage: "line.diagonal")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if edited > 0 {
                        Text("\(edited) GPS positions edited by you").font(.caption.weight(.medium))
                        Text("Moving or removing GPS points preserves the workout total. Review GPS distance separately.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack { routeButtons }
                        VStack(alignment: .leading) { routeButtons }
                    }
                    if revision.reconstruction == nil {
                        Button("Complete or add a route", systemImage: "pencil.and.outline") { composing = true }
                            .accessibilityIdentifier("route.add")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var routeButtons: some View {
        Button("Fix GPS", systemImage: "mappin.and.ellipse") { fixingGPS = true }
            .buttonStyle(.bordered).accessibilityIdentifier("route.fix")
        Button("Recalculate distance", systemImage: "ruler") { timelineEdit = .gps }
            .buttonStyle(.bordered)
    }

    private func source(_ entry: LibraryEntry, _ revision: Revision) -> some View {
        Panel {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(versionName(revision, entry: entry)).font(.headline)
                    Spacer()
                    Pill(entry.source.demo == nil ? entry.source.format.label : "Synthetic FIT")
                }
                Text(entry.source.name).font(.subheadline).foregroundStyle(.secondary)
                if let offset = revision.workout.timeZoneOffset {
                    let sign = offset < 0 ? "−" : "+"
                    let absolute = abs(offset)
                    Text("Recorded offset UTC\(sign)\(String(format: "%02d:%02d", absolute / 3600, absolute / 60 % 60))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if revision.kind == .correction && revision.distanceOrigin == .userEntered {
                    Text(revision.seriesOrigin == .derived
                         ? "Cumulative distance and lap distances are derived from the correction."
                         : "The entered total is shown separately from recorded samples and laps.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let operation = revision.timelineEdit {
                    switch operation.kind {
                    case .trim:
                        Text("Trimmed timeline · summaries use the retained interval.")
                            .font(.caption).foregroundStyle(.secondary)
                    case .gps:
                        Text("GPS-derived distance · selected sections only. Pace uses the displayed full-workout duration.")
                            .font(.caption).foregroundStyle(.secondary)
                    case .merge:
                        Text("Merged recording · gap \(Display.time(operation.gap)) · overlap \(Display.time(operation.overlap))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let calories = revision.workout.calories {
                    Text("\(calories.formatted(.number.precision(.fractionLength(0)))) kcal · \(revision.calorieOrigin == .userEntered ? "Entered" : "Source")")
                        .font(.subheadline)
                }
            }
        }
    }

    @ViewBuilder
    private func candidates(_ entry: LibraryEntry, _ revision: Revision) -> some View {
        if let start = revision.workout.start {
            let nearby = model.rows.filter { row in
                row.id != entry.id && row.sport == revision.workout.sport && row.source.demo == nil &&
                    row.start.map { abs($0.timeIntervalSince(start)) < 300 } == true
            }
            if !nearby.isEmpty {
                Panel {
                    DisclosureGroup("Review nearby recordings (\(nearby.count))") {
                        ForEach(nearby.prefix(8)) { row in
                            NavigationLink(value: row.id) { Text(row.title) }.padding(.vertical, 5)
                        }
                    }
                }
            }
        }
    }

    private func details(_ revision: Revision) -> some View {
        let workout = revision.workout
        return VStack(spacing: 12) {
            Panel {
                DisclosureGroup("Laps, splits and events") {
                    if workout.laps.isEmpty && workout.splits.isEmpty && workout.events.isEmpty {
                        Text("No laps, splits or events available.").foregroundStyle(.secondary)
                    }
                    intervalRows(workout.laps, label: "Lap", revision: revision)
                    intervalRows(workout.splits, label: "Split", revision: revision)
                    if !workout.events.isEmpty {
                        let pauses = workout.events.filter { $0.kind == 0 && [1, 4, 8, 9].contains($0.action ?? 255) }
                        Text("\(workout.events.count) recorded events · \(pauses.count) timer stops")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.font(.subheadline.weight(.semibold))
            }
            Panel {
                DisclosureGroup("Sensor timelines") {
                    SensorCharts(samples: workout.samples, derivedDistance: revision.seriesOrigin == .derived)
                }.font(.subheadline.weight(.semibold))
            }
        }
    }

    private func intervalRows(_ intervals: [Interval], label: String, revision: Revision) -> some View {
        ForEach(Array(intervals.enumerated()), id: \.offset) { index, interval in
            let duration = interval.durations[basis]
            let pace = interval.distance.flatMap { distance in distance > 0 ? duration.map { $0 / distance * unit.meters } : nil }
            LabeledContent("\(label) \(index + 1)") {
                VStack(alignment: .trailing, spacing: 3) {
                    Text("\(Display.distance(interval.distance, unit: unit)) \(unit.rawValue) · \(Display.time(duration))")
                    if let pace { Text("\(Display.time(pace)) /\(unit.rawValue) · Derived pace").font(.caption) }
                }
            }.padding(.vertical, 4)
        }
    }
}

private struct SensorCharts: View {
    let samples: [Sample]
    let derivedDistance: Bool
    @State private var metric: Metric = .heart

    enum Metric: String, CaseIterable, Identifiable {
        case heart = "Heart rate", altitude = "Elevation", speed = "Measured speed", cadence = "Cadence", power = "Power", distance = "Distance"
        var id: Self { self }
        var axis: String {
            switch self {
            case .heart: "bpm"
            case .altitude, .distance: "m"
            case .speed: "m/s"
            case .cadence: "rpm"
            case .power: "W"
            }
        }
        func value(_ sample: Sample) -> Double? {
            switch self {
            case .heart: sample.heartRate
            case .altitude: sample.altitude
            case .speed: sample.speed
            case .cadence: sample.cadence
            case .power: sample.power
            case .distance: sample.distance
            }
        }
    }

    var body: some View {
        let available = Metric.allCases.filter { item in samples.contains { $0.time != nil && item.value($0) != nil } }
        let selected = available.contains(metric) ? metric : available.first ?? .heart
        let stride = max(1, samples.count / 900)
        let points = samples.enumerated().compactMap { index, sample -> (Int, Date, Double)? in
            guard index % stride == 0, let date = sample.time, let value = selected.value(sample) else { return nil }
            return (index, date, value)
        }
        VStack(alignment: .leading, spacing: 10) {
            if available.isEmpty {
                Text("No timed sensor values available.").foregroundStyle(.secondary)
            } else {
                Picker("Metric", selection: Binding(get: { selected }, set: { metric = $0 })) {
                    ForEach(available) { Text($0 == .distance && derivedDistance ? "Derived distance" : $0.rawValue).tag($0) }
                }
                if points.isEmpty {
                    Text("Use the original file to inspect sparse samples.").foregroundStyle(.secondary)
                } else {
                    Chart(points, id: \.0) { point in
                        PointMark(x: .value("Time", point.1), y: .value(selected.axis, point.2))
                            .symbolSize(11).foregroundStyle(Theme.accent)
                    }.frame(height: 155).chartYAxisLabel(selected.axis)
                        .accessibilityLabel(selected.rawValue)
                }
            }
        }.font(.subheadline).padding(.top, 9)
    }
}
