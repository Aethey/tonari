import AppKit
import SwiftUI

struct ContentView: View {
    private final class MenuWindowReference {
        weak var anchor: NSView?
    }

    private struct MenuWindowAnchor: NSViewRepresentable {
        let reference: MenuWindowReference

        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            reference.anchor = view
            return view
        }

        func updateNSView(_ view: NSView, context: Context) {
            reference.anchor = view
        }
    }

    @Bindable var model: CompanionModel
    let openStudio: () -> Void
    @State private var menuWindow = MenuWindowReference()
    @State private var showDiagnostics = false
    @State private var showUsage = false
    @State private var copied = false

    private var language: TonariLanguage { model.language }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Tonari").font(.headline)
                Spacer()
                Label(language.text("app.running"), systemImage: "circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                row(language.text("monitor.title"), language.text(model.health.localizationKey))
                row(language.text("session.project"), model.display.projectName ?? "—")
                row(language.text("session.title"), model.display.sessionID.map { String($0.prefix(8)) } ?? "—")
                if let task = model.display.taskName { row(language.text("session.task"), task) }
                let statusKey = model.display.failureCode?.localizationKey
                    ?? (model.display.activity == .receivedPrompt ? "agent.receivedPrompt" : model.display.status.localizationKey)
                row(language.text("agent.title"), language.text(statusKey))
                if let timestamp = model.display.updatedAt {
                    row(language.text("common.lastObserved"), dateLabel(timestamp, time: .standard))
                }

                HStack {
                    Button(language.text(model.health == .needsFolder || model.health == .inaccessible
                                         ? "folder.authorize" : "folder.change"), action: authorizeFromMenu)
                    if model.health != .needsFolder {
                        Button(language.text("monitor.stop"), action: model.stopMonitoring)
                            .disabled(model.requestingFolder)
                    }
                    Spacer()
                    sessionMenu
                }
                if model.health != .needsFolder && model.health != .inaccessible {
                    Button(language.text("hook.setup")) {
                        dismissMenuThen(model.setupHooks)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                row(language.text("bluetooth.title"), language.text(model.peripheral.status.localizationKey))
                row(language.text("bluetooth.connected"), phoneLabel(model.peripheral.connectedPhoneID))
                if model.peripheral.pairedPhoneID != nil {
                    row(language.text("bluetooth.paired"), phoneLabel(model.peripheral.pairedPhoneID))
                }
                if !model.peripheral.keychainAvailable {
                    Text(language.text("pairing.keychainUnavailable")).font(.caption).foregroundStyle(.secondary)
                }

                HStack {
                    Button(language.text(model.peripheral.enabled ? "bluetooth.stop" : "bluetooth.start")) {
                        model.peripheral.setEnabled(!model.peripheral.enabled)
                    }
                    if model.peripheral.pairedPhoneID != nil {
                        Button(language.text("pairing.unpair"), role: .destructive, action: model.peripheral.forgetPhone)
                    } else if model.peripheral.keychainAvailable {
                        Button(language.text(model.peripheral.pairingCode == nil ? "pairing.start" : "pairing.stop")) {
                            if model.peripheral.pairingCode == nil {
                                model.peripheral.beginPairing()
                            } else {
                                model.peripheral.closePairing()
                            }
                        }
                        .disabled(model.peripheral.status != .advertising)
                    } else {
                        Button(language.text("pairing.clear"), role: .destructive, action: model.peripheral.forgetPhone)
                    }
                }

                if let code = model.peripheral.pairingCode {
                    pairingInstructions(code)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text(language.text("settings.title")).font(.subheadline.weight(.semibold))
                Picker(language.text("settings.language"), selection: $model.language) {
                    ForEach(TonariLanguage.allCases, id: \.self) { option in
                        Text(verbatim: option.name).tag(option)
                    }
                }
                .pickerStyle(.menu)
                Toggle(language.text("settings.autoStart"), isOn: $model.autoStart)
                Toggle(language.text("settings.shareProject"), isOn: $model.shareProject)
                Toggle(language.text("settings.shareTask"), isOn: $model.shareTask)
                Toggle(language.text("settings.shareUsage"), isOn: $model.shareUsage)
            }

            DisclosureGroup(language.text("usage.title"), isExpanded: $showUsage) {
                if showUsage {
                    usageDetails
                        .padding(.top, 5)
                }
            }

            DisclosureGroup(language.text("diagnostic.title"), isExpanded: $showDiagnostics) {
                if model.diagnostics.isEmpty {
                    Text(language.text("diagnostic.empty")).foregroundStyle(.secondary).padding(.top, 4)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(model.diagnostics.reversed()) { entry in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(entry.time, style: .time)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Text(entry.localized(in: language)).font(.caption)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                    }
                    .frame(maxHeight: 104)
                    .padding(.top, 5)
                }
            }

            HStack {
                Toggle(language.text("desktop.room"), isOn: Binding(
                    get: { model.crossing.enabled }, set: model.crossing.setEnabled
                ))
                .toggleStyle(.switch)
                .fixedSize()
                Button(action: openStudioFromMenu) { Label("Tonari Studio", systemImage: "square.stack.3d.up") }
                Spacer()
                Button(language.text("app.quit"), action: model.quit)
                    .keyboardShortcut("q", modifiers: .command)
            }
        }
        .controlSize(.small)
        .padding(14)
        .frame(width: 362)
        .background {
            MenuWindowAnchor(reference: menuWindow)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .environment(\.locale, language.locale)
        .onChange(of: model.peripheral.pairingCode) { _, _ in copied = false }
    }

    private func openStudioFromMenu() {
        dismissMenuThen(openStudio)
    }

    private func authorizeFromMenu() {
        dismissMenuThen(model.chooseFolder)
    }

    private func dismissMenuThen(_ action: @escaping @MainActor () -> Void) {
        menuWindow.anchor?.window?.close()
        DispatchQueue.main.async { action() }
    }

    @ViewBuilder
    private var usageDetails: some View {
        if model.health == .needsFolder || model.health == .inaccessible {
            VStack(alignment: .leading, spacing: 5) {
                Text(language.text("usage.authorize")).foregroundStyle(.secondary)
                Button(language.text("folder.authorize"), action: authorizeFromMenu)
            }
        } else if let usage = model.latestUsage {
            TimelineView(.explicit(usage.displayDates)) { context in
                let now = max(Date(), context.date)
                VStack(alignment: .leading, spacing: 4) {
                    if let primary = usage.primary {
                        usageWindow(primary, fallback: language.text("usage.primary"), observed: usage, at: now)
                    }
                    if let secondary = usage.secondary {
                        usageWindow(secondary, fallback: language.text("usage.secondary"), observed: usage, at: now)
                    }
                    row(language.text("common.lastObserved"), dateLabel(usage.observedAt))
                }
            }
        } else {
            Text(language.text("usage.noRecords")).foregroundStyle(.secondary)
        }
    }

    private func usageWindow(_ window: CodexUsage.Window, fallback: String, observed: CodexUsage, at now: Date) -> some View {
        let name: String
        if let minutes = window.windowMinutes {
            if minutes.isMultiple(of: 1_440) {
                name = language.text("usage.days", String(minutes / 1_440))
            } else if minutes.isMultiple(of: 60) {
                name = language.text("usage.hours", String(minutes / 60))
            } else {
                name = language.text("usage.minutes", String(minutes))
            }
        } else {
            name = fallback
        }
        let resetPassed = window.resetsAt.map { $0 <= now } ?? false
        let percent = (Double(window.remainingPercent) / 100)
            .formatted(.percent.precision(.fractionLength(0)).locale(language.locale))
        let value: String
        if resetPassed {
            value = language.text("usage.resetPending")
        } else if now >= observed.staleAt {
            value = language.text("usage.previous", percent)
        } else {
            value = percent
        }
        return VStack(alignment: .leading, spacing: 2) {
            row(language.text("usage.remaining", name), value)
            if let reset = window.resetsAt, !resetPassed {
                row(language.text("usage.resetsAt"), dateLabel(reset))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var sessionMenu: some View {
        let sessions = model.sessions.sorted.filter { $0.parentID == nil }
        return Menu {
            Button {
                model.selectSession(nil)
            } label: {
                if model.selectedSessionID == nil {
                    Label(language.text("session.followLatest"), systemImage: "checkmark")
                } else {
                    Text(language.text("session.followLatest"))
                }
            }
            if !sessions.isEmpty { Divider() }
            ForEach(sessions, id: \.id) { session in
                Button {
                    model.selectSession(session.id)
                } label: {
                    let shortID = String(session.id.prefix(8))
                    let title = (session.title ?? session.projectName).map { "\($0) · \(shortID)" } ?? shortID
                    if model.selectedSessionID == session.id {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
        } label: {
            Text(language.text(model.selectedSessionID == nil ? "session.follow" : "session.pinned"))
        }
        .disabled(sessions.isEmpty)
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func pairingInstructions(_ code: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(language.text("pairing.instructions", model.peripheral.advertisedName))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(code)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .accessibilityLabel(Text(language.text("pairing.code")))
            Button(language.text(copied ? "pairing.copied" : "pairing.copy")) {
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(code, forType: .string)
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
        }
    }

    private func phoneLabel(_ id: String?) -> String {
        id.map { "iPhone · \($0.prefix(8))" } ?? "—"
    }

    private func dateLabel(_ date: Date, time: Date.FormatStyle.TimeStyle = .shortened) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: time).locale(language.locale))
    }
}
