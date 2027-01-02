import FunkCore
import SwiftUI

struct ConnectionView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var monitor: RadioMonitor
    @EnvironmentObject var vpn: LocalDevVPN
    @AppStorage("savesPlaces") private var savesPlaces = true
    @AppStorage("autoVPN") private var autoVPN = true
    @AppStorage("deviceIP") private var deviceIP = ""
    @AppStorage("rpPort") private var port = 0
    @State private var pairingShown = false
    @State private var asksDelete = false
    @State private var asksUnpair = false

    static let profile = URL(string: "https://developer.apple.com/bug-reporting/profiles-and-logs/?name=baseband")!

    var body: some View {
        NavigationStack {
            Form {
                recording
                setup
                profileHelp
                options
                Section {
                    LabeledContent("Adresse") {
                        TextField(Settings.standardIP, text: $deviceIP).multilineTextAlignment(.trailing).keyboardType(.numbersAndPunctuation)
                    }
                    LabeledContent("Port") {
                        TextField("0", value: $port, format: .number.grouping(.never)).multilineTextAlignment(.trailing).keyboardType(.numberPad)
                    }
                    NavigationLink("Diagnose") { DiagnosisView() }
                    NavigationLink {
                        ChangelogList(releases: Changelog.all)
                            .navigationTitle("Was ist neu")
                            .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        LabeledContent("Was ist neu", value: "Version \(Changelog.version)")
                    }
                    NavigationLink("Über Funkblick") { AboutView() }
                } header: {
                    Text("Erweitert")
                } footer: {
                    Text("Port 0 bedeutet automatisch.")
                }
                Section {
                    Button("Alle Aufzeichnungen löschen", role: .destructive) { asksDelete = true }
                    if model.hasPairing && !AppModel.isSimulator {
                        Button("Kopplung entfernen", role: .destructive) { asksUnpair = true }
                    }
                }
            }
            .navigationTitle("Verbindung")
            .sheet(isPresented: $pairingShown) { PairingView(pairing: model.pairing) }
            .confirmationDialog("Alle Aufzeichnungen löschen?", isPresented: $asksDelete, titleVisibility: .visible) {
                Button("Löschen", role: .destructive) { Task { try? await SampleStore.shared.removeAll() } }
            } message: { Text("Statistik und Karte sind danach leer. Das lässt sich nicht rückgängig machen.") }
            .confirmationDialog("Kopplung entfernen?", isPresented: $asksUnpair, titleVisibility: .visible) {
                Button("Entfernen", role: .destructive) { model.removePairing() }
            }
        }
    }

    private var recording: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: statusIcon.name).foregroundStyle(statusIcon.color)
                Text(statusText)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("status")
            if monitor.isRunning {
                Button("Aufzeichnung beenden") { monitor.stop() }
            } else {
                Button("Aufzeichnung starten") { model.startRecording() }.disabled(!model.hasPairing)
            }
            if model.hasPairing { NavigationLink("Verbindung testen") { ConnectionCheckView() } }
        } header: {
            Text("Status")
        } footer: {
            Text("Läuft auch bei gesperrtem Bildschirm weiter, aber nicht, wenn du Funkblick aus dem App-Umschalter wischst.")
        }
    }

    private var statusText: String {
        switch monitor.status {
        case .off: return model.hasPairing ? "Aufzeichnung ist aus" : "Noch nicht gekoppelt"
        case .connecting: return "Verbinde…"
        case .reading: return monitor.diagnosis.needsProfile ? "Verbunden, aber das Protokoll-Profil fehlt" : "Liest das Modem-Protokoll"
        case .failed(let message): return message
        }
    }

    private var statusIcon: (name: String, color: Color) {
        switch monitor.status {
        case .off: return ("pause.circle", .secondary)
        case .connecting: return ("circle.dotted", .secondary)
        case .reading: return monitor.diagnosis.needsProfile ? ("exclamationmark.triangle.fill", .orange) : ("checkmark.circle.fill", .green)
        case .failed: return ("xmark.octagon.fill", .red)
        }
    }

    private var setup: some View {
        Section {
            HStack {
                Label("LocalDevVPN", systemImage: "network")
                Spacer()
                Text(vpn.isOn ? "An" : "Aus").foregroundStyle(.secondary)
            }
            if !vpn.isOn { Button("LocalDevVPN einschalten") { model.turnOnVPN(force: true) } }
            HStack {
                Label("Kopplung", systemImage: "link")
                Spacer()
                Text(model.hasPairing ? "Vorhanden" : "Fehlt").foregroundStyle(.secondary)
            }
            Button(model.hasPairing ? "Neu koppeln" : "Mit diesem iPhone koppeln") {
                pairingShown = true
                model.pairing.start()
            }
            .disabled(!PairingController.isSupported)
        } header: {
            Text("Einrichten")
        } footer: {
            Text(PairingController.isSupported
                 ? "Funkblick liest das Protokoll deines iPhones über eine Verbindung zu sich selbst. Nichts davon verlässt das iPhone."
                 : "Koppeln ohne Computer geht erst ab iOS \(PairingProgress.minimumIOSVersion). Auf diesem iPhone läuft iOS \(UIDevice.current.systemVersion).")
        }
    }

    private var profileHelp: some View {
        Section {
            step(1, "Öffne die Seite in Safari, melde dich mit deinem Apple Account an und lade das Profil „Baseband“.")
            step(2, "Einstellungen › „Profil geladen“ antippen und installieren.")
            step(3, "iPhone neu starten und Funkblick wieder öffnen.")
            Link(destination: Self.profile) { Label("Profil bei Apple öffnen", systemImage: "safari") }
        } header: {
            Text("Apples Protokoll-Profil")
        } footer: {
            Text("Ohne dieses Profil verbirgt iOS die Meldungen des Modems. Es läuft nach etwa einer Woche ab, dann lädst du es neu. Solange es aktiv ist, schreibt iOS mehr mit und braucht mehr Akku.")
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top) {
            Text("\(n).").bold().frame(width: 22, alignment: .leading)
            Text(text)
        }
        .font(.subheadline)
    }

    private var options: some View {
        Section {
            Toggle("Orte für die Karte speichern", isOn: $savesPlaces)
                .onChange(of: savesPlaces) { monitor.updateKeeper() }
            Toggle("LocalDevVPN selbst einschalten", isOn: $autoVPN)
        } footer: {
            Text("Den Standort braucht Funkblick auch, um im Hintergrund weiterzulaufen. Ohne Karte nur grob und ohne ihn zu speichern.")
        }
    }
}

/// What arrives, to find out why something is missing. Shows the formats of the messages, not their contents.
struct DiagnosisView: View {
    @EnvironmentObject var monitor: RadioMonitor

    private var report: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let d = monitor.diagnosis
        var size = utsname()
        uname(&size)
        let machine = withUnsafeBytes(of: &size.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        var lines = ["Funkblick \(version), iOS \(UIDevice.current.systemVersion), \(machine)",
                     "Zellen und Empfang: \(d.useful), verborgen: \(d.hidden)", "Jetzt: \(monitor.connections)", "", "Frequenzen"]
        lines += d.frequencies.values.sorted { $0.time > $1.time }.prefix(30).map(\.text)
        lines += ["", "Meldungen"]
        lines += d.formats.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { "\($0.value)× \($0.key)" }
        lines += [""] + monitor.messages.suffix(60)
        return lines.joined(separator: "\n")
    }

    var body: some View {
        ScrollView {
            Text(report).font(.footnote.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .navigationTitle("Diagnose")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ShareLink(item: report) }
    }
}

struct AboutView: View {
    var body: some View {
        Form {
            Section("Was die Werte bedeuten") {
                Line("RSRP", "Stärke der Zelle. −80 ist sehr gut, −110 sehr schwach.")
                Line("RSRQ", "Qualität. Näher an 0 ist besser.")
                Line("SINR", "Abstand zum Rauschen. Über 20 sehr gut, unter 0 schlecht.")
                Line("5G NSA", "5G, das neben LTE mitläuft.")
                Line("5G SA", "5G, das ohne LTE auskommt.")
            }
            Section("Danke an") {
                Link("idevice: Verbindung zum iPhone", destination: URL(string: "https://github.com/jkcoxson/idevice")!)
                Link("CellGuard (TU Darmstadt): Wissen über die Modem-Meldungen", destination: URL(string: "https://cellguard.seemoo.de")!)
                Link("libqmi: Beschreibung der QMI-Felder", destination: URL(string: "https://gitlab.freedesktop.org/mobile-broadband/libqmi")!)
            }
            Section {
                Text("Alle Aufzeichnungen bleiben auf diesem iPhone. Die Tabelle aus der Statistik enthält Orte und Funkzellen: Wer sie bekommt, weiß, wo du warst.")
                    .font(.footnote)
            }
        }
        .navigationTitle("Über Funkblick")
        .navigationBarTitleDisplayMode(.inline)
    }
}
