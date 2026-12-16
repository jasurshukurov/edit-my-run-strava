import CoreLocation
import HealthKit
import PaceCore
import SwiftUI

@MainActor
final class HealthAccess {
    let store = HKHealthStore()
    let workoutType = HKObjectType.workoutType()
    let routeType = HKSeriesType.workoutRoute()
    let heartType = HKQuantityType(.heartRate)
    let distanceType = HKQuantityType(.distanceWalkingRunning)
    let rideDistance = HKQuantityType(.distanceCycling)
    let swimDistance = HKQuantityType(.distanceSwimming)
    let energyType = HKQuantityType(.activeEnergyBurned)
    let heartUnit = HKUnit.count().unitDivided(by: .minute())
    private let ownPrefix = "pacefolio.revision."

    func available() throws {
        guard HKHealthStore.isHealthDataAvailable() else {
            throw WorkoutError.unsupported("Apple Health is unavailable on this device.")
        }
    }

    func requestRead(routes: Bool, heart: Bool) async throws {
        try available()
        var read: Set<HKObjectType> = [workoutType]
        if routes { read.insert(routeType) }
        if heart { read.insert(heartType) }
        try await store.requestAuthorization(toShare: [], read: read)
    }

    func recent(routes: Bool, heart: Bool) async throws -> [HKWorkout] {
        try await requestRead(routes: routes, heart: heart)
        let results = try await HKSampleQueryDescriptor(predicates: [.workout()],
                                                       sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
                                                       limit: 100).result(for: store)
        return results.filter(isExternal)
    }

    func isExternal(_ workout: HKWorkout) -> Bool {
        workout.sourceRevision.source.bundleIdentifier != Bundle.main.bundleIdentifier &&
            !((workout.metadata?[HKMetadataKeySyncIdentifier] as? String)?.hasPrefix(ownPrefix) ?? false)
    }

    func read(_ source: HKWorkout, routes: Bool, heart: Bool) async throws -> Workout {
        let sport = sport(from: source.workoutActivityType)
        var workout = Workout(sport: sport, title: "Health \(sport.rawValue.lowercased())", start: source.startDate,
                              end: source.endDate, durations: Durations(elapsed: source.endDate.timeIntervalSince(source.startDate), timer: source.duration),
                              distance: source.statistics(for: distance(for: sport))?.sumQuantity()?.doubleValue(for: .meter()),
                              calories: source.statistics(for: energyType)?.sumQuantity()?.doubleValue(for: .kilocalorie()))
        if workout.distance == nil { workout.distance = source.totalDistance?.doubleValue(for: .meter()) }
        if workout.calories == nil { workout.calories = source.totalEnergyBurned?.doubleValue(for: .kilocalorie()) }
        if let zone = source.metadata?[HKMetadataKeyTimeZone] as? String {
            workout.timeZoneOffset = TimeZone(identifier: zone)?.secondsFromGMT(for: source.startDate)
        }
        let related = HKQuery.predicateForObjects(from: source)
        if routes {
            let routes = try await HKSampleQueryDescriptor(predicates: [.workoutRoute(related)], sortDescriptors: [])
                .result(for: store)
            for (index, route) in routes.enumerated() {
                let points = try await locations(for: route)
                workout.samples += points.filter { CLLocationCoordinate2DIsValid($0.coordinate) }.map { location in
                    Sample(time: location.timestamp, latitude: location.coordinate.latitude,
                           longitude: location.coordinate.longitude,
                           altitude: location.verticalAccuracy >= 0 ? location.altitude : nil, segment: index)
                }
            }
        }
        if heart {
            let values = try await HKSampleQueryDescriptor(predicates: [.quantitySample(type: heartType, predicate: related)],
                                                          sortDescriptors: []).result(for: store)
            // Keep the streams independent so importing heart rate does not create holes in the route.
            let gps = workout.samples
            workout.samples = gps + values.map { Sample(time: $0.startDate, heartRate: $0.quantity.doubleValue(for: heartUnit), segment: -1) }
        }
        return workout
    }

    private func locations(for route: HKWorkoutRoute) async throws -> [CLLocation] {
        var locations: [CLLocation] = []
        for try await location in HKWorkoutRouteQueryDescriptor(route).results(for: store) {
            guard locations.count < 250_000 else { throw WorkoutError.unsupported("This Health route exceeds the local point limit.") }
            locations.append(location)
        }
        return locations
    }

    private func distance(for sport: Sport) -> HKQuantityType {
        if sport == .ride { return rideDistance }
        if sport == .swim { return swimDistance }
        return distanceType
    }

    func sport(from type: HKWorkoutActivityType) -> Sport {
        switch type {
        case .running: .run
        case .cycling: .ride
        case .walking: .walk
        case .swimming: .swim
        case .hiking: .hike
        default: .other
        }
    }

    private func type(from sport: Sport) -> HKWorkoutActivityType {
        switch sport {
        case .run: .running
        case .ride: .cycling
        case .walk: .walking
        case .swim: .swimming
        case .hike: .hiking
        case .other: .other
        }
    }

    func requestAutomaticWrites(_ streams: StreamSelection) async throws {
        try available()
        var types: Set<HKSampleType> = [workoutType, energyType, distanceType, rideDistance, swimDistance]
        if streams.heart { types.insert(heartType) }
        if streams.gps { types.insert(routeType) }
        try await store.requestAuthorization(toShare: types, read: [])
        guard store.authorizationStatus(for: workoutType) == .sharingAuthorized else {
            throw WorkoutError.unsupported("Allow workout writes in Apple Health or turn off Health export.")
        }
    }

    private static var activeWrites: Set<UUID> = []

    func write(_ revision: Revision, heart: Bool, includeRoute: Bool, prompt: Bool = true) async throws -> String {
        guard Self.activeWrites.insert(revision.id).inserted else {
            throw WorkoutError.unsupported("This version is already being saved. Check Health before retrying.")
        }
        defer { Self.activeWrites.remove(revision.id) }
        try available()
        let workout = revision.workout
        try HealthWrite.validate(workout, permissionsGranted: true)
        let syncID = ownPrefix + revision.id.uuidString
        let ledgerKey = "HealthWrite." + revision.id.uuidString
        if UserDefaults.standard.string(forKey: ledgerKey) == "saved" {
            return "This revision was already saved to Apple Health."
        }
        if UserDefaults.standard.string(forKey: ledgerKey) == "pending" {
            throw WorkoutError.unsupported("A prior write may have finished. Check Apple Health for this copy before sending another revision.")
        }
        guard let start = workout.start,
              let end = workout.end ?? (revision.kind == .manual ? workout.durations.reported.map { start.addingTimeInterval($0) } : nil),
              start < end else {
            throw WorkoutError.unsupported("A known start and end or full manual duration are required to save to Apple Health.")
        }
        var shares: Set<HKSampleType> = [workoutType]
        let distance = distance(for: workout.sport)
        if workout.distance != nil && workout.sport != .other { shares.insert(distance) }
        if workout.calories != nil { shares.insert(energyType) }
        let heartValues = heart ? workout.samples.compactMap { sample -> HKQuantitySample? in
            guard let time = sample.time, (start...end).contains(time), let value = sample.heartRate, value > 0 else { return nil }
            return HKQuantitySample(type: heartType, quantity: HKQuantity(unit: heartUnit, doubleValue: value), start: time, end: time)
        } : []
        if !heartValues.isEmpty { shares.insert(heartType) }
        let points = includeRoute ? workout.samples.filter { sample in
            if sample.positionOrigin != nil && sample.latitude == nil { return true }
            if sample.latitude == nil && sample.sourceRevision == nil && sample.segment != -1 { return true }
            return sample.latitude != nil && sample.longitude != nil && sample.time.map { (start...end).contains($0) } == true
        } : []
        if points.contains(where: { $0.latitude != nil }) { shares.insert(routeType) }

        if prompt { try await store.requestAuthorization(toShare: shares, read: []) }
        try HealthWrite.validate(workout, permissionsGranted: shares.allSatisfy {
            store.authorizationStatus(for: $0) == .sharingAuthorized
        })
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = type(from: workout.sport)
        configuration.locationType = points.isEmpty ? .unknown : .outdoor
        let builder = HKWorkoutBuilder(healthStore: store, configuration: configuration, device: nil)
        var samples: [HKSample] = heartValues.map { $0 }
        if let meters = workout.distance, shares.contains(distance) {
            samples.append(HKQuantitySample(type: distance, quantity: HKQuantity(unit: .meter(), doubleValue: meters), start: start, end: end))
        }
        if let calories = workout.calories {
            samples.append(HKQuantitySample(type: energyType, quantity: HKQuantity(unit: .kilocalorie(), doubleValue: calories), start: start, end: end))
        }
        let events = timerEvents(workout.events, start: start, end: end)
        UserDefaults.standard.set("pending", forKey: ledgerKey)
        do {
            try await builder.beginCollection(at: start)
            try await builder.addMetadata([HKMetadataKeySyncIdentifier: syncID, HKMetadataKeySyncVersion: 1])
            if !samples.isEmpty { try await builder.addSamples(samples) }
            if !events.isEmpty { try await builder.addWorkoutEvents(events) }
            try await builder.endCollection(at: end)
        } catch {
            builder.discardWorkout()
            UserDefaults.standard.removeObject(forKey: ledgerKey)
            throw WorkoutError.unsupported("Apple Health did not accept the workout data. Review permissions and try again.")
        }
        guard let saved = try await builder.finishWorkout() else {
            throw WorkoutError.unsupported("Apple Health returned no saved workout. Check Apple Health before retrying.")
        }
        UserDefaults.standard.set("saved", forKey: ledgerKey)
        if !points.isEmpty {
            do {
                for section in sections(points) {
                    let builder = HKWorkoutRouteBuilder(healthStore: store, device: nil)
                    for offset in stride(from: 0, to: section.count, by: 256) {
                        try await builder.insertRouteData(Array(section[offset..<min(offset + 256, section.count)]))
                    }
                    _ = try await builder.finishRoute(with: saved, metadata: nil)
                }
            } catch {
                return "Workout saved. Apple Health could not attach every route section. The workout will not be written again."
            }
        }
        return "Saved a copy to Apple Health."
    }

    private func timerEvents(_ events: [WorkoutEvent], start: Date, end: Date) -> [HKWorkoutEvent] {
        var result: [HKWorkoutEvent] = []
        var paused = false
        for event in events {
            guard event.kind == 0, let time = event.time, time > start, time < end else { continue }
            let isStop = [1, 4, 8, 9].contains(event.action ?? 255)
            if isStop && !paused {
                paused = true
                result.append(HKWorkoutEvent(type: .pause, dateInterval: DateInterval(start: time, duration: 0), metadata: nil))
            } else if event.action == 0 && paused {
                paused = false
                result.append(HKWorkoutEvent(type: .resume, dateInterval: DateInterval(start: time, duration: 0), metadata: nil))
            }
        }
        return result
    }

    private func sections(_ samples: [Sample]) -> [[CLLocation]] {
        var result: [[CLLocation]] = []
        var section: [CLLocation] = []
        var previous: Sample?
        for point in samples {
            guard let latitude = point.latitude, let longitude = point.longitude, let timestamp = point.time else {
                if !section.isEmpty { result.append(section); section = [] }
                previous = nil
                continue
            }
            let gap = previous?.time.map { timestamp.timeIntervalSince($0) } ?? 0
            if !section.isEmpty && (point.segment != previous?.segment || gap <= 0 || gap > 60) {
                result.append(section)
                section = []
            }
            section.append(CLLocation(coordinate: .init(latitude: latitude, longitude: longitude),
                                      altitude: point.altitude ?? 0, horizontalAccuracy: 0,
                                      verticalAccuracy: point.altitude == nil ? -1 : 0, timestamp: timestamp))
            previous = point
        }
        if !section.isEmpty { result.append(section) }
        return result
    }
}

struct HealthImportView: View {
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var access = HealthAccess()
    @State private var recent: [HKWorkout] = []
    @State private var selected: Set<UUID> = []
    @State private var routes = true
    @State private var heart = true
    @State private var busy = false
    @State private var result: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Request read access") {
                    Toggle("Workout routes", isOn: $routes).disabled(busy || !recent.isEmpty)
                    Toggle("Heart rate", isOn: $heart).disabled(busy || !recent.isEmpty)
                    Button("Find recent workouts", systemImage: "heart.text.square") { load() }.disabled(busy)
                    Text("Pacefolio reads workouts and the extra data you select. It can show the latest 100 authorized workouts.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if busy { ProgressView() }
                if let result { Text(result).font(.subheadline) }
                if !recent.isEmpty {
                    Section("Choose workouts") {
                        ForEach(recent, id: \.uuid) { workout in
                            Toggle(isOn: Binding(get: { selected.contains(workout.uuid) }, set: {
                                if $0 { selected.insert(workout.uuid) } else { selected.remove(workout.uuid) }
                            })) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(workout.startDate.formatted(date: .abbreviated, time: .shortened))
                                    Text(Display.time(workout.duration) + " · " + workout.sourceRevision.source.name)
                                        .foregroundStyle(.secondary).font(.caption)
                                }
                            }.disabled(busy)
                        }
                        Button("Import \(selected.count) selected", systemImage: "tray.and.arrow.down") { importSelected() }
                            .disabled(selected.isEmpty || busy)
                    }
                }
            }
            .navigationTitle("Apple Health import")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func load() {
        busy = true
        Task {
            defer { busy = false }
            do {
                recent = try await access.recent(routes: routes, heart: heart)
                selected = []
                result = recent.isEmpty ? "No readable workouts. Check Health permissions or add a workout in Apple Health." : nil
            } catch { result = "Could not read workouts. Check Health availability and access in Settings." }
        }
    }

    private func importSelected() {
        busy = true
        Task {
            defer { busy = false }
            guard let library = model.library else { result = "The library is unavailable."; return }
            var items: [ImportResult] = []
            for workout in recent where selected.contains(workout.uuid) {
                do {
                    let item = try await access.read(workout, routes: routes, heart: heart)
                    items.append(try await library.importWorkout(item, healthID: workout.uuid.uuidString))
                } catch {
                    items.append(ImportResult(name: workout.startDate.formatted(), status: .failed("Could not read the selected workout or its authorized samples.")))
                }
            }
            await model.refresh()
            dismiss()
            model.results = items
        }
    }
}

struct HealthWriteView: View {
    let revision: Revision
    @Environment(\.dismiss) private var dismiss
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @State private var access = HealthAccess()
    @State private var heart = true
    @State private var route = true
    @State private var busy = false
    @State private var result: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("One workout · Apple Health") {
                    if revision.reconstruction != nil {
                        Text("Your reconstructed map stays in Pacefolio. Only recorded route samples can be included.")
                            .font(.footnote)
                    }
                    Text(revision.workout.title)
                    if let start = revision.workout.start { Text(start.formatted()) }
                    if let distance = revision.workout.distance {
                        LabeledContent("Distance", value: Display.distance(distance, unit: unit) + " " + unit.rawValue)
                    }
                    if let seconds = revision.workout.durations.reported ?? revision.workout.durations.elapsed {
                        LabeledContent("Full duration", value: Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond)))
                    }
                    Text("This creates a separate workout. If the original is already in Health, totals may count both.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Toggle("Include recorded heart rate", isOn: $heart)
                        .disabled(!revision.workout.samples.contains { $0.heartRate != nil })
                    if revision.workout.editedPositions > 0 {
                        Text(FIT.positionWarning).font(.footnote)
                    }
                    Toggle(revision.workout.editedPositions > 0 ? "Include edited route" : "Include recorded route", isOn: $route)
                        .disabled(!revision.workout.samples.contains { $0.latitude != nil && $0.longitude != nil })
                    Text("Health can receive the workout summary, available timer events, and the selected samples. This copy omits splits, cadence, power, measured speed and notes.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button("Authorize and save copy", systemImage: "heart.text.square") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do { result = try await access.write(revision, heart: heart, includeRoute: route) }
                        catch let error as WorkoutError { result = error.localizedDescription }
                        catch { result = "Could not confirm the Apple Health write. Check your Health permissions and existing workouts." }
                    }
                }.disabled(busy)
                if let result { Text(result).font(.subheadline) }
            }
            .navigationTitle("Save to Apple Health")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.disabled(busy) } }
        }
    }
}
