import FunkCore
import SwiftUI

/// Step-by-step guide while Funkblick waits to be paired in the iOS settings.
struct PairingView: View {
    @ObservedObject var pairing: PairingController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            Form {
                Section("Status") { status }
                if pairing.progress.isRunning {
                    Section {
                        Button {
                            openSettings()
                        } label: { Label("Einstellungen öffnen", systemImage: "gear") }
                        step(1, "Öffne die iOS-Einstellungen und geh zu Datenschutz & Sicherheit › Entwicklermodus.")
                        step(2, "Tippe unter „Andere Geräte“ auf „Funkblick“. iOS zeigt es wie einen Mac an, weil es nur Computer koppelt.")
                        step(3, "Der 6-stellige Code erscheint oben in der Dynamic Island bzw. als Mitteilung. Tippe ihn in den Einstellungen ein.")
                        step(4, "Komm zurück zu Funkblick. Verbunden wird automatisch.")
                    } header: {
                        Text("So geht's")
                    } footer: {
                        Text("Funkblick erscheint nicht? WLAN einschalten, Funkblick den Zugriff auf das lokale Netzwerk erlauben und die Seite „Entwicklermodus“ einmal schließen und neu öffnen. Solange Funkblick wartet, die App nicht aus dem App-Umschalter wischen.")
                    }
                }
            }
            .navigationTitle("Koppeln")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(pairing.progress.isRunning)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if pairing.progress.isRunning {
                        Button("Abbrechen", role: .cancel) {
                            pairing.cancel()
                            dismiss()
                        }
                    } else {
                        Button("Fertig") { dismiss() }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch pairing.progress.phase {
        case .idle:
            Text("Bereit")
        case .preparing:
            waiting("Funkblick macht sich im Netzwerk sichtbar…")
        case .waiting:
            waiting("Warte darauf, dass du in den Einstellungen auf „Funkblick“ tippst…")
        case .connecting:
            waiting("iPhone hat sich verbunden…")
        case .code(let code):
            VStack(spacing: 6) {
                Text(PairingProgress.grouped(code))
                    .font(.system(size: 44, weight: .bold, design: .rounded).monospacedDigit())
                    .accessibilityLabel("Code \(code)")
                Text("Diesen Code in den Einstellungen eintippen")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        case .paired(let name):
            Label(name.isEmpty ? "Gekoppelt" : "Gekoppelt mit „\(name)“", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            if let result = pairing.connectionResult { Text(result).font(.subheadline) }
        case .failed(let message):
            Label("Koppeln fehlgeschlagen", systemImage: "xmark.circle.fill").foregroundStyle(.red)
            Text(message).font(.footnote)
            Text("Eine bisherige Kopplung bleibt unverändert.").font(.footnote).foregroundStyle(.secondary)
            Button("Noch einmal versuchen") { pairing.start() }
        }
        if let note = pairing.progress.note {
            Text(note).font(.footnote).foregroundStyle(.orange)
        }
    }

    private func waiting(_ text: String) -> some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(text)
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top) {
            Text("\(n).").bold().frame(width: 22, alignment: .leading)
            Text(text).font(.subheadline)
        }
    }

    /// The settings' start page has no public URL; fall back to Funkblick's own page.
    private func openSettings() {
        guard let root = URL(string: "App-prefs:") else { return }
        openURL(root) { accepted in
            if !accepted, let own = URL(string: UIApplication.openSettingsURLString) { openURL(own) }
        }
    }
}
