import SwiftUI

/// Independent apps receive only the Health samples or local files the user shares.
struct BridgeGuide: View {
    var body: some View {
        Section {
            NavigationLink {
                BridgeSetup()
            } label: {
                Label("Set up a companion app", systemImage: "arrow.triangle.branch")
            }
        } header: {
            Text("More ways to sync")
        } footer: {
            Text("Use one route to Strava to avoid duplicate workouts. Each companion requires its own setup.")
        }
    }
}

private struct BridgeSetup: View {
    enum Service: String, CaseIterable {
        case workoutPort = "WorkoutPort", runGap = "RunGap", fitnessSyncer = "FitnessSyncer"

        var usesHealth: Bool { self != .fitnessSyncer }
        var steps: [String] {
            switch self {
            case .workoutPort:
                return [
                    "In Pacefolio, open Connections → Automatic export and choose Apple Health. Select what to share, or save individual workouts to Health from Export.",
                    "Connect Strava in WorkoutPort and allow access to the Health data you want to share.",
                    "Filter by the Pacefolio source and your sport. Preview the matches before enabling background sync."
                ]
            case .runGap:
                return [
                    "Save a workout to Apple Health from Export, or enable Apple Health in Pacefolio’s Automatic export settings.",
                    "In RunGap’s Accounts & Settings, enable Health import. Set Health as the source and Strava as the destination.",
                    "Choose a short lookback period in Auto Sharing. Keep Ask before sharing on while testing. A Swag Bag subscription is required for Auto Sharing."
                ]
            case .fitnessSyncer:
                return [
                    "In Pacefolio, open Connections → Automatic export. Enable Automatic FIT export and use the local Outbox. Select the sensors to share, then save your settings.",
                    "In FitnessSyncer, choose Upload → Choose a Folder → Watch for New Files. Select On My iPhone → Pacefolio → Outbox.",
                    "Connect Strava as a destination in FitnessSyncer. Check filters, scheduling and privacy. FitnessSyncer receives the files in its own account."
                ]
            }
        }
        var docs: URL {
            switch self {
            case .workoutPort: URL(string: "https://apps.apple.com/us/app/workoutport-sync-to-strava/id6779691091")!
            case .runGap: URL(string: "https://rungap.zendesk.com/hc/en-us/articles/115004348594-Using-Auto-Sharing-with-RunGap")!
            case .fitnessSyncer: URL(string: "https://www.fitnesssyncer.com/support/fitnesssyncer-app")!
            }
        }
    }

    @State private var service = Service.workoutPort
    var body: some View {
        List {
            Section {
                Picker("Companion", selection: $service) {
                    ForEach(Service.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                VStack(alignment: .leading, spacing: 12) {
                    Label("Pacefolio", systemImage: "point.topleft.down.to.point.bottomright.curvepath.fill")
                        .font(.headline).foregroundStyle(Theme.peach)
                    Label(service.usesHealth ? "Apple Health" : "Local FIT outbox",
                          systemImage: service.usesHealth ? "heart.text.square" : "folder")
                    Label(service.rawValue, systemImage: "arrow.triangle.2.circlepath")
                    Label("Strava", systemImage: "flag.checkered")
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(.white).padding(18)
                    .background(Theme.navy, in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityElement(children: .combine)
                    .listRowInsets(EdgeInsets(top: 10, leading: 0, bottom: 0, trailing: 0))
                    .listRowBackground(Color.clear)
            }
            Section("Set up \(service.rawValue)") {
                ForEach(Array(service.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 10) {
                        Text("\(index + 1)").font(.headline.monospacedDigit()).foregroundStyle(Theme.accent)
                        Text(step)
                    }.padding(.vertical, 4).accessibilityElement(children: .combine)
                }
                NavigationLink { AutomaticExportView() } label: {
                    Label("Configure automatic export", systemImage: "arrow.up.forward.app")
                }
                Link(destination: service.docs) {
                    Label(service == .workoutPort ? "View WorkoutPort in the App Store" : "Read \(service.rawValue) instructions",
                          systemImage: "arrow.up.right.square")
                }
                if service == .fitnessSyncer {
                    Link("FitnessSyncer’s Strava instructions", destination: URL(string: "https://www.fitnesssyncer.com/support/strava")!)
                }
            }
            Section("Try one workout first") {
                Text("Rules apply to future saves. Review pending exports in the Outbox before checking the companion app.")
                if service.usesHealth {
                    Text("Strava’s Apple Health switch skips workouts saved by other apps. The companion handles the upload. A second Health copy can affect your totals.")
                } else {
                    Text("Only monitor your Outbox. The Uploads folder contains temporary files for manual website uploads.")
                }
                Text("Check the account, visibility, distance and route in Strava. If the original is there already, a correction may be rejected as a duplicate.")
                Text("Background timing depends on iOS and the companion’s plan. Pacefolio cannot verify delivery or change the other app’s settings.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.navigationTitle("Companion setup").navigationBarTitleDisplayMode(.inline)
    }
}
