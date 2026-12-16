import MapKit
import PaceCore
import SwiftUI

extension ReconstructedRoute {
    var highlight: Range<Int>? {
        guard !drawn.isEmpty, !base.isEmpty else { return nil }
        return (count - drawn.count - 1)..<count
    }
}

struct RouteCanvas: View {
    @State var route: ReconstructedRoute
    let entry: LibraryEntry
    let revision: Revision
    let sourceBytes: Data?
    let didSave: (LibraryEntry) -> Void
    @EnvironmentObject private var model: LibraryModel
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var textSize
    @AppStorage("distanceUnit") private var unit: DistanceUnit = .miles
    @StateObject private var locator = RouteLocator()
    @State private var camera: MapCameraPosition = .automatic
    @State private var region: MKCoordinateRegion?
    @State private var offline = false
    @State private var searchActive = false
    @State private var saving = false
    @State private var issue: String?
    @State private var coordinateEntry = false
    @State private var snapping = RouteCanvas.endpoint != nil
    @AppStorage("route.allowedEndpoint") private var allowedEndpoint = ""
    @State private var consentTarget: ReconstructedRoute.Point?
    @State private var confirmRouting = false
    @State private var consented = false
    @State private var request: Task<Void, Never>?
    @State private var failedPoint: ReconstructedRoute.Point?
    @State private var routingError = ""
    @State private var visibleCamera: MapCamera?
    @State private var searchPin: CLLocationCoordinate2D?
    @State private var redoStack: [ReconstructedRoute] = []
    @State private var tapPins: [ReconstructedRoute.Point] = []
    @State private var pendingPin: CLLocationCoordinate2D?
    @State private var feedback = 0
    @State private var length = 0.0
    @State private var shape = RouteShape([Sample]())
    @State private var opened = false

    private static var endpoint: URL? {
        if let value = Bundle.main.object(forInfoDictionaryKey: "PacefolioRoutingURL") as? String,
           let url = URL(string: value), url.scheme == "https", url.host != nil { return url }
        #if DEBUG
        return URL(string: "https://valhalla1.openstreetmap.de/route")
        #else
        return nil
        #endif
    }

    private var remembersRouting: Bool {
        guard let endpoint = Self.endpoint else { return false }
        return allowedEndpoint == endpoint.absoluteString
    }

    private var cycling: Bool { revision.workout.sport == .ride }
    private var help: String {
        if request != nil { return "Finding a path…" }
        if offline { return "Offline preview. Switch to Map to draw." }
        if route.count == 0 { return "Tap the map to place your start. Drag to pan, pinch to zoom." }
        if snapping { return cycling ? "Tap ahead to follow cycling routes." : "Tap ahead to follow walking paths and roads." }
        if route.origin == .recording && route.drawn.isEmpty { return "Tap beyond the last GPS point to continue." }
        return "Tap the map at each turn to draw your route."
    }

    var body: some View {
        VStack(spacing: 0) {
            if !offline { searchHeader.zIndex(1) }
            if textSize.isAccessibilitySize && !searchActive {
                ScrollView {
                    canvas.frame(height: 310)
                    controls
                }
            } else {
                canvas.frame(minHeight: 105, maxHeight: .infinity)
                if !searchActive { controls }
            }
        }
        .background(Theme.canvas.ignoresSafeArea())
        .navigationTitle(route.base.isEmpty ? "Draw route" : "Edit route")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Enter coordinates", systemImage: "number") { coordinateEntry = true }
                    Button(offline ? "Show map" : "Offline preview", systemImage: offline ? "map" : "chart.xyaxis.line") {
                        offline.toggle()
                        if offline { searchActive = false; locator.cancel() }
                    }.disabled(route.count == 0)
                    if remembersRouting {
                        Button("Ask before routing again", systemImage: "hand.raised") {
                            allowedEndpoint = ""
                            consented = false
                        }
                    }
                } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("Route options") }
                .disabled(request != nil || saving)
            }
        }
        .onAppear {
            guard !opened else { return }
            opened = true
            offline = !route.base.isEmpty && route.origin != .recording
            refresh()
        }
        .sensoryFeedback(.selection, trigger: feedback)
        .onDisappear { cancelRouting(); locator.cancel() }
        .onChange(of: locator.fix) { _, fix in
            if let fix { searchPin = nil; focus(fix.coordinate, span: max(700, fix.horizontalAccuracy * 3)) }
        }
        .onChange(of: searchActive) { _, active in if active { locator.cancel() } }
        .sheet(isPresented: $coordinateEntry) {
            CoordinateEntry { point in
                add(point)
                if !offline { focus(point, span: 900) }
            }
        }
        .confirmationDialog("Follow \(cycling ? "cycling routes" : "roads and walking paths")?",
                            isPresented: $confirmRouting, titleVisibility: .visible, presenting: consentTarget) { target in
            Button("Allow for this edit") {
                consented = true
                startRouting(to: target)
            }.accessibilityIdentifier("compose.enableRouting")
            Button("Always allow for this service") {
                if let endpoint = Self.endpoint { allowedEndpoint = endpoint.absoluteString }
                startRouting(to: target)
            }
            Button("Use straight lines") {
                snapping = false
                appendDirect(target)
            }.accessibilityIdentifier("compose.useStraight")
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Snap to roads sends the two endpoints of each segment to \(Self.endpoint?.host ?? "the routing service"). No times or sensors are sent. You can change permission in Route options.")
        }
        .alert("Location unavailable", isPresented: Binding(get: { locator.message != nil }, set: { if !$0 { locator.message = nil } })) {
            Button("Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
            Button("OK", role: .cancel) {}
        } message: { Text(locator.message ?? "") }
        .alert("Couldn’t follow roads", isPresented: Binding(get: { failedPoint != nil }, set: { _ in })) {
            Button("Draw straight line") {
                if let target = failedPoint { appendDirect(target) }
                failedPoint = nil
            }
            Button("Try again") {
                if let target = failedPoint { failedPoint = nil; startRouting(to: target) }
            }
            Button("Cancel", role: .cancel) { failedPoint = nil }
        } message: { Text(routingError) }
        .alert("Check your route", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(issue ?? "") }
    }

    private var searchHeader: some View {
        HStack(alignment: .top, spacing: 8) {
            RouteSearchBar(region: region, pick: { searchPin = $0; focus($0, span: 700) }, active: $searchActive)
            if !searchActive {
                Button { locator.locate() } label: {
                    Group {
                        if locator.busy { ProgressView() }
                        else { Image(systemName: "location.fill").font(.title3) }
                    }.frame(width: 46, height: 46)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 15))
                }.disabled(locator.busy)
                    .accessibilityLabel("Locate me").accessibilityIdentifier("compose.locate")
                    .accessibilityHint("Centers the map once. No point is added.")
            }
        }.padding(.horizontal, 14).padding(.vertical, 9)
    }

    @ViewBuilder private var canvas: some View {
        if offline {
            RoutePlot(route: shape, selection: route.highlight)
                .accessibilityLabel("Offline route preview with \(route.count) points")
        } else {
            MapReader { proxy in
                Map(position: $camera, interactionModes: [.pan, .zoom]) {
                    RouteLines(route: shape, selection: route.highlight)
                    ForEach(tapPins.indices, id: \.self) { index in
                        let pin = tapPins[index]
                        Annotation("", coordinate: .init(latitude: pin.latitude, longitude: pin.longitude)) {
                            Circle().fill(.white).frame(width: 9, height: 9)
                                .overlay(Circle().stroke(Theme.accent, lineWidth: 2))
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    if let searchPin {
                        Annotation("", coordinate: searchPin, anchor: .bottom) {
                            Image(systemName: "mappin").font(.title.bold()).foregroundStyle(Theme.accent)
                                .shadow(color: .white, radius: 2).allowsHitTesting(false)
                                .accessibilityLabel("Search result")
                        }
                    }
                    if let pendingPin {
                        Annotation("", coordinate: pendingPin) {
                            ProgressView().padding(6).background(.regularMaterial, in: Circle())
                                .allowsHitTesting(false)
                        }
                    }
                    if let first = shape.points.first {
                        Annotation("Start", coordinate: first.coordinate) { pin(.green) }
                    }
                    if let last = shape.points.last, shape.points.count > 1 {
                        Annotation("End", coordinate: last.coordinate) { pin(.blue) }
                    }
                    if let fix = locator.fix {
                        Annotation("", coordinate: fix.coordinate) {
                            Circle().fill(.blue.opacity(0.16)).frame(width: 32, height: 32)
                                .overlay(pin(.blue)).allowsHitTesting(false)
                                .accessibilityLabel(fix.horizontalAccuracy > 100 ? "Approximate location" : "Your location")
                        }
                    }
                }
                .mapStyle(.standard(pointsOfInterest: .excludingAll))
                .onMapCameraChange { context in
                    region = context.region
                    visibleCamera = context.camera
                }
                .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                    if searchActive { searchActive = false; return }
                    guard request == nil, !saving,
                          let point = proxy.convert(tap.location, from: .local) else { return }
                    // Lock automatic framing before changing overlays. Keep the next turn
                    // under the user's finger even when starting or extending a route.
                    if let visibleCamera { camera = .camera(visibleCamera) }
                    add(point)
                })
                .overlay(alignment: .topTrailing) {
                    if route.count > 1 {
                        Button("Fit route", systemImage: "arrow.up.left.and.arrow.down.right") {
                            searchPin = nil
                            camera = .automatic
                        }
                        .labelStyle(.iconOnly).frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
                        .padding(10)
                    }
                }
                .accessibilityIdentifier("compose.map")
                .accessibilityHint("Tap to add a point. Drag to pan or pinch to zoom. Route options also accepts coordinates.")
            }
        }
    }

    private func pin(_ color: Color) -> some View {
        Circle().fill(color).frame(width: 15, height: 15).overlay(Circle().stroke(.white, lineWidth: 2)).allowsHitTesting(false)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !offline {
                Picker("Drawing mode", selection: Binding(get: { snapping }, set: { enabled in
                    if !enabled { snapping = false }
                    else if Self.endpoint == nil { issue = "Snap to roads needs a routing service configured in this build. You can still use straight lines." }
                    else { snapping = true }
                })) {
                    Text("Straight lines").tag(false)
                    Text("Snap to roads").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(request != nil || saving)
            }
            HStack {
                Text(help).font(.footnote.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                if request != nil {
                    ProgressView()
                    Button("Cancel") { cancelRouting() }
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack { actions }
                VStack(alignment: .leading) { actions }
            }.buttonStyle(.bordered).disabled(request != nil || saving)
            HStack(alignment: .center, spacing: 4) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Route estimate").font(.caption).foregroundStyle(.secondary)
                    Text(distance(length)).font(.headline.monospacedDigit())
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Workout total").font(.caption).foregroundStyle(.secondary)
                    Text(revision.workout.distance.map(distance) ?? "Unknown").font(.headline.monospacedDigit())
                }
                HelpTip("Route length", "Straight lines connect your taps. Snap to roads estimates a path between them. Undo removes the entire last segment. Existing gaps stay open. The reference map has no timestamps and won’t change the workout total.")
            }
            if (snapping && !offline) || route.followsRoads {
                Link("Routing © OpenStreetMap contributors", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                    .font(.caption)
            }
            PrimaryButton(title: saving ? "Saving…" : "Save as copy", icon: "square.on.square") { save() }
                .disabled(saving || request != nil || length <= 0 || route == revision.reconstruction ||
                          (route.origin == .recording && route.drawn.isEmpty))
                .accessibilityIdentifier("compose.save")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Theme.surface)
    }

    @ViewBuilder private var actions: some View {
        Button("Undo", systemImage: "arrow.uturn.backward") {
            if redoStack.count >= 20 { redoStack.removeFirst() }
            redoStack.append(route)
            route.undo()
            refresh()
            if route.count == 0 { offline = false }
        }.disabled(route.drawn.isEmpty).accessibilityIdentifier("compose.undo")
        Button("Redo", systemImage: "arrow.uturn.forward") {
            if let restored = redoStack.popLast() {
                route = restored
                refresh()
            }
        }.disabled(redoStack.isEmpty).accessibilityIdentifier("compose.redo")
        if offline {
            Button("Show map", systemImage: "map") { offline = false }
        }
    }

    private func refresh() {
        shape = RouteShape(route)
        length = route.meters
        // Keep pins readable even for a long route. The whole line is always visible.
        let pins = route.drawingPins
        let turns = route.base.isEmpty ? pins.dropFirst() : pins[...]
        tapPins = Array(turns.dropLast().suffix(60))
    }

    private func didAddPoint() {
        redoStack.removeAll()
        feedback += 1
        refresh()
    }

    private func add(_ coordinate: CLLocationCoordinate2D) {
        guard request == nil, !saving else { return }
        searchPin = nil
        locator.cancel()
        let point = ReconstructedRoute.Point(coordinate.latitude, coordinate.longitude)
        guard snapping, !offline, route.last != nil else {
            appendDirect(point)
            return
        }
        if consented || remembersRouting {
            startRouting(to: point)
        } else {
            consentTarget = point
            confirmRouting = true
        }
    }

    private func appendDirect(_ point: ReconstructedRoute.Point) {
        do {
            try route.add(point)
            didAddPoint()
        } catch { issue = error.localizedDescription }
    }

    private func startRouting(to target: ReconstructedRoute.Point) {
        guard let last = route.last, let endpoint = Self.endpoint, request == nil else { return }
        let profile: RoadRouting.Profile = cycling ? .bicycle : .pedestrian
        pendingPin = .init(latitude: target.latitude, longitude: target.longitude)
        request = Task {
            defer { if !Task.isCancelled { request = nil; pendingPin = nil } }
            do {
                let path = try await RoadRouting.shared.path(endpoint: endpoint, start: last, end: target, profile: profile)
                guard !Task.isCancelled, route.last == last else { return }
                try route.addRoad(path, to: target, profile: profile)
                didAddPoint()
            } catch {
                guard !Task.isCancelled else { return }
                routingError = (error as? WorkoutError)?.localizedDescription ??
                    "Check your connection, pick a different point or add a straight line for this segment."
                failedPoint = target
            }
        }
    }

    private func cancelRouting() { request?.cancel(); request = nil; pendingPin = nil }

    private func distance(_ meters: Double) -> String { Display.distance(meters, unit: unit) + " " + unit.rawValue }

    private func focus(_ point: CLLocationCoordinate2D, span: Double) {
        camera = .region(MKCoordinateRegion(center: point, latitudinalMeters: span, longitudinalMeters: span))
    }

    private func save() {
        guard let library = model.library, !saving, request == nil else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                let copy = try route.attaching(to: revision)
                didSave(try await library.append(copy, to: entry.id, attachedGPX: sourceBytes))
            } catch { issue = error.localizedDescription }
        }
    }
}

private struct CoordinateEntry: View {
    let add: (CLLocationCoordinate2D) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var latitude = ""
    @State private var longitude = ""
    private func degrees(_ value: String) -> Double? {
        Double(value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: "."))
    }

    private var point: CLLocationCoordinate2D? {
        guard let lat = degrees(latitude), let lon = degrees(longitude) else { return nil }
        let result = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        return CLLocationCoordinate2DIsValid(result) ? result : nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Decimal degrees") {
                    TextField("Latitude", text: $latitude).accessibilityIdentifier("route.latitude")
                    TextField("Longitude", text: $longitude).accessibilityIdentifier("route.longitude")
                }.keyboardType(.numbersAndPunctuation)
                Button("Add coordinates") {
                    if let point { dismiss(); add(point) }
                }.disabled(point == nil).accessibilityIdentifier("route.addCoordinates")
            }
            .navigationTitle("Enter coordinates").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
