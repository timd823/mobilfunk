import ActivityKit
import SwiftUI
import WidgetKit

@main
struct FunkblickWidgets: WidgetBundle {
    var body: some Widget { PairingWidget() }
}

/// Shows the pairing code in the Dynamic Island and on the lock screen while the user is
/// in the iOS settings.
struct PairingWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PairingActivityAttributes.self) { context in
            HStack(spacing: 14) {
                icon(context.state).font(.title2)
                details(context.state)
                Spacer(minLength: 0)
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    icon(context.state).font(.title2).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text("Funkblick").font(.caption).foregroundStyle(.secondary)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    details(context.state).frame(maxWidth: .infinity)
                }
            } compactLeading: {
                icon(context.state)
            } compactTrailing: {
                if let code = context.state.code {
                    Text(code).font(.caption.monospacedDigit().bold())
                } else if context.state.step == .connecting {
                    ProgressView()
                }
            } minimal: {
                icon(context.state)
            }
        }
    }

    @ViewBuilder
    private func details(_ state: PairingActivityAttributes.ContentState) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let code = state.code {
                Text(code)
                    .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                    .accessibilityLabel("Code \(code)")
            }
            Text(state.text).font(.subheadline)
        }
    }

    private func icon(_ state: PairingActivityAttributes.ContentState) -> some View {
        switch state.step {
        case .waiting, .connecting: return Image(systemName: "iphone.radiowaves.left.and.right").foregroundStyle(.blue)
        case .code: return Image(systemName: "key.fill").foregroundStyle(.yellow)
        case .done: return Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: return Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }
}
