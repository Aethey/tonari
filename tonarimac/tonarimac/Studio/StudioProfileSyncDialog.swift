import SwiftUI

struct StudioProfileSyncDialog: View {
    let sync: StudioProfileSync
    let language: TonariLanguage
    let accent: Color
    let canRetry: Bool
    let retry: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(t("title")).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            switch sync.stage {
            case .idle, .preparing:
                loading("preparing")
            case .waitingForPhone:
                loading("waitingForPhone")
            case .comparing:
                loading("comparing")
            case .transferring(let received, let total):
                let fraction = Double(received) / Double(total)
                ProgressView(value: fraction) {
                    HStack {
                        Text(t("transferring"))
                        Spacer()
                        Text(fraction.formatted(.percent.precision(.fractionLength(0)).locale(language.locale)))
                            .monospacedDigit()
                    }
                }
                .tint(accent)
            case .applying:
                loading("applying")
            case .succeeded:
                Label(t("succeeded"), systemImage: "checkmark.circle.fill").foregroundStyle(accent)
            case .cancelled:
                Text(t("cancelled"))
            case .failed(let failure):
                Label(language.text(failure.key), systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if sync.stage.canCancel {
                    Button(language.text("studio.cancelAction")) {
                        sync.cancel()
                        close()
                    }
                    .keyboardShortcut(.cancelAction)
                } else if !sync.stage.isActive {
                    if case .failed = sync.stage {
                        Button(t("close"), action: close).keyboardShortcut(.cancelAction)
                        Button(t("retry"), action: retry)
                            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                            .disabled(!canRetry)
                    } else {
                        Button(t("close"), action: close).keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 410, alignment: .leading)
        .interactiveDismissDisabled(sync.stage.isActive)
    }

    private func loading(_ key: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(t(key))
        }
    }

    private func t(_ key: String) -> String { language.text("profileSync." + key) }
}
