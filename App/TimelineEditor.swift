import PaceCore
import SwiftUI

struct TimelineEditor: View {
    let entry: LibraryEntry
    let revision: Revision
    let mode: Mode
    let didSave: (LibraryEntry) -> Void
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @State private var first = 0.0
    @State private var last = 0.0
    @State private var selectedSections: Set<Int> = []
    @State private var otherID: UUID?
    @State private var other: Revision?
    @State private var preferences = MergePreference()
    @State private var issue: String?
    @State private var busy = false

    enum Mode: String, Identifiable {
        case trim = "Trim timeline", gps = "Recalculate GPS distance", merge = "Merge recordings"
        var id: Self { self }
    }

    private var dates: [Date] {
        let workout = revision.workout
        guard let start = workout.start, let end = workout.end else { return [] }
        return Array(Set(workout.samples.compactMap(\.time).filter { $0 >= start && $0 <= end } + [start, end])).sorted()
    }
    private var sections: [GPSSection] { Editing.gpsSections(revision.workout) }

    var body: some View {
        let dates = dates
        let sections = sections
        let proposal = try? proposed(dates: dates)
        NavigationStack {
            Form {
                switch mode {
                case .trim:
                    trimControls(dates)
                case .gps:
                    gpsControls(sections)
                case .merge:
                    mergeControls
                }
                if let proposal {
                    Section("Preview") {
                        LabeledContent("Distance", value: distance(proposal.workout.distance))
                        LabeledContent("Elapsed", value: Display.time(proposal.workout.durations.elapsed))
                        LabeledContent("Timer", value: Display.time(proposal.workout.durations.timer))
                        LabeledContent("Calories", value: proposal.workout.calories.map { $0.formatted() + " kcal" } ?? "Unknown")
                        LabeledContent("Recorded sample rows", value: proposal.workout.samples.count.formatted())
                        if let gap = proposal.timelineEdit?.gap, gap > 0 {
                            LabeledContent("Unrecorded gap", value: Display.time(gap))
                        }
                        if let overlap = proposal.timelineEdit?.overlap {
                            LabeledContent("Overlap", value: Display.time(overlap))
                        }
                        Text("This revision can be exported as JSON, or CSV, TCX and GPX where the required fields are available. The original file remains available.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else if mode == .merge, other != nil {
                    Text("These recordings need matching sports and complete start and end times.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if revision.reconstruction != nil || other?.reconstruction != nil {
                    Text("This edit uses recorded data. Untimed reference maps stay on earlier versions. You can add a route to the new copy.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let issue { Label(issue, systemImage: "exclamationmark.circle") }
            }
            .navigationTitle(mode.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                PrimaryButton(title: "Save as copy", icon: "square.on.square") {
                    guard let proposal, let library = model.library else { return }
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            didSave(try await library.append(proposal, to: entry.id))
                            dismiss()
                        } catch { issue = error.localizedDescription }
                    }
                }.disabled(proposal == nil || busy)
                    .padding(16).background(.regularMaterial)
            }
            .task { last = Double(max(0, dates.count - 1)) }
            .task(id: otherID) {
                other = nil
                guard let otherID, let library = model.library else { return }
                do { other = try await library.entry(otherID).current }
                catch { issue = error.localizedDescription }
            }
        }
    }

    @ViewBuilder
    private func trimControls(_ dates: [Date]) -> some View {
        if dates.count > 2, let origin = dates.first {
            let end = Double(dates.count - 1)
            Section("Keep this interval") {
                VStack(alignment: .leading) {
                    LabeledContent("Start", value: Display.time(dates[Int(min(first, end))].timeIntervalSince(origin)))
                    Slider(value: Binding(get: { first }, set: { first = min($0, max(0, last - 1)) }),
                           in: 0...end, step: 1)
                        .accessibilityLabel("Clip start")
                        .accessibilityValue(Display.time(dates[Int(min(first, end))].timeIntervalSince(origin)))
                }
                VStack(alignment: .leading) {
                    LabeledContent("End", value: Display.time(dates[Int(min(last, end))].timeIntervalSince(origin)))
                    Slider(value: Binding(get: { last }, set: { last = max($0, min(end, first + 1)) }),
                           in: 0...end, step: 1)
                        .accessibilityLabel("Clip end")
                        .accessibilityValue(Display.time(dates[Int(min(last, end))].timeIntervalSince(origin)))
                }
                Text("Handles select recorded timestamps. A clipped lap or summary may have unknown distance or calories when its boundary lacks supporting data.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } else {
            Text("Trimming requires timed samples inside the recorded workout.")
        }
    }

    @ViewBuilder
    private func gpsControls(_ sections: [GPSSection]) -> some View {
        if sections.isEmpty {
            Text("There are no continuous timed GPS sections to recalculate.")
        } else {
            Section("Select reliable sections") {
                ForEach(sections) { section in
                    Toggle(isOn: Binding(get: { selectedSections.contains(section.id) }, set: {
                        if $0 { selectedSections.insert(section.id) } else { selectedSections.remove(section.id) }
                    })) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(section.start.formatted(date: .omitted, time: .standard) + " – " +
                                 section.end.formatted(date: .omitted, time: .standard))
                            Text("\(distance(section.meters)) · \(section.indices.count) points")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Text("The derived total adds distances within the selected sections. The recorded route shows all points and gaps. GPS outages and intervals over 60 seconds separate sections. Workout time still covers the full recording.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var mergeControls: some View {
        Section("Two recordings of the same workout") {
            Picker("Other recording", selection: $otherID) {
                Text("Choose a recording").tag(UUID?.none)
                ForEach(model.rows.filter { $0.id != entry.id && $0.sport == revision.workout.sport }) { row in
                    Text(row.title + " · " + (row.start?.formatted(date: .abbreviated, time: .shortened) ?? "Date unknown"))
                        .tag(Optional(row.id))
                }
            }
            preferencePicker("Route and elevation", selection: $preferences.route)
            preferencePicker("Sensor readings", selection: $preferences.sensors)
            preferencePicker("Distance, timer and calories", selection: $preferences.totals)
            Text("Each preference applies to the overlap. Unrecorded time remains visible. Distance, timer or calories can be unknown where the source cannot separate the overlapping values.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func preferencePicker(_ label: String, selection: Binding<RecordingChoice>) -> some View {
        Picker(label, selection: selection) {
            ForEach(RecordingChoice.allCases) { Text($0.rawValue).tag($0) }
        }
    }

    private func proposed(dates: [Date]) throws -> Revision {
        switch mode {
        case .trim:
            guard dates.indices.contains(Int(first)), dates.indices.contains(Int(last)) else {
                throw WorkoutError.invalid("Choose valid trim boundaries.")
            }
            return try Editing.trim(revision, start: dates[Int(first)], end: dates[Int(last)])
        case .gps: return try Editing.recalculateGPS(revision, selection: selectedSections)
        case .merge:
            guard let other else { throw WorkoutError.invalid("Choose another workout.") }
            return try Editing.merge(revision, other, preferences: preferences)
        }
    }

    private func distance(_ value: Double?) -> String {
        value.map { Display.distance($0, unit: unit) + " " + unit.rawValue } ?? "Unknown"
    }
}
