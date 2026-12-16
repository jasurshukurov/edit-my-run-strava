import MapKit
import PaceCore
import SwiftUI

/// Indexes the source sample, so a selection never refers to the wrong sensor row.
struct RouteShape {
    struct Point {
        let index: Int
        let coordinate: CLLocationCoordinate2D
    }

    private(set) var points: [Point] = []
    private(set) var sections: [Range<Int>] = []

    init(_ route: ReconstructedRoute) {
        points.reserveCapacity(route.count)
        for section in route.sections {
            let first = points.count
            for point in section {
                points.append(Point(index: points.count, coordinate: .init(latitude: point.latitude, longitude: point.longitude)))
            }
            if first < points.count { sections.append(first..<points.count) }
        }
    }

    init(_ samples: [Sample]) {
        var first = 0
        var previous: Sample?
        for (i, sample) in samples.enumerated() {
            if sample.positionOrigin == nil && sample.latitude == nil && sample.longitude == nil &&
                (sample.sourceRevision != nil || sample.segment == -1) { continue }
            let gap = sample.time.flatMap { time in previous?.time.map { time.timeIntervalSince($0) } }
            if sample.latitude == nil || sample.longitude == nil || sample.segment != previous?.segment ||
                gap.map({ $0 > 60 || $0 <= 0 }) == true {
                if first < points.count { sections.append(first..<points.count) }
                first = points.count
            }
            if let lat = sample.latitude, let lon = sample.longitude {
                points.append(Point(index: i, coordinate: .init(latitude: lat, longitude: lon)))
            }
            previous = sample
        }
        if first < points.count { sections.append(first..<points.count) }
    }

    func closest(to coordinate: CLLocationCoordinate2D) -> Int? {
        let aspect = cos(coordinate.latitude * .pi / 180)
        var smallest = Double.infinity
        var result: Int?
        for (index, point) in points.enumerated() {
            let delta = abs(point.coordinate.longitude - coordinate.longitude)
            let dx = min(delta, 360 - delta) * aspect
            let dy = point.coordinate.latitude - coordinate.latitude
            let distance = dx * dx + dy * dy
            if distance < smallest {
                smallest = distance
                result = index
            }
        }
        return result
    }
}

struct RouteLines: MapContent {
    let route: RouteShape
    var selection: Range<Int>?

    var body: some MapContent {
        ForEach(route.sections.indices, id: \.self) { index in
            let section = route.sections[index]
            if section.count > 1 {
                MapPolyline(coordinates: route.points[section].map(\.coordinate)).stroke(Theme.accent, lineWidth: 4)
            } else {
                Annotation("Isolated point", coordinate: route.points[section.lowerBound].coordinate) {
                    Circle().fill(Theme.accent).frame(width: 8, height: 8)
                }
            }
            if let selection, selection.clamped(to: section).count > 1 {
                MapPolyline(coordinates: route.points[selection.clamped(to: section)].map(\.coordinate))
                    .stroke(.blue, lineWidth: 6)
            }
        }
    }
}

private struct Projection {
    let center: CLLocationCoordinate2D
    let size: CGSize
    let aspect: Double
    let scale: Double

    init(route: RouteShape, size: CGSize) {
        self.size = size
        let origin = route.points.first?.coordinate.longitude ?? 0
        var west = origin, east = origin, south = 90.0, north = -90.0
        for p in route.points {
            let lon = origin + (p.coordinate.longitude - origin).remainder(dividingBy: 360)
            west = min(west, lon)
            east = max(east, lon)
            south = min(south, p.coordinate.latitude)
            north = max(north, p.coordinate.latitude)
        }
        center = .init(latitude: (south + north) / 2, longitude: (east + west) / 2)
        aspect = max(0.01, cos(center.latitude * .pi / 180))
        scale = min(max(1, size.height - 40) / max(0.0005, north - south),
                    max(1, size.width - 40) / max(0.0005, (east - west) * aspect))
    }

    func project(_ p: CLLocationCoordinate2D) -> CGPoint {
        CGPoint(x: size.width / 2 + (p.longitude - center.longitude).remainder(dividingBy: 360) * aspect * scale,
                y: size.height / 2 - (p.latitude - center.latitude) * scale)
    }

    func unproject(_ p: CGPoint) -> CLLocationCoordinate2D {
        let lon = center.longitude + (p.x - size.width / 2) / aspect / scale
        return .init(latitude: center.latitude - (p.y - size.height / 2) / scale,
                     longitude: lon.remainder(dividingBy: 360))
    }
}

struct RoutePlot: View {
    let route: RouteShape
    var selection: Range<Int>?
    var focused: Int?
    var onTap: ((CLLocationCoordinate2D) -> Void)?

    var body: some View {
        GeometryReader { geometry in
            let projection = Projection(route: route, size: geometry.size)
            Canvas { context, size in
                var grid = Path()
                for x in stride(from: 12.0, to: size.width, by: 20) {
                    for y in stride(from: 12.0, to: size.height, by: 20) {
                        grid.addEllipse(in: CGRect(x: x, y: y, width: 1.6, height: 1.6))
                    }
                }
                context.fill(grid, with: .color(.white.opacity(0.17)))
                func dot(_ index: Int, radius: CGFloat, color: Color) {
                    let p = projection.project(route.points[index].coordinate)
                    let bounds = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
                    context.fill(Path(ellipseIn: bounds), with: .color(color))
                }
                func draw(_ range: Range<Int>, color: Color, width: CGFloat) {
                    guard let start = range.first, let last = range.last else { return }
                    var line = Path()
                    line.move(to: projection.project(route.points[start].coordinate))
                    for index in range.dropFirst() { line.addLine(to: projection.project(route.points[index].coordinate)) }
                    context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                    dot(start, radius: 4, color: .white)
                    dot(last, radius: 4, color: color)
                }
                for range in route.sections {
                    draw(range, color: Theme.peach, width: 3)
                    if let selection { draw(selection.clamped(to: range), color: .cyan, width: 5) }
                }
                if let focused, route.points.indices.contains(focused) {
                    dot(focused, radius: 10, color: .white)
                    dot(focused, radius: 7, color: .blue)
                }
            }
            .background(Theme.navy)
            .contentShape(Rectangle())
            .onTapGesture { location in onTap?(projection.unproject(location)) }
        }
    }
}

struct RouteEditor: View {
    let entry: LibraryEntry
    let revision: Revision
    let didSave: (LibraryEntry) -> Void
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @State private var changes: [RouteChange] = []
    @State private var draft: Draft?
    @State private var before: Draft?
    @State private var moving = false
    @State private var selectingFrom: Int?
    @State private var focused = 0
    @State private var showMap = false
    @State private var showBefore = false
    @State private var camera: MapCameraPosition = .automatic
    @State private var saving = false
    @State private var issue: String?

    private struct Draft {
        let revision: Revision
        let shape: RouteShape
        let jumps: [Int]
        let meters: Double?

        init(_ revision: Revision) {
            self.revision = revision
            shape = RouteShape(revision.workout.samples)
            jumps = Editing.suspectPositions(revision.workout)
            let sections = Editing.gpsSections(revision.workout)
            meters = sections.isEmpty ? nil : sections.reduce(0) { $0 + $1.meters }
        }
    }

    private var selection: Range<Int>? {
        guard let start = selectingFrom else { return nil }
        return min(start, focused)..<(max(start, focused) + 1)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let before, let draft, draft.shape.points.indices.contains(focused) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            if !changes.isEmpty {
                                Picker("Compare route", selection: $showBefore) {
                                    Text("Before").tag(true)
                                    Text("After").tag(false)
                                }.pickerStyle(.segmented).frame(maxWidth: 210)
                            } else {
                                Text("\(draft.shape.points.count) positions").font(.headline)
                            }
                            Spacer()
                            Button(showMap ? "Offline" : "Map", systemImage: showMap ? "chart.xyaxis.line" : "map") {
                                camera = .automatic
                                showMap.toggle()
                            }
                            HelpTip("GPS fixes", "Use Move for a point you can place reliably. Use Remove to leave a gap where the position is unknown. Check Before and After, then save a copy. To change the distance too, open the clock menu on the saved workout.")
                        }
                        graph(showBefore ? before.shape : draft.shape)
                        if showBefore {
                            Text("This is the version you opened. Choose After to keep editing.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        } else {
                            pointTools(draft)
                        }
                        comparison(before, draft)
                    }
                    .padding(16)
                } else { ProgressView("Preparing route").padding() }
            }
            .background(Theme.canvas)
            .navigationTitle("Fix GPS")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Undo", systemImage: "arrow.uturn.backward") { apply(Array(changes.dropLast())) }
                        .accessibilityIdentifier("route.undo").disabled(changes.isEmpty)
                    Button("Reset") { apply([]) }.disabled(changes.isEmpty)
                }
            }
            .safeAreaInset(edge: .bottom) {
                PrimaryButton(title: "Save as copy", icon: "square.on.square") { save() }
                    .accessibilityIdentifier("route.save")
                    .disabled(changes.isEmpty || showBefore || saving)
                    .padding(16).background(.regularMaterial)
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving || !changes.isEmpty)
            .task {
                guard before == nil else { return }
                let initial = Draft(revision)
                before = initial
                draft = initial
                if let jump = initial.jumps.first { focus(jump, in: initial.shape) }
            }
            .alert("Route change unavailable", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(issue ?? "") }
        }
    }

    private func graph(_ shape: RouteShape) -> some View {
        Group {
            if showMap {
                MapReader { proxy in
                    Map(position: $camera, interactionModes: [.pan, .zoom]) {
                        RouteLines(route: shape, selection: showBefore ? nil : selection)
                        if !showBefore, shape.points.indices.contains(focused) {
                            Annotation("Selected point", coordinate: shape.points[focused].coordinate) {
                                Circle().fill(.blue).frame(width: 18, height: 18)
                                    .overlay(Circle().stroke(.white, lineWidth: 3))
                            }
                        }
                    }
                    .simultaneousGesture(SpatialTapGesture().onEnded { value in
                        if let location = proxy.convert(value.location, from: .local) { tap(location) }
                    })
                }
            } else {
                RoutePlot(route: shape, selection: showBefore ? nil : selection,
                          focused: showBefore ? nil : focused, onTap: tap)
            }
        }
        .frame(height: 244).clipShape(RoundedRectangle(cornerRadius: 20))
        .accessibilityLabel("\(showBefore ? "Before" : "Current") route with \(shape.points.count) points in \(shape.sections.count) sections")
    }

    private func pointTools(_ draft: Draft) -> some View {
        let points = draft.shape.points
        let point = points[focused]
        let time = draft.revision.workout.samples[point.index].time
        return VStack(alignment: .leading, spacing: 10) {
            if !draft.jumps.isEmpty && !moving && selection == nil {
                Button("Review GPS jumps (\(draft.jumps.count))", systemImage: "waveform.path.ecg") {
                    if let next = draft.jumps.first(where: { $0 > point.index }) ?? draft.jumps.first {
                        focus(next, in: draft.shape)
                    }
                }.buttonStyle(.bordered)
            }
            Text(moving ? "Tap the correct location or nudge the point below." :
                    selection != nil ? "Tap the last position in the range or use the slider." :
                    "Tap the route or use the slider to choose a position.")
                .font(.subheadline).foregroundStyle(.secondary)
            Panel {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Point \(focused + 1) of \(points.count)").font(.headline)
                        Spacer()
                        if let time { Text(time.formatted(date: .omitted, time: .standard)).monospacedDigit().font(.subheadline) }
                    }
                    if draft.jumps.contains(point.index) {
                        Label("Possible GPS jump", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    }
                    if moving {
                        nudges(point.coordinate)
                    } else {
                        if points.count > 1 {
                            HStack {
                                Button("Previous point", systemImage: "chevron.left") { choose(focused - 1) }
                                    .labelStyle(.iconOnly).disabled(focused == 0)
                                Slider(value: Binding(get: { Double(focused) }, set: { choose(Int($0.rounded())) }),
                                       in: 0...Double(points.count - 1), step: 1)
                                    .accessibilityLabel("GPS position")
                                    .accessibilityValue("Point \(focused + 1) of \(points.count)")
                                Button("Next point", systemImage: "chevron.right") { choose(focused + 1) }
                                    .labelStyle(.iconOnly).disabled(focused + 1 == points.count)
                            }
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack { actions(draft) }
                            VStack(alignment: .leading) { actions(draft) }
                        }.buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func actions(_ draft: Draft) -> some View {
        if selection == nil {
            Button("Move") { moving = true }
            Button("Select range") { selectingFrom = focused }.disabled(draft.shape.points.count < 3)
        } else {
            Button("Clear range") { selectingFrom = nil }
        }
        let span = selection ?? focused..<(focused + 1)
        Button(span.count == 1 ? "Remove" : "Remove \(span.count)", role: .destructive) {
            let points = draft.shape.points
            let samples = points[span.lowerBound].index...points[span.upperBound - 1].index
            apply(changes + [.exclude(samples)])
        }
        .accessibilityIdentifier("route.remove")
        .disabled(span.count == draft.shape.points.count)
    }

    private func nudges(_ location: CLLocationCoordinate2D) -> some View {
        VStack(alignment: .leading) {
            Text("Move 5 m at a time").font(.caption).foregroundStyle(.secondary)
            HStack {
                ForEach(["north", "east", "south", "west"], id: \.self) { direction in
                    let icon = ["north":"up", "east":"right", "south":"down", "west":"left"][direction] ?? "up"
                    Button("Move 5 meters \(direction)", systemImage: "arrow." + icon) {
                        let lat = 5 / 111_320.0
                        let lon = lat / max(0.01, cos(location.latitude * .pi / 180))
                        let y = direction == "north" ? lat : direction == "south" ? -lat : 0
                        let x = direction == "east" ? lon : direction == "west" ? -lon : 0
                        tap(.init(latitude: location.latitude + y, longitude: (location.longitude + x).remainder(dividingBy: 360)), keepMoving: true)
                    }.labelStyle(.iconOnly).buttonStyle(.bordered)
                }
            }
            Button("Done moving") { moving = false }
        }
    }

    private func comparison(_ before: Draft, _ draft: Draft) -> some View {
        Panel {
            VStack(alignment: .leading, spacing: 9) {
                Text("Distance preview").font(.headline)
                LabeledContent("GPS before", value: distance(before.meters))
                LabeledContent("GPS after", value: distance(draft.meters))
                LabeledContent("Workout total", value: distance(revision.workout.distance))
                LabeledContent("Gaps", value: String(max(0, draft.shape.sections.count - 1)))
                Text("GPS lengths count continuous timed sections only. Removing positions leaves gaps. Timestamps, sensors and the workout total stay unchanged.")
                Text("After saving, choose Recalculate distance to update the total from selected sections.")
                    .foregroundStyle(.secondary)
            }.font(.subheadline)
        }
    }

    private func distance(_ meters: Double?) -> String {
        guard let meters else { return "Unknown" }
        return (meters / unit.meters).formatted(.number.precision(.fractionLength(3))) + " " + unit.rawValue
    }

    private func choose(_ index: Int) {
        guard let draft, draft.shape.points.indices.contains(index) else { return }
        focused = index
        if showMap {
            camera = .region(.init(center: draft.shape.points[index].coordinate, latitudinalMeters: 300, longitudinalMeters: 300))
        }
    }

    private func focus(_ sample: Int, in shape: RouteShape) {
        if let index = shape.points.firstIndex(where: { $0.index == sample }) { choose(index) }
    }

    private func tap(_ coordinate: CLLocationCoordinate2D) { tap(coordinate, keepMoving: false) }

    private func tap(_ coordinate: CLLocationCoordinate2D, keepMoving: Bool) {
        guard !showBefore, let draft, draft.shape.points.indices.contains(focused) else { return }
        if moving {
            let point = draft.shape.points[focused]
            apply(changes + [.move(index: point.index, latitude: coordinate.latitude, longitude: coordinate.longitude)])
            moving = keepMoving
        } else if let index = draft.shape.closest(to: coordinate) {
            focused = index
        }
    }

    private func apply(_ edits: [RouteChange]) {
        do {
            let next: Draft
            if edits.isEmpty, let before { next = before }
            else { next = Draft(try Editing.repairRoute(revision, changes: edits)) }
            focused = min(selection?.lowerBound ?? focused, max(0, next.shape.points.count - 1))
            draft = next
            changes = edits
            selectingFrom = nil
            moving = false
            showBefore = false
            camera = .automatic
        } catch { issue = error.localizedDescription }
    }

    private func save() {
        guard !saving, !changes.isEmpty, let copy = draft?.revision, let library = model.library else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                didSave(try await library.append(copy, to: entry.id))
                dismiss()
            } catch { issue = error.localizedDescription }
        }
    }
}
