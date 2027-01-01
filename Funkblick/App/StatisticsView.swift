import CoreTransferable
import FunkCore
import SwiftUI
import UniformTypeIdentifiers

enum Period: String, CaseIterable, Identifiable {
    case day = "Heute", week = "7 Tage", month = "30 Tage", all = "Alles"
    var id: String { rawValue }

    var begin: Date? {
        let calendar = Calendar.current, today = calendar.startOfDay(for: Date())
        switch self {
        case .day: return today
        case .week: return calendar.date(byAdding: .day, value: -6, to: today)
        case .month: return calendar.date(byAdding: .day, value: -29, to: today)
        case .all: return nil
        }
    }
}

struct StatisticsView: View {
    @EnvironmentObject var monitor: RadioMonitor
    @AppStorage("period") private var period = Period.week
    /// 0 = all
    @State private var slot = 0
    @State private var slots: [Int] = []
    @State private var samples: [Sample] = []
    @State private var result: Statistics?

    private struct Choice: Equatable { let period: Period, slot: Int }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    DemoBanner()
                    Picker("Zeitraum", selection: $period) {
                        ForEach(Period.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if slots.count > 1 {
                        Picker("SIM", selection: $slot) {
                            Text("Alle").tag(0)
                            ForEach(slots, id: \.self) { Text("SIM \($0)").tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    if let result {
                        if result.seconds > 0 { content(result) } else { empty }
                    } else {
                        ProgressView().padding(.top, 60)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Statistik")
            .toolbar {
                if !samples.isEmpty {
                    ShareLink(item: CSVFile(samples: samples), preview: SharePreview("Funkblick.csv"))
                        .accessibilityLabel("Als Tabelle teilen")
                }
            }
            .task(id: Choice(period: period, slot: slot)) { await load() }
            .refreshable { await load() }
        }
    }

    private func load() async {
        let stored = await SampleStore.shared.load(since: period.begin), unsaved = monitor.unsaved, slot = slot
        let all = stored + unsaved
        let answer = await Task.detached { () -> ([Int], [Sample], Statistics) in
            let chosen = (slot == 0 ? all : all.filter { $0.slot == slot }).sorted { $0.start < $1.start }
            return (Set(all.map(\.slot)).sorted(), chosen, Statistics(chosen))
        }.value
        guard !Task.isCancelled else { return }
        (slots, samples, result) = answer
    }

    private var empty: some View {
        ContentUnavailableView("Noch keine Daten", systemImage: "chart.bar",
                               description: Text("Sobald die Aufzeichnung läuft, entsteht hier die Statistik."))
            .padding(.top, 40)
    }

    @ViewBuilder
    private func content(_ s: Statistics) -> some View {
        Card {
            HStack(alignment: .top) {
                Fact("Aufgezeichnet", Style.time(s.seconds))
                Fact("Funkzellen", String(s.cells.count))
                Fact("Zellwechsel", String(s.changes), detail: s.changesPerHour.map { "\(Style.number($0, "", digits: 0)) pro Stunde" })
            }
            Divider()
            HStack(alignment: .top) {
                Fact("Ø Stärke (RSRP)", Style.number(s.rsrp.mean, "dBm"), detail: range(s.rsrp))
                Fact("Ø Abstand (SINR)", Style.number(s.sinr.mean, "dB", digits: 1), detail: range(s.sinr))
            }
        }
        Card(title: "Bänder") {
            if s.bands.isEmpty { Text("Kein Band erkannt.").font(.subheadline).foregroundStyle(.secondary) }
            ForEach(s.bands) { band in
                ShareBar(name: "\(band.id) · \(band.technology.rawValue)\(band.frequencyName.map { " \($0)" } ?? "")",
                         share: s.share(band.seconds), value: Style.percent(s.share(band.seconds)),
                         detail: details(time: band.seconds, rsrp: band.rsrp.mean, sinr: band.sinr.mean, cells: band.cells.count))
            }
            if s.modes.contains(where: { $0.mode == .nsa }) {
                Text("Bei 5G NSA laufen zwei Bänder zugleich, deshalb können es zusammen mehr als 100 % sein.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        Card(title: "Verbindungsart") {
            ForEach(s.modes, id: \.mode) { entry in
                ShareBar(name: entry.mode.rawValue, share: s.share(entry.seconds), value: Style.percent(s.share(entry.seconds)),
                         detail: Style.time(entry.seconds))
            }
        }
        Card(title: "Häufigste Funkzellen") {
            ForEach(s.cells.prefix(10)) { use in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("\(use.cell.technology.rawValue) \(use.cell.bandName ?? "") · \(name(use.cell))")
                            .font(.subheadline.weight(.semibold)).monospacedDigit()
                        Spacer(minLength: 8)
                        Text(Style.time(use.seconds)).font(.subheadline).monospacedDigit()
                    }
                    Text([Style.number(use.rsrp.mean, "dBm") + " im Mittel",
                          "zuletzt " + use.lastSeen.formatted(.dateTime.day().month().hour().minute().locale(Style.locale))]
                        .joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func name(_ cell: Cell) -> String {
        if let station = cell.stationID, let sector = cell.sector { return "Mast \(station)/\(sector)" }
        if let id = cell.cellID { return "Zelle \(id)" }
        return "PCI \(cell.physicalID.map(String.init) ?? "?")"
    }

    private func range(_ s: Spread) -> String? {
        s.mean == nil ? nil : "\(Style.number(s.minimum, "")) bis \(Style.number(s.maximum, ""))"
    }

    private func details(time: TimeInterval, rsrp: Double?, sinr: Double?, cells: Int) -> String {
        var parts = [Style.time(time)]
        if let rsrp { parts.append("Ø \(Style.number(rsrp, "dBm"))") }
        if let sinr { parts.append("SINR \(Style.number(sinr, "dB", digits: 1))") }
        parts.append(cells == 1 ? "1 Zelle" : "\(cells) Zellen")
        return parts.joined(separator: " · ")
    }
}

/// Written only when the user really shares it.
struct CSVFile: Transferable {
    let samples: [Sample]

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { file in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Funkblick.csv")
            // With the mark Excel and Numbers recognise the umlauts.
            try Data(("\u{FEFF}" + CSV.export(file.samples)).utf8).write(to: url)
            return SentTransferredFile(url)
        }
    }
}
