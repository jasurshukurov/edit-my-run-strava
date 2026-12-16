import CoreLocation
import MapKit
import SwiftUI

/// Request one fix only after Locate. Centering the map never adds a point.
@MainActor
// The manager is created on the main actor, so Core Location uses its main run loop.
final class RouteLocator: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    @Published private(set) var busy = false
    @Published private(set) var fix: CLLocation?
    @Published var message: String?
    private var manager: CLLocationManager?
    private var requestedFix = false

    func locate() {
        guard !busy else { return }
        let locator = CLLocationManager()
        manager = locator
        fix = nil
        busy = true
        locator.desiredAccuracy = kCLLocationAccuracyBest
        locator.delegate = self
        if locator.authorizationStatus == .notDetermined { locator.requestWhenInUseAuthorization() }
        else { check(locator) }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager === self.manager, busy else { return }
        check(manager)
    }

    private func check(_ locator: CLLocationManager) {
        switch locator.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            guard !requestedFix else { return }
            requestedFix = true
            locator.requestLocation()
        case .notDetermined: return
        default:
            cancel()
            message = "Location access is off. Allow it in Settings, search for a place or move the map yourself."
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === self.manager, busy else { return }
        cancel()
        guard let location = locations.last, location.horizontalAccuracy >= 0,
              CLLocationCoordinate2DIsValid(location.coordinate),
              abs(location.timestamp.timeIntervalSinceNow) < 90 else {
            message = "No recent location was available. Try again or search for a place."
            return
        }
        fix = location
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard manager === self.manager else { return }
        cancel()
        message = "Couldn’t get your location. Check Location Services or use place search."
    }

    func cancel() {
        manager?.delegate = nil
        manager?.stopUpdatingLocation()
        manager = nil
        requestedFix = false
        busy = false
    }
}

struct RouteSearchBar: View {
    let region: MKCoordinateRegion?
    let pick: (CLLocationCoordinate2D) -> Void
    @Binding var active: Bool
    @State private var query = ""
    @State private var matches: [MKMapItem] = []
    @State private var status: String?
    @State private var pending = false
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search places or addresses", text: $query)
                    .submitLabel(.search).autocorrectionDisabled()
                    .focused($typing)
                    .onSubmit { typing = false }
                    .accessibilityIdentifier("compose.search")
                if pending { ProgressView().controlSize(.small) }
                if active {
                    Button("Close search", systemImage: "xmark.circle.fill") { close() }
                        .labelStyle(.iconOnly).frame(width: 36, height: 44)
                }
            }
            .padding(.horizontal, 12).frame(minHeight: 46)
            if active, !matches.isEmpty || status != nil {
                Divider()
                ScrollView {
                    VStack(spacing: 0) {
                        if let status {
                            Text(status).font(.subheadline).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        }
                        ForEach(matches.indices, id: \.self) { index in
                            let item = matches[index]
                            Button {
                                let coordinate: CLLocationCoordinate2D
                                if #available(iOS 26.0, *) { coordinate = item.location.coordinate }
                                else { coordinate = item.placemark.coordinate }
                                close()
                                pick(coordinate)
                            } label: {
                                HStack {
                                    Image(systemName: "mappin.circle.fill").foregroundStyle(Theme.accent)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name ?? "Place").font(.subheadline.weight(.medium))
                                        if let address = address(item), address != item.name {
                                            Text(address).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                }.padding(10).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Divider().padding(.leading, 42)
                        }
                    }
                }.frame(height: matches.isEmpty ? 70 : min(184, CGFloat(matches.count) * 66))
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 15))
        .onChange(of: typing) { _, value in if value { active = true } }
        .onChange(of: active) { _, value in if !value { close() } }
        .task(id: query) { await search(query) }
    }

    private func address(_ item: MKMapItem) -> String? {
        if #available(iOS 26.0, *) { return item.address?.fullAddress }
        return item.placemark.title
    }

    private func close() {
        typing = false
        active = false
        query = ""
        matches = []
        status = nil
        pending = false
    }

    private func search(_ value: String) async {
        matches = []
        status = nil
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2 else { pending = false; return }
        pending = true
        defer { if !Task.isCancelled && value == query { pending = false } }
        do {
            try await Task.sleep(for: .milliseconds(390))
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = text
            request.resultTypes = [.address, .pointOfInterest]
            if let region { request.region = region }
            let search = MKLocalSearch(request: request)
            let response = try await withTaskCancellationHandler {
                try await search.start()
            } onCancel: {
                Task { @MainActor in search.cancel() }
            }
            guard !Task.isCancelled, value == query else { return }
            matches = Array(response.mapItems.prefix(6))
            if matches.isEmpty { status = "No match. Include a city or try a nearby landmark." }
        } catch {
            guard !Task.isCancelled, value == query else { return }
            status = "No results. Check the connection or try a more specific address."
        }
    }
}
