import SwiftUI
import PaceCore

struct HelpTip: View {
    let title: String
    let detail: String
    @State private var showing = false
    @Environment(\.dynamicTypeSize) private var typeSize

    init(_ title: String, _ detail: String) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        Button { showing = true } label: {
            Image(systemName: "questionmark.circle")
                .font(.body.weight(.medium)).foregroundStyle(Theme.accent)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Help with \(title)")
        .popover(isPresented: $showing) {
            Group {
                if typeSize.isAccessibilitySize {
                    ScrollView { explanation }
                } else {
                    ViewThatFits(in: .vertical) {
                        explanation.fixedSize(horizontal: false, vertical: true)
                        ScrollView { explanation }
                    }.frame(idealWidth: 305, maxWidth: 320)
                }
            }
            .presentationCompactAdaptation(typeSize.isAccessibilitySize ? .sheet : .popover)
            .presentationDragIndicator(typeSize.isAccessibilitySize ? .visible : .hidden)
        }
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(detail).font(.body)
            Button("Got it") { showing = false }
                .font(.body.weight(.semibold)).buttonStyle(.bordered)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .textCase(nil).foregroundStyle(.primary).padding(20)
    }
}

struct TipHeading: View {
    let title: String
    let detail: String

    init(_ title: String, _ detail: String) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        HStack {
            Text(title).accessibilityAddTraits(.isHeader)
            Spacer()
            HelpTip(title, detail).padding(.trailing, -11)
        }.padding(.vertical, -6)
    }
}

enum Lesson: String, Identifiable, CaseIterable {
    case distance, recovery, gps

    var id: Self { self }
    var scenario: Demo.Scenario { self == .recovery ? .partial : .full }

    var title: String {
        switch self {
        case .distance: "The distance is wrong"
        case .recovery: "My watch stopped early"
        case .gps: "The map looks wrong"
        }
    }

    var icon: String {
        switch self {
        case .distance: "ruler"
        case .recovery: "figure.walk.motion"
        case .gps: "map"
        }
    }

    var instruction: String {
        switch self {
        case .distance: "Keep the full recording. Change the distance and check your new pace."
        case .recovery: "Try a distance estimate from sample steps. Save the full workout separately."
        case .gps: "Select a point on the route, move or remove it, then review the change."
        }
    }
}

struct QuickGuide: View {
    enum Action {
        case lesson(Lesson), files, health, connections
    }

    let choose: (Action) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("What needs fixing?")
                        .font(.system(.title, design: .serif, weight: .bold)).accessibilityAddTraits(.isHeader)
                    Text("Practice on a sample run in your library. Your own workouts stay untouched.")
                        .foregroundStyle(.secondary).font(.subheadline)
                    Panel {
                        VStack(spacing: 12) {
                            ForEach(Lesson.allCases) { lesson in
                                if lesson != .distance { Divider() }
                                Button { choose(.lesson(lesson)) } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: lesson.icon).font(.title3)
                                            .foregroundStyle(Theme.accent).frame(width: 28).accessibilityHidden(true)
                                        VStack(alignment: .leading, spacing: 5) {
                                            Text(lesson.title).font(.headline)
                                            Text(lesson.instruction).font(.subheadline).foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                    }.contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).accessibilityIdentifier("guide." + lesson.rawValue)
                                .accessibilityHint("Opens a practice workout.")
                            }
                        }
                    }
                    Text("Use your own workout").font(.headline).accessibilityAddTraits(.isHeader)
                    Panel {
                        VStack(alignment: .leading, spacing: 4) {
                            Button("Import from Files", systemImage: "folder") { choose(.files) }.frame(minHeight: 44)
                            Divider()
                            Button("Import from Apple Health", systemImage: "heart") { choose(.health) }.frame(minHeight: 44)
                        }
                    }
                    Text("Common questions").font(.headline).accessibilityAddTraits(.isHeader)
                    Panel {
                        VStack(alignment: .leading, spacing: 12) {
                            answer("What if my map is missing?", "Open a workout and tap Add route. Search or use the location arrow to find your start. Tap your starting spot and each turn on the map. Snap to roads starts on. Choose Straight lines to connect taps directly. You can also reuse another workout or import GPX. For a partial run choose Complete route and tap beyond the last recorded point. Export Reconstructed GPX for the untimed path.")
                            Divider()
                            answer("Where do I find my original?", "Open the workout and tap the clock at the top. Choose Original recording to inspect or export the source again. Save as copy keeps your earlier versions here.")
                            Divider()
                            answer("How do I send it to Strava?", "Open the saved copy and tap Export. For a corrected Garmin file, choose Edited FIT when available. Tap Strava to review the steps and finish on the website. Check for an existing activity first.")
                            Divider()
                            answer("Can I trim or merge recordings?", "Open a recording and tap the clock. Choose Trim timeline to keep part of it or Merge recordings to compare two devices. Check the preview before you save.")
                            Divider()
                            answer("Can I change miles to kilometers?", "Open the three dots in the library and choose your distance unit. This changes how you enter and see distances.")
                            Divider()
                            Button("Explore connections", systemImage: "link") { choose(.connections) }.frame(minHeight: 44)
                        }
                    }
                }.padding(20)
            }
            .background(Theme.canvas.ignoresSafeArea())
            .navigationTitle("Quick guide").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func answer(_ title: String, _ text: String) -> some View {
        DisclosureGroup {
            Text(text).font(.subheadline).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        } label: { Text(title).font(.subheadline.weight(.semibold)).frame(minHeight: 44) }
    }
}
