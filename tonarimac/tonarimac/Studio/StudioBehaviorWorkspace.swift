import AppKit
import SwiftUI

struct StudioResourceBoard: View {
    let configuration: StudioBehaviorEditor
    let language: TonariLanguage
    let accent: Color
    @Binding var showsAnimations: Bool
    let edit: (StudioActionAsset) -> Void
    let delete: (StudioActionAsset) -> Void
    @State private var playing: String?
    @State private var revision = 0
    @State private var previewFinished = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if showsAnimations {
                    Button {
                        showsAnimations = false
                        playing = nil
                    } label: {
                        Label(t("backToCharacters"), systemImage: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                    Text(configuration.characterName).font(.headline).lineLimit(1)
                } else {
                    Text(t("characters")).font(.title2.bold())
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading) {
                    if showsAnimations {
                        section(assets: configuration.assets)
                    } else {
                        StudioCharacterCard(configuration: configuration, language: language, accent: accent) {
                            showsAnimations = true
                        }
                        .frame(width: 240)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(15)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onDisappear { playing = nil }
    }

    private func section(assets: [StudioActionAsset]) -> some View {
        let bound = configuration.boundAssetIDs
        return VStack(alignment: .leading, spacing: 6) {
            if assets.isEmpty {
                Text(t("emptyLibrary")).font(.caption).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 143, maximum: 185), spacing: 8)],
                          alignment: .leading, spacing: 8) {
                    ForEach(assets) { card($0, isBound: bound.contains($0.id)) }
                }
            }
        }
    }

    private func card(_ asset: StudioActionAsset, isBound: Bool) -> some View {
        let active = asset.id == playing
        let isPlaying = active && !previewFinished
        return VStack(alignment: .leading, spacing: 5) {
            Button {
                revision += 1
                playing = isPlaying ? nil : asset.id
                previewFinished = false
            } label: {
                StudioActionArt(asset: asset, playRevision: active ? revision : nil) {
                    if playing == asset.id { previewFinished = true }
                }
                    .frame(height: 92)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: isPlaying ? "stop.fill" : "play.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .frame(width: 22, height: 22)
                            .background(.black.opacity(0.68), in: Circle())
                            .padding(4)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(asset.motion == nil)
            .accessibilityLabel(language.text("studio.previewResource", asset.name(in: language)))
            .help(t(isPlaying ? "stopPreview" : "play"))
            Text(asset.name(in: language)).font(.callout.weight(.medium)).lineLimit(1)
                .help(asset.name(in: language))
            HStack(spacing: 4) {
                StudioAssetBadge(title: t(isBound ? "assetBound" : "assetUnbound"),
                                 color: isBound ? accent : .secondary)
                if asset.isDefaultAsset {
                    StudioAssetBadge(title: t("defaultAsset"), color: .secondary)
                }
            }
            HStack(spacing: 5) {
                Text(language.text("studio.resourceFrames", asset.motion?.frames.count ?? 0)).lineLimit(1)
                Spacer(minLength: 0)
                Button { edit(asset) } label: { Image(systemName: "pencil") }
                    .help(t("editAction")).accessibilityLabel(language.text("studio.openResource", asset.name(in: language)))
                Button(role: .destructive) { delete(asset) } label: { Image(systemName: "trash") }
                    .help(t("deleteAction")).accessibilityLabel(t("deleteAction"))
            }
            .buttonStyle(.borderless).font(.caption).foregroundStyle(.secondary)
        }
        .padding(7)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7).strokeBorder(active ? accent : .white.opacity(0.10))
                .allowsHitTesting(false)
        }
    }

    private func t(_ key: String) -> String { language.text("studio." + key) }
}

struct StudioAssetBadge: View {
    let title: String
    let color: Color

    var body: some View {
        Text(title)
            .font(.caption2.weight(.medium))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(color)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 4))
    }
}

private struct StudioCharacterCard: View {
    let configuration: StudioBehaviorEditor
    let language: TonariLanguage
    let accent: Color
    let open: () -> Void

    @State private var nameDraft: String?
    private var trimmedName: String { nameDraft?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 8) {
                    cover.frame(height: 128)
                    if nameDraft == nil {
                        HStack {
                            Text(configuration.characterName).font(.headline).lineLimit(2)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(nameDraft != nil || !configuration.loaded)
            .accessibilityLabel(language.text("studio.openCharacter", configuration.characterName))

            if nameDraft != nil {
                TextField(t("characterName"), text: Binding(
                    get: { nameDraft ?? "" },
                    set: { nameDraft = String($0.prefix(80)) }
                ))
                .textFieldStyle(.roundedBorder)
                .onSubmit(saveName)
                HStack {
                    Spacer(minLength: 0)
                    Button(t("cancelAction")) { nameDraft = nil }
                    Button(t("save"), action: saveName)
                        .buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
                        .disabled(trimmedName.isEmpty)
                }
            } else {
                Button {
                    nameDraft = configuration.characterName
                } label: {
                    Label(t("renameCharacter"), systemImage: "pencil")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(9)
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private var cover: some View {
        if let animation = configuration.assets.first(where: { $0.motion != nil }) {
            StudioActionArt(asset: animation, inset: 10)
        } else {
            Image(systemName: "person.crop.square")
                .font(.system(size: 35)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
        }
    }

    private func saveName() {
        guard !trimmedName.isEmpty else { return }
        configuration.renameCharacter(trimmedName)
        nameDraft = nil
    }

    private func t(_ key: String) -> String { language.text("studio." + key) }
}

struct StudioBehaviorWorkspace: View {
    private enum PreviewTarget: Equatable {
        case binding(UUID)
        case animation(String)
    }

    private struct Preview {
        let target: PreviewTarget
        let revision: Int
        var isPlaying = true
    }

    let editor: StudioBehaviorEditor
    let language: TonariLanguage
    let accent: Color
    let requestExport: () -> Void
    let requestSync: () -> Void

    @State private var selectedTrigger = StudioTrigger.idleRandom
    @State private var selectedRuleID: UUID?
    @State private var isAddingRule = false
    @State private var preview: Preview?

    private var rules: [StudioBehaviorRule] { editor.configuration[selectedTrigger] }
    private var currentRuleID: UUID? {
        if let selectedRuleID, rules.contains(where: { $0.id == selectedRuleID }) {
            return selectedRuleID
        }
        return rules.first?.id
    }
    private var addsBinding: Bool { isAddingRule || rules.isEmpty }

    var body: some View {
        GeometryReader { geometry in
            let sidebarWidth = min(265, max(202, geometry.size.width * 0.24))
            VStack(spacing: 0) {
                toolbar
                Divider()
                HStack(spacing: 0) {
                    triggerList
                        .frame(width: sidebarWidth)
                        .background(Color(white: 0.09))
                    Divider()
                    detail
                }
                if editor.error != nil || editor.busy || editor.exportedURL != nil || editor.notice != nil || editor.dirty {
                    Divider()
                    status
                }
            }
        }
        .onDisappear { preview = nil }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Button(t("cancelAction")) {
                editor.discardChanges()
                selectedRuleID = nil
                isAddingRule = false
                preview = nil
            }
            .disabled(!editor.loaded || !editor.dirty || editor.busy)
            Button(t("save"), action: editor.save).disabled(!editor.loaded || !editor.dirty || editor.busy)
            Button(action: requestExport) {
                Label(t(editor.dirty ? "saveExportProfile" : "exportProfile"), systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.bordered)
            .disabled(!editor.loaded || editor.busy)
            Button(action: requestSync) {
                Label(language.text(editor.dirty ? "profileSync.saveAndSync" : "profileSync.sync"),
                      systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
            .disabled(!editor.loaded || editor.busy)
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
    }

    private var triggerList: some View {
        let availableIDs = Set(editor.assets.lazy.filter { $0.motion != nil }.map(\.id))
        return ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(StudioTrigger.allCases, id: \.self) { trigger in
                    let counts = editor.animationCounts(for: trigger, availableIDs: availableIDs)
                    Button {
                        guard selectedTrigger != trigger else { return }
                        selectedTrigger = trigger
                        selectedRuleID = nil
                        isAddingRule = false
                        preview = nil
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: trigger.icon)
                                .frame(width: 19).foregroundStyle(accent).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title(trigger)).fixedSize(horizontal: false, vertical: true)
                                if editor.loaded, counts.playable == 0 {
                                    Text(t(counts.bound == 0 ? "actionUnbound" : "actionInactive"))
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 4)
                            if counts.playable > 0 {
                                Text(counts.playable, format: .number)
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 7)
                        .background(trigger == selectedTrigger ? accent.opacity(0.16) : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(trigger == selectedTrigger ? .isSelected : [])
                }
            }
            .padding(10)
        }
    }

    private var detail: some View {
        let assets = editor.assets
        let assetsByID = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, $0) })
        let assetsByRule = Dictionary(uniqueKeysWithValues: rules.compactMap { rule in
            editor.displayedID(rule.assetID).flatMap { assetsByID[$0] }.map { (rule.id, $0) }
        })
        let total = rules.reduce(0) { total, rule in
            total + (assetsByRule[rule.id]?.motion != nil ? rule.weight : 0)
        }
        let boundIDs = editor.boundAssetIDs(for: selectedTrigger)
        let firstUnboundID = assets.first(where: { $0.motion != nil && !boundIDs.contains($0.id) })?.id
        let selectedID = addsBinding ? nil : currentRuleID.flatMap { assetsByRule[$0]?.id }
        let candidates = assets.filter { asset in
            asset.motion != nil && (asset.id == selectedID || !boundIDs.contains(asset.id))
        }

        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title(selectedTrigger)).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                        Text(hint).font(.callout).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    bindingHeader(hasUnboundAnimations: firstUnboundID != nil) {
                        if let firstUnboundID { proxy.scrollTo(firstUnboundID) }
                    }
                    if editor.loaded {
                        if rules.isEmpty {
                            Text(t("actionUnbound")).font(.callout).foregroundStyle(.secondary)
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240, maximum: 296), spacing: 8)],
                                      alignment: .leading, spacing: 8) {
                                ForEach(rules) { rule in
                                    bindingCard(rule, asset: assetsByRule[rule.id], total: total).id(rule.id)
                                }
                            }
                        }
                    }

                    Divider()
                    animations(candidates, selectedID: selectedID,
                               emptyMessage: assets.isEmpty ? "emptyLibrary" : "noAvailableAnimations")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
            .id(selectedTrigger)
            .onChange(of: selectedRuleID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func bindingHeader(hasUnboundAnimations: Bool, revealAnimations: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(t("currentBindings")).font(.headline).accessibilityAddTraits(.isHeader)
            if isAddingRule {
                Button(t("cancelAction")) { isAddingRule = false }
            } else if !rules.isEmpty {
                Button {
                    isAddingRule = true
                    revealAnimations()
                } label: {
                    Label(t("addBehavior"), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
                .disabled(!hasUnboundAnimations || editor.busy || !editor.hasRoomForRule)
            }
            Button(t("restoreDefaults")) {
                editor.restore(selectedTrigger)
                selectedRuleID = nil
                isAddingRule = false
                preview = nil
            }
            .disabled(!editor.loaded || editor.busy || (rules.isEmpty && selectedTrigger.defaults.isEmpty))
            .fixedSize()
            Spacer(minLength: 0)
        }
    }

    private func animations(_ assets: [StudioActionAsset], selectedID: String?, emptyMessage: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(t("availableAnimations")).font(.headline).accessibilityAddTraits(.isHeader)
            if !editor.loaded {
                if editor.error == nil { ProgressView().controlSize(.small) }
            } else if assets.isEmpty {
                Text(t(emptyMessage)).font(.callout).foregroundStyle(.secondary)
            } else {
                Text(t(addsBinding ? "addAnimationHint" : "replaceAnimationHint"))
                    .font(.caption).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 114, maximum: 158), spacing: 8)],
                          alignment: .leading, spacing: 8) {
                    ForEach(assets) { asset in
                        animationCard(asset, isSelected: asset.id == selectedID).id(asset.id)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func animationCard(_ asset: StudioActionAsset, isSelected: Bool) -> some View {
        let target = PreviewTarget.animation(asset.id)
        let name = asset.name(in: language)
        return Button {
            assign(asset)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                artwork(asset, target: target, inset: 6).frame(height: 67)
                Text(name).font(.callout.weight(.medium)).lineLimit(2)
                    .frame(minHeight: 29, alignment: .topLeading)
                HStack {
                    if asset.isDefaultAsset {
                        StudioAssetBadge(title: t("defaultAsset"), color: .secondary)
                    }
                    Spacer(minLength: 0)
                }
                .frame(height: 15)
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? accent.opacity(0.14) : Color(white: 0.13),
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(isSelected ? accent : .white.opacity(0.08))
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(editor.busy || asset.motion == nil || (addsBinding && !editor.hasRoomForRule))
        .accessibilityLabel(language.text("studio.assignAnimation", name))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(name)
        .overlay(alignment: .topTrailing) {
            previewButton(asset, target: target)
                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 5))
                .padding(9)
        }
    }

    private func bindingCard(_ rule: StudioBehaviorRule, asset: StudioActionAsset?, total: Int) -> some View {
        let isSelected = !addsBinding && rule.id == currentRuleID
        let animationName = asset?.name(in: language) ?? t("behaviorMissingAction")
        let target = PreviewTarget.binding(rule.id)
        let name = behaviorName(for: rule, animationName: animationName)
        let ratio = total == 0 ? 0 : Double(rule.weight) / Double(total)
        let percent = ratio.formatted(.percent.precision(.fractionLength(0...1)).locale(language.locale))

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                HStack(spacing: 7) {
                    if let asset {
                        artwork(asset, target: target, inset: 2).frame(width: 32, height: 32)
                    } else {
                        Image(systemName: "photo").foregroundStyle(.secondary).frame(width: 32, height: 32)
                    }
                    Text(animationName).font(.callout.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

                if let asset { previewButton(asset, target: target) }
                Button(role: .destructive) {
                    editor.remove(selectedTrigger, id: rule.id)
                    if selectedRuleID == rule.id { selectedRuleID = nil }
                    if rules.isEmpty { isAddingRule = false }
                    if preview?.target == target { preview = nil }
                } label: {
                    Image(systemName: "trash").frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.borderless).help(t("removeBehavior")).accessibilityLabel(t("removeBehavior"))
            }
            HStack(alignment: .bottom, spacing: 7) {
                TextField(t("behaviorName"), text: field(rule, \.name) { String($0.prefix(80)) },
                          prompt: Text(name == animationName ? t("behaviorName") : name))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(t("behaviorName"))
                    .frame(minWidth: 70)
                ruleWeight(rule)
                Text(asset?.motion == nil ? "–" : percent)
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(asset?.motion != nil && rule.weight > 0 ? accent : .secondary)
                    .frame(minWidth: 44, minHeight: 21, alignment: .trailing)
                    .accessibilityLabel(t("probability"))
                    .accessibilityValue(asset?.motion == nil ? "–" : percent)
                    .allowsHitTesting(false)
            }
        }
        .controlSize(.small)
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            Button {
                isAddingRule = false
                selectedRuleID = rule.id
                if case .binding(let id) = preview?.target, id != rule.id { preview = nil }
            } label: {
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? accent.opacity(0.15) : Color(white: 0.13))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(isSelected ? accent.opacity(0.8) : .white.opacity(0.08))
                            .allowsHitTesting(false)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(language.text("studio.selectBinding", animationName))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .help(animationName)
        }
        .disabled(editor.busy)
    }

    private func ruleWeight(_ rule: StudioBehaviorRule) -> some View {
        let weight = field(rule, \.weight) { max(0, min(100, $0)) }
        return VStack(alignment: .leading, spacing: 2) {
            Text(t("weight")).font(.caption2).foregroundStyle(.secondary)
                .allowsHitTesting(false)
            HStack(spacing: 3) {
                TextField(t("weight"), value: weight, format: .number)
                    .textFieldStyle(.roundedBorder).frame(width: 39).accessibilityLabel(t("weight"))
                Stepper(t("weight"), value: weight, in: 0...100).labelsHidden()
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func artwork(_ asset: StudioActionAsset, target: PreviewTarget, inset: CGFloat) -> some View {
        let revision = preview?.target == target ? preview?.revision : nil
        return StudioActionArt(asset: asset, inset: inset, playRevision: revision) {
            if let revision, preview?.target == target, preview?.revision == revision {
                preview?.isPlaying = false
            }
        }
    }

    private func previewButton(_ asset: StudioActionAsset, target: PreviewTarget) -> some View {
        let isPlaying = preview?.target == target && preview?.isPlaying == true
        return Button {
            if isPlaying {
                preview = nil
            } else {
                preview = Preview(target: target, revision: (preview?.revision ?? 0) + 1)
            }
        } label: {
            Image(systemName: isPlaying ? "stop.fill" : "play.fill")
                .font(.caption2.weight(.semibold))
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(asset.motion == nil)
        .accessibilityLabel(isPlaying ? t("stopPreview") : language.text("studio.previewResource", asset.name(in: language)))
        .help(t(isPlaying ? "stopPreview" : "play"))
    }

    private func assign(_ asset: StudioActionAsset) {
        if addsBinding {
            guard let id = editor.add(selectedTrigger, assetID: asset.id) else { return }
            selectedRuleID = id
            isAddingRule = false
        } else if let id = currentRuleID {
            let changed = editor.replaceAnimation(selectedTrigger, ruleID: id, assetID: asset.id)
            if changed, preview?.target == .binding(id) { preview = nil }
        }
    }

    private var status: some View {
        HStack {
            if let error = editor.error {
                Label(t(error), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else if editor.busy {
                ProgressView().controlSize(.small)
                Text(t("working"))
            } else if let url = editor.exportedURL {
                Label(language.text("studio.profileExported", url.lastPathComponent), systemImage: "checkmark.circle")
                    .foregroundStyle(accent)
                Button(t("showInFinder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .fixedSize()
            } else if let notice = editor.notice {
                Label(t(notice), systemImage: "checkmark.circle").foregroundStyle(accent)
            } else if editor.dirty {
                Text(t("unsaved")).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .font(.caption)
        .padding(.horizontal, 15).frame(minHeight: 31)
    }

    private var hint: String {
        switch selectedTrigger {
        case .idleUsageLow, .usageExhausted, .idleUsageRecovering:
            return t("triggerHint." + selectedTrigger.rawValue)
        default: break
        }
        if selectedTrigger == .idleRandom && editor.configuration[.idleRandom].allSatisfy({ $0.weight == 0 }) {
            return t("randomDisabled")
        }
        return t(selectedTrigger == .workStarted ? "startHint" : "weightHint")
    }

    private func field<Value>(_ rule: StudioBehaviorRule, _ path: WritableKeyPath<StudioBehaviorRule, Value>,
                              sanitize: @escaping (Value) -> Value) -> Binding<Value> {
        let trigger = selectedTrigger
        return Binding(get: { editor.configuration[trigger].first(where: { $0.id == rule.id })?[keyPath: path] ?? rule[keyPath: path] },
                       set: { editor.update(trigger, id: rule.id, path: path, value: sanitize($0)) })
    }

    private func behaviorName(for rule: StudioBehaviorRule, animationName: String) -> String {
        if let role = StudioBuiltinAction(assetID: rule.assetID), role != role.frameSet {
            return t("builtin." + role.rawValue)
        }
        return animationName
    }

    private func title(_ trigger: StudioTrigger) -> String { t("trigger." + trigger.rawValue) }
    private func t(_ key: String) -> String { language.text("studio." + key) }
}
