import PaceCore
import SwiftUI

struct EditorView: View {
    let entry: LibraryEntry
    let current: Revision
    let didSave: (LibraryEntry) -> Void
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var input: Input
    @State private var undoStack: [Input] = []
    @State private var restoring = false
    @State private var recovering = false
    @State private var saving = false
    @State private var message: String?
    @State private var fitPreview: [String] = []
    @State private var fitIssue: String?

    enum Mode: String, CaseIterable, Identifiable {
        case direct = "Complete recording", manual = "Partial recording"
        var id: Self { self }
    }

    struct Input: Equatable {
        var mode: Mode = .direct
        var reset = false
        var distance = ""
        var phoneRecovery: PhoneRecovery?
        var calories = ""
        var duration = ""
        var basis: Basis = .timer
        var scale = false
        var sport: Sport = .other
        var title = ""
        var notes = ""
        var includeStart = false
        var start = Date()
    }

    init(entry: LibraryEntry, current: Revision, didSave: @escaping (LibraryEntry) -> Void) {
        self.entry = entry
        self.current = current
        self.didSave = didSave
        _input = State(initialValue: Self.initial(entry, current))
    }

    private static func initial(_ entry: LibraryEntry, _ current: Revision) -> Input {
        let original = entry.original
        return Input(mode: current.kind == .manual || entry.source.demo == Demo.Scenario.partial.rawValue ? .manual : .direct,
                     basis: current.kind == .manual ? original.basis : current.basis, sport: current.workout.sport,
                     title: current.kind == .manual ? original.workout.title : current.workout.title,
                     notes: current.kind == .manual ? original.workout.notes ?? "" : current.workout.notes ?? "",
                     start: current.workout.start ?? original.workout.start ?? Date())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if textSize.isAccessibilitySize {
                        coverage.pickerStyle(.inline)
                    } else {
                        coverage.pickerStyle(.segmented)
                    }
                    Text(input.mode == .direct
                         ? "Keep the recorded time, route and sensors. Change only what’s wrong."
                         : "Save a separate summary. Your partial route and sensors stay with the original.")
                        .font(.subheadline).foregroundStyle(.secondary)
                } header: {
                    TipHeading("What did the device record?", "Check the end time. If the watch ran until you finished, choose Full workout even if the GPS cut out. If the timer stopped early, choose Stopped early and enter totals for the whole workout.")
                }

                Section(input.mode == .manual ? "Actual workout" : "Corrected totals") {
                    HStack {
                        TextField("Distance", text: Binding(get: { input.distance }, set: {
                            input.phoneRecovery = nil
                            input.distance = $0
                        }))
                        .keyboardType(.decimalPad).accessibilityIdentifier("editor.distance")
                        .accessibilityLabel("Distance in \(unit.rawValue)")
                        Text(unit.rawValue).foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    if entry.source.demo == Demo.Scenario.full.rawValue, current.kind == .original,
                       input.mode == .direct, input.distance.isEmpty {
                        Button("Try \(exampleDistance) \(unit.rawValue)", systemImage: "lightbulb") {
                            input.distance = exampleDistance
                        }.accessibilityIdentifier("editor.example")
                    }
                    if input.mode == .manual {
                        TextField("Full time in minutes or h:mm:ss", text: $input.duration)
                            .keyboardType(.numbersAndPunctuation).accessibilityIdentifier("editor.duration")
                        Toggle("I know the start date and time", isOn: $input.includeStart)
                        if input.includeStart { DatePicker("Actual start", selection: $input.start) }
                        Text("Enter the entire workout time, including the recorded part. Leave it blank if you’re unsure.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        TextField("Active calories (kcal)", text: $input.calories).keyboardType(.decimalPad)
                        if !availableBases.isEmpty {
                            HStack {
                                Picker("Pace uses", selection: $input.basis) {
                                    ForEach(availableBases) { Text($0.rawValue).tag($0) }
                                }.pickerStyle(.menu)
                                HelpTip("Pace", "Timer excludes timer pauses. Elapsed includes all stops. Moving uses the time the device counted as motion. Your choice changes the calculated pace and leaves the recording intact.")
                            }
                        }
                    }
                }

                if input.mode == .manual, [.run, .walk, .hike].contains(entry.original.workout.sport) {
                    Section {
                        Button("Recover from iPhone", systemImage: "figure.walk.motion") { recovering = true }
                            .accessibilityIdentifier("editor.recover")
                        if let estimate = input.phoneRecovery {
                            Text(estimate.stepLengthMeters == nil ? "Confirmed estimate from walking and running distance." :
                                 "Confirmed estimate from steps and your step length.")
                        } else {
                            Text("Check steps and distance after the recording stopped.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text("Recovery changes only the manual distance. Enter the full duration if you know it.")
                    }
                }

                if input.mode == .direct {
                    Section {
                        DisclosureGroup("Distance samples and metadata") {
                            HStack {
                                Toggle("Rescale recorded distances", isOn: $input.scale)
                                    .disabled(!canScale)
                                HelpTip("Rescaling", "Leave this off to fix only the total. Turn it on if the error affected the whole workout evenly. Each recorded distance and lap changes in proportion. Measured speed and GPS stay the same.")
                            }
                            if !canScale {
                                Text("Rescaling needs a positive recorded distance and distance samples.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            if input.scale {
                                Text("Cumulative distances, lap distances and supported splits become derived. This edit leaves speed, coordinates and heart rate unchanged.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            Picker("Sport", selection: $input.sport) {
                                ForEach(Sport.allCases) { Text($0.rawValue).tag($0) }
                            }
                            TextField("Title", text: $input.title)
                            TextField("Notes", text: $input.notes, axis: .vertical).lineLimit(2...4)
                        }
                    }
                }

                Section("Before and after") {
                    let base = baseline.workout
                    if input.mode == .direct && !input.distance.isEmpty {
                        Text(input.scale ? "The entered total scales recorded distances. This edit leaves GPS and measured speed unchanged." :
                             "Only the summary distance changes. Recorded distances, splits and GPS can disagree with it.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    let next = try? proposed()
                    comparison("Distance", before: distanceText(base.distance), after: distanceText(next?.workout.distance))
                    comparison("Duration", before: Display.time(base.durations[input.basis]), after: Display.time(next.flatMap { $0.workout.durations[$0.basis] }))
                    comparison("Average pace · derived",
                               before: paceText(base.pace(for: input.basis)),
                               after: paceText(next.flatMap { $0.workout.pace(for: $0.basis) }))
                    if input.mode == .direct {
                        comparison("Calories", before: caloriesText(base.calories), after: caloriesText(next?.workout.calories))
                    }
                    if next?.kind == .manual {
                        Text("Manual summary · no GPS, sensor samples, splits or laps.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }

                if !fitPreview.isEmpty || fitIssue != nil {
                    Section("Edited FIT preview") {
                        ForEach(fitPreview, id: \.self) { Text($0).font(.footnote) }
                        if let fitIssue { Label(fitIssue, systemImage: "exclamationmark.circle").font(.footnote) }
                    }
                }

                Section {
                    Button("Reset to original") {
                        input = Self.initial(entry, entry.original)
                        input.reset = true
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Correct workout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .secondaryAction) {
                    Button("Undo", systemImage: "arrow.uturn.backward") {
                        guard let previous = undoStack.popLast() else { return }
                        restoring = true
                        input = previous
                    }.disabled(undoStack.isEmpty)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
                }
            }
            .safeAreaInset(edge: .bottom) {
                saveBar
            }
            .onChange(of: input) { previous, _ in
                if restoring { restoring = false }
                else {
                    undoStack.append(previous)
                    if undoStack.count > 100 { undoStack.removeFirst() }
                }
            }
            .task {
                if let edit = current.edit {
                    input.distance = edit.distance.map { ($0 / unit.meters).formatted(.number.precision(.fractionLength(0...8)).grouping(.never)) } ?? ""
                    input.calories = edit.calories.map { $0.formatted(.number.grouping(.never)) } ?? ""
                    input.scale = edit.rescale
                } else if current.kind == .manual {
                    input.distance = current.workout.distance.map { ($0 / unit.meters).formatted(.number.precision(.fractionLength(0...8)).grouping(.never)) } ?? ""
                    input.phoneRecovery = current.phoneRecovery
                    input.duration = current.workout.durations.reported.map(Display.time) ?? ""
                    input.includeStart = current.workout.start != nil
                }
            }
            .task(id: input) { await prepareFITPreview() }
            .sheet(isPresented: $recovering) {
                RecoveryView(recording: entry.original.workout, demo: entry.source.demo != nil) { estimate in
                    input.distance = (estimate.distanceMeters / unit.meters).formatted(.number.precision(.fractionLength(2...5)).grouping(.never))
                    input.phoneRecovery = estimate
                }
            }
            .alert("Could not save copy", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(message ?? "") }
        }
    }

    private var baseline: Revision {
        input.reset ? entry.original : Editing.correctionBaseline(current, in: entry)
    }

    private var availableBases: [Basis] {
        Basis.allCases.filter { baseline.workout.durations[$0] != nil }
    }

    private var hasChanges: Bool {
        let original = baseline.workout
        return !input.distance.isEmpty || !input.calories.isEmpty || input.sport != original.sport ||
            input.title != original.title || input.notes != (original.notes ?? "")
    }

    private var coverage: some View {
        Picker("Recording coverage", selection: Binding(get: { input.mode }, set: { mode in
            if input.phoneRecovery != nil && mode != input.mode {
                input.distance = ""
                input.phoneRecovery = nil
            }
            input.mode = mode
        })) {
            Text("Full workout").tag(Mode.direct)
            Text("Stopped early").tag(Mode.manual)
        }
    }

    private var canScale: Bool {
        (baseline.workout.distance ?? 0) > 0 && baseline.workout.samples.contains { $0.distance != nil }
    }

    private var exampleDistance: String {
        (3.2 * DistanceUnit.miles.meters / unit.meters).formatted(.number.precision(.fractionLength(0...7)).grouping(.never))
    }

    private var saveBar: some View {
        let result = Result { try proposed() }
        let next = try? result.get()
        return VStack(spacing: 8) {
            Group {
                if input.mode == .direct && !hasChanges {
                    Text("Enter a new total or edit the workout details below.")
                } else if case .failure(let error) = result {
                    Label(error.localizedDescription, systemImage: "info.circle")
                } else if let next, !input.distance.isEmpty {
                    if let pace = next.workout.pace(for: next.basis) {
                        Text("New pace · \(paceText(pace)) · \(next.basis.rawValue)").monospacedDigit()
                    } else if input.mode == .manual {
                        Text("You can save now and add the full time later.")
                    }
                } else {
                    Text("Your original stays in version history.")
                }
            }.font(.footnote.weight(.medium)).foregroundStyle(.secondary)
            PrimaryButton(title: saving ? "Saving…" : "Save as copy", icon: "square.on.square") { save() }
                .disabled(saving || next == nil || !hasChanges)
        }.padding(.horizontal, 16).padding(.vertical, 10).background(.regularMaterial)
    }

    private func number(_ content: String, label: String) throws -> Double? {
        let value = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return nil }
        if let parsed = try? Double(value, format: .number.grouping(.never), lenient: false) { return parsed }
        if let parsed = Double(value), parsed.isFinite { return parsed }
        throw WorkoutError.invalid("Enter a valid \(label).")
    }

    private func fullDuration() throws -> Double? {
        let value = input.duration.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return nil }
        if !value.contains(":") { return try number(value, label: "duration").map { $0 * 60 } }
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Double($0) }
        guard (2...3).contains(parts.count), numbers.count == parts.count,
              numbers.allSatisfy({ $0.isFinite && $0 >= 0 }),
              numbers.dropFirst().allSatisfy({ $0 < 60 }) else {
            throw WorkoutError.invalid("Enter duration as minutes, mm:ss or h:mm:ss.")
        }
        return numbers.reduce(0) { $0 * 60 + $1 }
    }

    private func proposed() throws -> Revision {
        let original = baseline
        let distance = try number(input.distance, label: "distance").map { $0 * unit.meters }
        if input.mode == .manual {
            guard let distance else { throw WorkoutError.invalid("Enter the actual distance for your manual summary.") }
            var summary = try Editing.manual(from: original, distance: input.phoneRecovery?.distanceMeters ?? distance,
                                             duration: fullDuration(), start: input.includeStart ? input.start : nil, parent: current.id)
            summary.reconstruction = original.reconstruction
            if let recovery = input.phoneRecovery {
                summary.phoneRecovery = recovery
                summary.distanceOrigin = .derived
            }
            return summary
        }
        let calories = try number(input.calories, label: "calorie count")
        let title = input.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let edit = Correction(distance: distance, calories: calories, rescale: distance != nil && input.scale,
                              sport: input.sport == original.workout.sport ? nil : input.sport,
                              title: title.isEmpty || title == original.workout.title ? nil : title,
                              notes: input.notes == (original.workout.notes ?? "") ? nil : input.notes, basis: input.basis)
        return try Editing.correction(from: original, edit: edit, parent: current.id)
    }

    private func prepareFITPreview() async {
        fitIssue = nil
        fitPreview = []
        guard hasChanges, baseline.timelineEdit == nil, entry.source.format == .fit, let hash = entry.source.hash,
              let proposal = try? proposed(), proposal.edit != nil, let library = model.library else { return }
        do {
            try await Task.sleep(for: .milliseconds(250))
            let data = try await library.original(hash: hash)
            let preview = try await Task.detached(priority: .userInitiated) { try FIT(data).editedRevision(proposal).disclosures }.value
            guard !Task.isCancelled else { return }
            fitPreview = preview
        } catch {
            if !Task.isCancelled { fitIssue = error.localizedDescription }
        }
    }

    private func save() {
        guard let library = model.library else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                let updated = try await library.append(proposed(), to: entry.id)
                didSave(updated)
                dismiss()
            } catch { message = error.localizedDescription }
        }
    }

    private func comparison(_ label: String, before: String, after: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.subheadline.weight(.semibold))
            HStack {
                Text(before).foregroundStyle(.secondary)
                Image(systemName: "arrow.right").font(.caption).accessibilityHidden(true)
                Text(after).fontWeight(.semibold)
            }.monospacedDigit()
                .accessibilityLabel("Before \(before), after \(after)")
        }
    }

    private func distanceText(_ distance: Double?) -> String {
        (distance.map { Display.distance($0, unit: unit) + " " + unit.rawValue }) ?? "Unknown"
    }

    private func paceText(_ pace: Double?) -> String {
        pace.map { Display.time($0 * unit.meters) + " /" + unit.rawValue } ?? "—"
    }

    private func caloriesText(_ calories: Double?) -> String {
        calories.map { $0.formatted() + " kcal" } ?? "Unknown"
    }
}
