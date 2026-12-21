import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct DevicePicker: View {
    let model: ConnectionModel
    @Binding var showsCodexUsage: Bool
    @Binding var language: AppLanguage
    @State private var pairingCode = ""
    @State private var confirmsUnpair = false
    @State private var showsProfilePicker = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.appStrings) private var strings

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker(strings.text("settings.language"), selection: $language) {
                        ForEach(AppLanguage.allCases) { choice in
                            Text(choice.nativeName ?? strings.text("settings.systemLanguage")).tag(choice)
                        }
                    }
                    .pickerStyle(.menu)
                }
                RoomStylePicker()
                Section {
                    Toggle(strings.text("weather.title"), isOn: Binding(
                        get: { model.weather.enabled }, set: model.weather.setEnabled
                    ))
                    if model.weather.enabled {
                        Text(strings.text(model.weather.status)).font(.footnote).foregroundStyle(.secondary)
                        if model.weather.status == "weather.denied" {
                            Button(strings.text("settings.openSystem")) {
                                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                            }
                        }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(strings.text("weather.help"))
                        if let url = URL(string: "https://open-meteo.com/") {
                            Link("Open-Meteo · CC BY 4.0", destination: url)
                        }
                    }
                }
                profileSettings
                Section(strings.text("connection.bluetooth")) {
                    LabeledContent(strings.text("connection.status"), value: strings.text(model.statusKey))
                    if let noticeKey = model.noticeKey {
                        Text(strings.text(noticeKey))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if model.availability == .poweredOff {
                        Text(strings.text("connection.enableBluetooth"))
                            .font(.footnote)
                    }
                    if model.availability == .unauthorized {
                        Button(strings.text("settings.openSystem")) {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    }
                }
                if let device = model.pairedDevice {
                    Section(strings.text("connection.pairedMac")) {
                        Label(displayName(device), systemImage: "laptopcomputer")
                        Button(strings.text("connection.reconnect"), action: model.reconnect)
                            .disabled(
                                !model.canUseBluetooth || model.phase == .connecting || model.phase == .authenticating
                                    || model.phase == .syncing)
                        Button(strings.text("connection.unpair"), role: .destructive) { confirmsUnpair = true }
                    }
                } else {
                    availableDevices
                    if model.phase == .awaitingCode { codeEntry }
                }
                Section {
                    Toggle(strings.text("connection.autoReconnect"), isOn: Binding(
                        get: { model.automaticallyReconnects }, set: model.setAutomaticallyReconnects
                    ))
                }
                Section {
                    Toggle(strings.text("usage.showLantern"), isOn: $showsCodexUsage)
                } footer: {
                    Text(strings.text("usage.lanternHelp"))
                }
            }
            .navigationTitle(strings.text("settings.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(strings.text("common.done")) { dismiss() }
                }
            }
            .confirmationDialog(strings.text("connection.confirmUnpair"), isPresented: $confirmsUnpair, titleVisibility: .visible) {
                Button(strings.text("connection.unpair"), role: .destructive, action: model.unpair)
                Button(strings.text("common.cancel"), role: .cancel) {}
            } message: {
                Text(strings.text("connection.unpairHelp"))
            }
            .onChange(of: model.selected?.id) { _, _ in pairingCode = "" }
        }
        .fileImporter(
            isPresented: $showsProfilePicker,
            allowedContentTypes: [UTType(importedAs: "io.tonari.character-profile", conformingTo: .json)]
        ) { result in
            switch result {
            case .success(let url): model.character.importProfile(from: url)
            case .failure: model.character.couldNotReadImportedProfile()
            }
        }
    }

    private var profileSettings: some View {
        let character = model.character
        return Section {
            Button(strings.text("profile.import")) { showsProfilePicker = true }
                .disabled(character.isLoadingProfile || character.receivingProfileID != nil)
            if character.isLoadingProfile || character.receivingProfileID != nil {
                ProgressView(strings.text("profile.loading"))
            } else if character.hasImportedProfile {
                Label(strings.text("profile.active"), systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            }
            if let error = character.profileErrorKey {
                Text(strings.text(error)).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text(strings.text("profile.title"))
        } footer: {
            Text(strings.text("profile.help"))
        }
    }

    private var availableDevices: some View {
        Section(strings.text("connection.nearbyMacs")) {
            if model.devices.isEmpty {
                Text(strings.text("connection.discoveryHelp"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(model.devices) { device in
                Button {
                    model.select(device)
                } label: {
                    HStack {
                        Label(displayName(device), systemImage: "laptopcomputer")
                        Spacer()
                        if model.selected?.id == device.id { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }
                }
                .disabled(!model.canUseBluetooth || (model.selected?.id == device.id && model.phase != .offline))
            }
            if model.phase == .discovering {
                ProgressView(strings.text("connection.scanning"))
            } else {
                Button(strings.text("connection.scan"), action: model.scan)
                    .disabled(!model.canUseBluetooth || model.phase == .authenticating)
            }
        }
    }

    private var codeEntry: some View {
        Section(strings.text("connection.pairingSection")) {
            Text(strings.text("connection.pairingHelp"))
                .font(.footnote)
                .foregroundStyle(.secondary)
            SecureField(strings.text("connection.pairingKey"), text: $pairingCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(submitCode)
            Button(strings.text("connection.pair"), action: submitCode)
                .disabled(pairingCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func displayName(_ device: CompanionDevice) -> String {
        // The old placeholder may be present in a saved pairing record.
        device.name.isEmpty || device.name == "未命名 Mac" ? strings.text("connection.unnamedMac") : device.name
    }

    private func submitCode() {
        model.pair(using: pairingCode)
        if model.phase != .awaitingCode { pairingCode = "" }
    }
}
