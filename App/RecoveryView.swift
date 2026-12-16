import Charts
import HealthKit
import PaceCore
import SwiftUI

struct RecoveryView: View {
    let recording: Workout
    let demo: Bool
    let accept: (PhoneRecovery) -> Void
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @Environment(\.dismiss) private var dismiss
    @State private var start: Date
    @State private var end: Date
    @State private var sources: [Source] = []
    @State private var selected = 0
    @State private var busy = false
    @State private var error: String?
    @State private var bySteps = false
    @State private var length = ""
    @State private var confirming = false

    private struct Source {
        let name: String
        let evidence: MovementEvidence
    }

    init(recording: Workout, demo: Bool, accept: @escaping (PhoneRecovery) -> Void) {
        self.recording = recording
        self.demo = demo
        self.accept = accept
        let anchor = recording.start ?? Date().addingTimeInterval(-3600)
        _start = State(initialValue: anchor)
        _end = State(initialValue: max(anchor.addingTimeInterval(3600),
                                       recording.end?.addingTimeInterval(1800) ?? anchor))
    }

    private var evidence: MovementEvidence? {
        guard sources.indices.contains(selected) else { return nil }
        return sources[selected].evidence
    }

    private var estimate: PhoneRecovery? {
        guard let evidence else { return nil }
        if bySteps {
            guard let cm = try? Double(length, format: .number.grouping(.never), lenient: false) else { return nil }
            return try? evidence.estimate(stepLengthMeters: cm / 100, synthetic: demo)
        }
        return try? evidence.estimate(synthetic: demo)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if demo {
                        Label("Example data only", systemImage: "testtube.2")
                        Text("Try a synthetic record of 32 minutes of movement. Apple Health stays closed.")
                    } else {
                        Text("Choose the full run window. Walking and running are combined, so leave out unrelated walks.")
                    }
                    DatePicker("From", selection: $start)
                    DatePicker("To", selection: $end)
                    if let stop = recording.end {
                        LabeledContent("Recording ended", value: stop.formatted(date: .omitted, time: .standard))
                    }
                    Button(demo ? "Show example history" : "Read iPhone history",
                           systemImage: "iphone.gen3") {
                        Task { await load() }
                    }.accessibilityIdentifier("recovery.read")
                } header: { Text("Search window") }
                footer: {
                    Text("This window only selects samples. Enter the actual duration yourself or leave it unknown.")
                }.disabled(busy)
                if busy { ProgressView("Reading movement history") }
                if let error { Label(error, systemImage: "exclamationmark.circle") }
                if let evidence {
                    sourcePicker
                    totals(evidence)
                    estimation(evidence)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Recover from iPhone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onChange(of: start) { clear() }
            .onChange(of: end) { clear() }
            .onChange(of: selected) {
                length = ""
                bySteps = (evidence?.total(.meters) ?? 0) <= 0
            }
            .confirmationDialog("Replace the distance?", isPresented: $confirming, titleVisibility: .visible) {
                if let estimate {
                    Button("Use \(distance(estimate.distanceMeters))") {
                        accept(estimate)
                        dismiss()
                    }
                }
            } message: {
                Text("This estimate replaces the whole distance. Your start and duration stay as entered. No GPS or sensor samples are created.")
            }
        }
    }

    private var sourcePicker: some View {
        Section {
            if sources.count > 1 {
                Picker("iPhone source", selection: $selected) {
                    ForEach(sources.indices, id: \.self) { index in
                        Text("\(sources[index].name) · \(index + 1)").tag(index)
                    }
                }
            } else if let source = sources.first {
                Label(source.name, systemImage: "iphone")
            }
            Text("The phone and original recording may overlap. Their totals are never added together.")
                .font(.footnote).foregroundStyle(.secondary)
        } header: {
            TipHeading("One device", "Pick the phone you carried during the run. Review the time window so a walk before or after the run doesn’t inflate the estimate. Steps can help estimate distance, but they can’t recover the route.")
        }
    }

    private func totals(_ data: MovementEvidence) -> some View {
        Section("Movement evidence") {
            if let original = recording.distance { LabeledContent("Original recording", value: distance(original)) }
            LabeledContent("Phone steps", value: data.total(.steps).map(steps) ?? "Unavailable")
            LabeledContent("Walk + run", value: data.total(.meters).map(distance) ?? "Unavailable")
            if let stop = recording.end, stop >= start, stop < end {
                LabeledContent("Steps after recording", value: data.total(.steps, after: stop).map(steps) ?? "Unavailable")
            }
            if !data.samples.isEmpty {
                Chart {
                    ForEach(Array(data.samples.enumerated()), id: \.offset) { _, sample in
                        RectangleMark(xStart: .value("From", sample.start), xEnd: .value("To", sample.end),
                                      y: .value("Evidence", sample.metric == .steps ? "Steps" : "Distance"), height: .fixed(13))
                            .foregroundStyle(Theme.accent)
                    }
                    if let stop = recording.end, stop >= data.start, stop <= data.end {
                        RuleMark(x: .value("Recording ended", stop)).foregroundStyle(.primary)
                    }
                }
                .chartXScale(domain: data.start...data.end)
                .frame(height: 94)
                .accessibilityLabel("Time intervals with phone data")
                Text("Bars show phone coverage. A vertical line marks the recording end when it falls inside this window.")
                    .font(.footnote).foregroundStyle(.secondary)
                DisclosureGroup("Check sample times") {
                    ForEach(Array(data.samples.prefix(100).enumerated()), id: \.offset) { _, point in
                        LabeledContent {
                            Text(point.metric == .steps ? "\(steps(point.amount)) steps" : distance(point.amount))
                                .monospacedDigit()
                        } label: {
                            Text(point.start.formatted(date: .omitted, time: .standard) + " – " + point.end.formatted(date: .omitted, time: .standard))
                        }.font(.footnote)
                    }
                    if data.samples.count > 100 {
                        Text("Showing the first 100 samples. Narrow the window to inspect later samples.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            if data.excluded > 0 {
                Text("\(data.excluded) overlapping, incomplete or invalid samples left out. Widen the window if it cuts through a sample.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Text("Only whole samples count. Gaps or walking can make the estimate too low or too high.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func estimation(_ data: MovementEvidence) -> some View {
        Section("Full distance estimate") {
            if (data.total(.steps) ?? 0) > 0 {
                if (data.total(.meters) ?? 0) > 0 {
                    Toggle("Calculate from steps instead", isOn: $bySteps)
                }
                if bySteps {
                    TextField("Your average step length in cm", text: $length).keyboardType(.decimalPad)
                    Text("Use the distance of one step. Leave blank if unknown.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let estimate {
                LabeledContent("Estimate", value: distance(estimate.distanceMeters))
                    .font(.headline).monospacedDigit()
                Button("Review distance", systemImage: "checkmark.circle") { confirming = true }
                    .accessibilityIdentifier("recovery.confirm")
            } else {
                Text("No estimate yet. Check your window and the available samples.")
            }
        }
    }

    private func distance(_ value: Double) -> String {
        Display.distance(value, unit: unit) + " " + unit.rawValue
    }

    private func steps(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)))
    }

    private func clear() {
        sources = []
        selected = 0
        length = ""
        bySteps = false
        error = nil
    }

    @MainActor
    private func load() async {
        guard !busy else { return }
        clear()
        busy = true
        defer { busy = false }
        do {
            _ = try MovementEvidence(start: start, end: end, samples: [])
            if demo {
                let sample = MovementEvidence.demonstration(start: recording.start ?? start)
                sources = [Source(name: "Example iPhone", evidence: try MovementEvidence(start: start, end: end, samples: sample))]
            } else {
                sources = try await readPhones()
            }
            bySteps = (evidence?.total(.meters) ?? 0) <= 0
            if sources.isEmpty {
                error = "No readable iPhone samples. Try a wider window or check Steps and Walking + Running Distance in Health permissions. Watch and third-party sources are excluded."
            }
        } catch let failure as WorkoutError { error = failure.localizedDescription }
        catch { self.error = "Could not read phone movement. Unlock your device and check your Health permissions." }
    }

    @MainActor
    private func readPhones() async throws -> [Source] {
        let health = HealthAccess()
        try health.available()
        let stepType = HKQuantityType(.stepCount)
        let distanceType = HKQuantityType(.distanceWalkingRunning)
        try await health.store.requestAuthorization(toShare: [], read: [stepType, distanceType])
        let window = HKQuery.predicateForSamples(withStart: start, end: end, options: [])
        var names: [String: String] = [:]
        var samples: [String: [MovementSample]] = [:]
        for type in [stepType, distanceType] {
            let result = try await HKSampleQueryDescriptor(predicates: [.quantitySample(type: type, predicate: window)],
                                                           sortDescriptors: [], limit: 10_001).result(for: health.store)
            guard result.count < 10_001 else { throw WorkoutError.invalid("Too many samples. Choose a shorter window.") }
            for sample in result {
                let revision = sample.sourceRevision
                let source = revision.source
                let product = revision.productType ?? sample.device?.model ?? ""
                guard source.bundleIdentifier.hasPrefix("com.apple."),
                      product.lowercased().hasPrefix("iphone"),
                      (sample.metadata?[HKMetadataKeyWasUserEntered] as? NSNumber)?.boolValue != true else { continue }
                names[source.bundleIdentifier] = source.name
                let steps = type == stepType
                let value = sample.quantity.doubleValue(for: steps ? .count() : .meter())
                let movement = MovementSample(steps ? .steps : .meters, start: sample.startDate,
                                              end: sample.endDate, amount: value)
                samples[source.bundleIdentifier, default: []].append(movement)
            }
        }
        return try samples.keys.sorted().map { key in
            Source(name: names[key] ?? "iPhone",
                   evidence: try MovementEvidence(start: start, end: end, samples: samples[key] ?? []))
        }
    }
}
