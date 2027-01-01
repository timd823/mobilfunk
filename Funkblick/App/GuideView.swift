import FunkCore
import SwiftUI

/// Asks to turn mobile data off and on again, see MobileDataGuide.
struct GuideView: View {
    @EnvironmentObject var model: AppModel
    let phase: MobileDataGuide.Phase

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 14) {
                switch phase {
                case .turnOff:
                    text("antenna.radiowaves.left.and.right.slash", "Mobile Daten kurz ausschalten",
                         "Ohne WLAN antwortet dein iPhone Funkblick sonst nicht. Wische von oben rechts nach unten und tippe auf das Antennen-Symbol. Funkblick merkt es von selbst.")
                    button("Hab ich gemacht") { model.insistMobileDataIsOff() }
                    Button("Später") { model.closeGuide() }
                case .connecting:
                    if model.guideIsStuck {
                        text("exclamationmark.triangle", "Klappt noch nicht",
                             "Lass die mobilen Daten noch aus. Schalte LocalDevVPN einmal aus und wieder ein und versuche es noch einmal.")
                        button("Noch einmal versuchen") { model.insistMobileDataIsOff() }
                        Button("Später") { model.closeGuide() }
                    } else {
                        ProgressView().controlSize(.large).padding(.vertical, 6)
                        text(nil, "Verbinde…", "Lass die mobilen Daten noch aus.")
                        Button("Abbrechen") { model.closeGuide() }
                    }
                case .turnOn:
                    text("checkmark.circle", "Mobile Daten wieder einschalten",
                         "Funkblick ist verbunden. Die Verbindung bleibt bestehen, wenn die mobilen Daten wieder an sind.")
                    button("Fertig") { model.closeGuide() }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 28))
            .padding(12)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
        .tint(Style.accent)
        .sensoryFeedback(.success, trigger: phase) { _, new in new == .turnOn }
    }

    @ViewBuilder
    private func text(_ icon: String?, _ title: String, _ detail: String) -> some View {
        if let icon { Image(systemName: icon).font(.system(size: 44)).foregroundStyle(Style.accent).accessibilityHidden(true) }
        Text(title).font(.title3.bold()).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
        Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6) }
            .buttonStyle(.borderedProminent)
    }
}
