import SwiftUI

struct VPNStatusView: View {
    @Environment(\.statusPanelBoldTextEnabled) private var panelBoldText
    let state: PanelSummaryState
    var onSetPower: (Bool) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 10) {
            if let power = state.vpnPower {
                Button { onSetPower(!power.isOn) } label: {
                    ZStack {
                        PanelSymbolView(source: state.symbol)
                            .opacity(power.isChanging ? 0.25 : 1)
                        if power.isChanging { ProgressView().controlSize(.small) }
                    }
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(state.tint.color(caution: .orange))
                .disabled(!power.canSetPower || power.isChanging)
                .help(power.isChanging ? power.changingHelp : (power.isOn ? power.turnOffHelp : power.turnOnHelp))
                .accessibilityLabel(power.isOn ? power.turnOffHelp : power.turnOnHelp)
                .accessibilityValue(power.isChanging ? power.changingHelp : state.subtitle)
            } else {
                PanelSymbolView(source: state.symbol)
                    .foregroundStyle(state.tint.color(caution: .orange))
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(state.title)
                    .font(.headline.weight(panelBoldText ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(state.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let failure = state.vpnPower?.failureMessage {
                    Text(failure)
                        .help(failure)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                }
            }

            Spacer()

        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(state.accessibilityLabel)
        .accessibilityValue(state.accessibilityValue)
    }

}
