import Charts
import FunkCore
import SwiftUI

struct LiveView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var monitor: RadioMonitor
    let showConnection: () -> Void
    @AppStorage("slot") private var chosenSlot = 1

    private var slots: [Int] { monitor.states.keys.sorted() }
    private var slot: Int { slots.contains(chosenSlot) ? chosenSlot : slots.first ?? 1 }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    DemoBanner()
                    problem
                    if slots.count > 1 {
                        Picker("SIM", selection: $chosenSlot) {
                            ForEach(slots, id: \.self) { Text("SIM \($0)").tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    if let state = monitor.states[slot] {
                        NowCard(state: state)
                        if let cell = state.secondary {
                            SecondaryCard(cell: cell, values: state.signal.nr)
                        } else if state.mode == .nsa {
                            Card(title: "Dazu 5G") {
                                if let values = state.signal.nr { SignalFacts(values: values) }
                                Text("iOS zeigt 5G an, aber das Modem hat das Band noch nicht gemeldet.")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        HistoryCard(points: monitor.history[slot] ?? [])
                        if let cell = state.serving { CellCard(cell: cell, signal: state.signal) }
                        NeighborsCard(cells: state.neighbors)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Funkblick")
        }
    }

    @ViewBuilder
    private var problem: some View {
        if !model.hasPairing {
            hint("Noch nicht gekoppelt", "Ohne Kopplung sieht Funkblick nur, was iOS jeder App verrät: \(RadioMonitor.publicTechnology ?? "nichts").",
                 icon: "link", button: "Einrichten")
        } else if monitor.diagnosis.needsProfile {
            hint("Protokoll-Profil fehlt", "iOS verbirgt die Inhalte. Lade Apples Profil „Baseband“ neu, es läuft nach einiger Zeit ab.",
                 icon: "doc.badge.gearshape", button: "So geht's")
        } else {
            switch monitor.status {
            case .off:
                Card(title: "Aufzeichnung ist aus") {
                    Button("Starten") { model.startRecording() }.buttonStyle(.borderedProminent)
                }
            case .connecting: waiting("Verbinde mit dem iPhone…")
            case .failed where model.network.kind == .cellular:
                hint("Keine Verbindung", "Ohne WLAN musst du die mobilen Daten zum Verbinden kurz ausschalten. Danach können sie wieder an.",
                     icon: "antenna.radiowaves.left.and.right.slash", button: "Jetzt verbinden", action: model.openGuide)
            case .failed(let message): hint("Keine Verbindung", message, icon: "exclamationmark.triangle", button: "Verbindung prüfen")
            case .reading:
                if monitor.states.isEmpty { waiting("Warte auf die erste Meldung des Modems. Den Flugmodus kurz ein- und auszuschalten hilft.") }
            }
        }
    }

    private func waiting(_ text: String) -> some View {
        Card {
            HStack(spacing: 12) {
                ProgressView()
                Text(text).font(.subheadline)
            }
        }
    }

    private func hint(_ title: String, _ text: String, icon: String, button: String, action: (() -> Void)? = nil) -> some View {
        Card {
            Label(title, systemImage: icon).font(.headline)
            Text(text).font(.subheadline).foregroundStyle(.secondary)
            Button(button, action: action ?? showConnection).buttonStyle(.borderedProminent)
        }
    }
}

/// Connection, operator and reception.
private struct NowCard: View {
    let state: RadioState

    var body: some View {
        Card {
            HStack(alignment: .firstTextBaseline) {
                Text(state.mode.rawValue)
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .accessibilityIdentifier("mode")
                Spacer()
                if let name = state.serving?.operatorName { Text(name).font(.headline).foregroundStyle(.secondary) }
            }
            if let level = state.level {
                HStack(spacing: 8) {
                    Circle().fill(Style.color(level)).frame(width: 12, height: 12)
                    Text("Empfang: \(level.title)").font(.subheadline.weight(.semibold))
                }
                .accessibilityElement(children: .combine)
            }
            if let cell = state.serving { BandFacts(cell: cell) }
            if let v = state.values {
                Divider()
                SignalFacts(values: v)
            } else if let share = state.signal.relativeStrength {
                Divider()
                HStack(alignment: .top) {
                    Fact("Stärke laut Modem", Style.percent(share))
                    if let quality = state.signal.relativeQuality { Fact("Qualität laut Modem", Style.percent(quality)) }
                }
            }
        }
    }
}

private struct BandFacts: View {
    let cell: Cell

    var body: some View {
        HStack(alignment: .top) {
            Fact("Band", cell.bandName ?? "–", detail: cell.band.flatMap { Spectrum.name(technology: cell.technology, band: $0) })
            Fact("Frequenz", Style.number(cell.downlinkMHz, "MHz", digits: 1),
                 detail: cell.uplinkMHz.map { "Senden \(Style.number($0, "MHz", digits: 1))" })
            Fact("Kanalbreite", Style.number(cell.bandwidthMHz, "MHz", digits: 1))
        }
        if let mhz = cell.downlinkMHz {
            Text(Spectrum.character(ofMHz: mhz)).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct SignalFacts: View {
    let values: Signal.Values

    var body: some View {
        HStack(alignment: .top) {
            Fact("Stärke (RSRP)", Style.number(values.rsrp, "dBm"))
            Fact("Qualität (RSRQ)", Style.number(values.rsrq, "dB"))
            Fact("Abstand (SINR)", Style.number(values.sinr, "dB", digits: 1))
        }
    }
}

private struct SecondaryCard: View {
    let cell: Cell
    let values: Signal.Values?

    var body: some View {
        Card(title: "Dazu 5G") {
            BandFacts(cell: cell)
            if let values {
                Divider()
                SignalFacts(values: values)
            }
        }
    }
}

/// Reception of the main cell in the last quarter of an hour.
private struct HistoryCard: View {
    let points: [RadioMonitor.Point]
    @State private var selected: Date?

    private struct Entry: Identifiable {
        let point: RadioMonitor.Point
        let value: Double
        /// A gap starts a new line.
        let part: Int
        var id: Int { point.id }
    }

    private var usesShare: Bool { !points.contains { $0.rsrp != nil } }

    private var entries: [Entry] {
        var part = 0, last: Date?, list: [Entry] = []
        for point in points {
            guard let value = usesShare ? point.share.map({ $0 * 100 }) : point.rsrp else { continue }
            if let last, point.time.timeIntervalSince(last) > 15 { part += 1 }
            last = point.time
            list.append(Entry(point: point, value: value, part: part))
        }
        return list
    }

    var body: some View {
        let entries = entries
        Card(title: entries.isEmpty ? "Empfang" : usesShare ? "Empfang in Prozent" : "Empfang (RSRP in dBm)") {
            if entries.count < 2 {
                Text("Das Modem hat noch keinen Empfangswert gemeldet.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                chart(entries)
                Text("Nur die Hauptzelle, höchstens die letzten 15 Minuten. Antippen zeigt einen Wert.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func chart(_ entries: [Entry]) -> some View {
        let picked = selected.flatMap { time in entries.min { abs($0.point.time.timeIntervalSince(time)) < abs($1.point.time.timeIntervalSince(time)) } }
        return Chart {
            ForEach(entries) { entry in
                LineMark(x: .value("Zeit", entry.point.time), y: .value("Empfang", entry.value), series: .value("Teil", entry.part))
                    .lineStyle(StrokeStyle(lineWidth: 2, lineJoin: .round))
                    .foregroundStyle(Style.accent)
            }
            if let picked {
                RuleMark(x: .value("Zeit", picked.point.time))
                    .foregroundStyle(Color(.separator))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Style.number(picked.value, usesShare ? "%" : "dBm")).font(.subheadline.weight(.semibold))
                            Text("\(picked.point.mode.rawValue) \(picked.point.band ?? "")").font(.caption)
                            Text(picked.point.time.formatted(.dateTime.hour().minute().second().locale(Style.locale)))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(8)
                        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                    }
                PointMark(x: .value("Zeit", picked.point.time), y: .value("Empfang", picked.value))
                    .symbolSize(64).foregroundStyle(Style.accent)
            }
        }
        .chartYScale(domain: usesShare ? 0...100 : -130 ... -60)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) {
                AxisGridLine().foregroundStyle(Color(.separator).opacity(0.5))
                AxisValueLabel()
            }
        }
        .chartXAxis {
            AxisMarks(preset: .aligned, values: .automatic(desiredCount: 3)) {
                AxisValueLabel(format: .dateTime.hour().minute().second().locale(Style.locale))
            }
        }
        .chartXScale(range: .plotDimension(endPadding: 24))
        // Tapping picks a moment. chartXSelection would take the swipes that scroll the page.
        .chartOverlay { proxy in
            GeometryReader { space in
                Color.clear.contentShape(Rectangle()).onTapGesture { place in
                    guard let plot = proxy.plotFrame else { return }
                    let time: Date? = proxy.value(atX: place.x - space[plot].origin.x)
                    selected = selected == nil ? time : nil
                }
            }
        }
        .frame(height: 170)
        .accessibilityIdentifier("history")
    }
}

private struct CellCard: View {
    let cell: Cell
    let signal: Signal

    var body: some View {
        Card(title: "Funkzelle") {
            VStack(spacing: 8) {
                if let id = cell.cellID { Line("Zellnummer", String(id)) }
                if let station = cell.stationID, let sector = cell.sector { Line("Sendemast (eNodeB) / Sektor", "\(station) / \(sector)") }
                if let area = cell.area { Line(cell.technology == .gsm || cell.technology == .umts ? "Gebiet (LAC)" : "Gebiet (TAC)", String(area)) }
                if let pci = cell.physicalID { Line("Kennung am Funk (PCI)", String(pci)) }
                if let channel = cell.channel { Line("Kanal (\(channelName))", String(channel)) }
                if let mcc = cell.mcc, let mnc = cell.mnc { Line("Netz (MCC-MNC)", String(format: "%d-%02d", mcc, mnc)) }
                if let rssi = signal.values(for: cell.technology)?.rssi { Line("Alles auf dem Kanal (RSSI)", Style.number(rssi, "dBm")) }
            }
        }
    }

    private var channelName: String {
        switch cell.technology {
        case .gsm: return "ARFCN"
        case .umts: return "UARFCN"
        case .lte: return "EARFCN"
        case .nr: return "NR-ARFCN"
        }
    }
}

private struct NeighborsCard: View {
    let cells: [Cell]

    var body: some View {
        Card(title: "Nachbarzellen") {
            if cells.isEmpty {
                Text("Das Modem meldet gerade keine.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Text("Band")
                        Text("Frequenz")
                        Text("PCI")
                        Text("RSRP").gridColumnAlignment(.trailing)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(cells.sorted { ($0.rsrp ?? -999) > ($1.rsrp ?? -999) }.enumerated()), id: \.offset) { _, cell in
                        GridRow {
                            Text("\(cell.technology.rawValue) \(cell.bandName ?? "")")
                            Text(cell.downlinkMHz == nil ? cell.cellID.map { "Zelle \($0)" } ?? "–" : Style.number(cell.downlinkMHz, "MHz", digits: 1))
                            Text(cell.physicalID.map(String.init) ?? "–")
                            Text(Style.number(cell.rsrp, "dBm"))
                        }
                        .font(.subheadline).monospacedDigit()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
