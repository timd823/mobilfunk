import FunkCore
import MapKit
import SwiftUI

struct MapScreen: View {
    @EnvironmentObject var monitor: RadioMonitor
    @AppStorage("mapPeriod") private var period = Period.week
    @State private var band: String?
    @State private var bands: [String] = []
    @State private var spots: [MapSpot] = []
    @State private var selected: MapSpot?
    @State private var position = MapCameraPosition.automatic
    @State private var loaded = false

    private struct Choice: Equatable { let period: Period, band: String? }

    var body: some View {
        NavigationStack {
            Map(position: $position) {
                ForEach(spots) { spot in
                    Annotation(spot.bands.first ?? "", coordinate: .init(latitude: spot.latitude, longitude: spot.longitude)) {
                        Button { selected = selected == spot ? nil : spot } label: {
                            Circle().fill(Style.color(spot.level))
                                .frame(width: 14, height: 14)
                                .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2))
                                .scaleEffect(selected == spot ? 1.6 : 1)
                                .frame(width: 32, height: 32)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(spot.bands.first ?? "Kein Band"), \(spot.level?.title ?? "ohne Messwert")")
                    }
                }
                .annotationTitles(.hidden)
            }
            .mapStyle(.standard(emphasis: .muted))
            .overlay {
                if loaded && spots.isEmpty {
                    ContentUnavailableView("Keine Orte", systemImage: "mappin.slash",
                                           description: Text(monitor.placesDenied
                                               ? "Funkblick darf den Standort nicht benutzen. Du kannst das in den iOS-Einstellungen ändern."
                                               : "Sobald unterwegs aufgezeichnet wird, erscheint hier der Empfang."))
                        .background(.regularMaterial)
                }
            }
            .safeAreaInset(edge: .bottom) { footer }
            .navigationTitle("Karte")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu(band ?? "Alle Bänder") {
                        Picker("Band", selection: $band) {
                            Text("Alle Bänder").tag(String?.none)
                            ForEach(bands, id: \.self) { Text($0).tag(Optional($0)) }
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu(period.rawValue) {
                        Picker("Zeitraum", selection: $period) { ForEach(Period.allCases) { Text($0.rawValue).tag($0) } }
                    }
                }
            }
            .task(id: Choice(period: period, band: band)) { await load() }
        }
    }

    private func load() async {
        let all = await SampleStore.shared.load(since: period.begin) + monitor.unsaved, band = band
        let answer = await Task.detached {
            (Statistics(all).bands.map(\.id), MapSpots.join(all, band: band, limit: 250))
        }.value
        guard !Task.isCancelled else { return }
        (bands, spots) = answer
        selected = nil
        loaded = true
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let spot = selected {
                HStack(alignment: .top) {
                    Fact("Empfang", Style.number(spot.rsrp, "dBm"), detail: spot.level?.title)
                    Fact("Bänder", spot.bands.isEmpty ? "–" : spot.bands.joined(separator: ", "), detail: spot.mode.rawValue)
                    Fact("Zeit hier", Style.time(spot.seconds))
                }
            }
            // All levels are named, so the colour is never alone.
            ViewThatFits {
                HStack(spacing: 14) { legend }
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                    GridRow { entry("Gut", .good); entry("Mittel", .fair) }
                    GridRow { entry("Schwach", .weak); entry("Sehr schwach", SignalLevel.none) }
                }
            }
            if AppModel.isSimulator { DemoBanner() }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
    }

    @ViewBuilder
    private var legend: some View {
        entry("Gut", .good)
        entry("Mittel", .fair)
        entry("Schwach", .weak)
        entry("Sehr schwach", SignalLevel.none)
    }

    private func entry(_ text: String, _ level: SignalLevel) -> some View {
        HStack(spacing: 5) {
            Circle().fill(Style.color(level)).frame(width: 10, height: 10)
            Text(text).font(.caption).fixedSize()
        }
    }
}
