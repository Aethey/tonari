import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct StudioWorkspace: View {
    private enum Page: String, CaseIterable {
        case editor, resourceBoard, behaviors
    }

    private enum CanvasZoom: Int, CaseIterable {
        case fit = 0, quarter = 25, half = 50, actual = 100, double = 200

        var scale: CGFloat? { self == .fit ? nil : CGFloat(rawValue) / 100 }
    }

    private enum FileChoice {
        case sheet, sequence, batchSheets, replacement, png, package, profile
        var type: UTType {
            switch self {
            case .sheet, .sequence, .batchSheets, .replacement: .image
            case .png, .package, .profile: .folder
            }
        }
        var multiple: Bool { self == .sequence || self == .batchSheets }
    }

    private enum Pending: Identifiable {
        case new, importSheet(StudioFileAccess), importSequence([StudioFileAccess])
        case open(StudioLibraryEntry), openBuiltin(StudioBuiltinAction), delete(StudioActionAsset)
        case restoreBuiltin(StudioBuiltinAction)

        var id: String {
            switch self {
            case .new: "new"
            case .importSheet: "import"
            case .importSequence: "sequence"
            case .open(let entry): "open-" + entry.id.uuidString
            case .openBuiltin(let action): "open-" + action.assetID
            case .delete(let asset): "delete-" + asset.id
            case .restoreBuiltin(let action): "restore-" + action.assetID
            }
        }

        var replacesDraft: Bool {
            switch self {
            case .new, .importSheet, .importSequence, .open, .openBuiltin: true
            case .delete, .restoreBuiltin: false
            }
        }

        var titleKey: String {
            switch self {
            case .delete: "deleteAction"
            case .restoreBuiltin: "restoreBuiltinTitle"
            default: "unsavedActionTitle"
            }
        }

        var destructiveKey: String {
            switch self {
            case .delete: "delete"
            case .restoreBuiltin: "restoreBuiltin"
            default: "discard"
            }
        }
    }

    let editor: StudioEditor
    let behaviors: StudioBehaviorEditor
    let companion: CompanionModel
    let profileSync: StudioProfileSync
    @State private var page = Page.editor
    @State private var showsCharacterAnimations = false
    @State private var hasBoardReturn = false
    @State private var zoom = CanvasZoom.fit
    @State private var fileChoice = FileChoice.sheet
    @State private var choosingFile = false
    @State private var dropTarget = false
    @State private var pending: Pending?
    @State private var dropFrameID: UUID?
    @State private var showsProfileSync = false

    private let accent = Color(red: 0.79, green: 0.71, blue: 1.0)
    private let panel = Color(red: 0.10, green: 0.10, blue: 0.13)
    private let background = Color(red: 0.07, green: 0.07, blue: 0.09)
    private var language: TonariLanguage { companion.language }

    var body: some View {
        VStack(spacing: 0) {
            navigation
            Divider()
            switch page {
            case .editor:
                spriteEditor
                    .disabled(behaviors.busy)
            case .resourceBoard:
                StudioResourceBoard(configuration: behaviors, language: language, accent: accent,
                                    showsAnimations: $showsCharacterAnimations,
                                    edit: editResource, delete: { request(.delete($0)) })
                    .disabled(editor.busy || behaviors.busy)
                Divider()
                statusBar
            case .behaviors:
                StudioBehaviorWorkspace(editor: behaviors, language: language, accent: accent,
                                        requestExport: { choose(.profile) }, requestSync: startProfileSync)
                    .disabled(editor.busy)
            }
        }
        .background(background)
        .foregroundStyle(.primary)
        .preferredColorScheme(.dark)
        .tint(accent)
        .environment(\.locale, language.locale)
        .sheet(isPresented: $showsProfileSync, onDismiss: profileSync.cancel) {
            StudioProfileSyncDialog(sync: profileSync, language: language, accent: accent,
                                    canRetry: !behaviors.busy, retry: startProfileSync,
                                    close: { showsProfileSync = false })
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [fileChoice.type],
                      allowsMultipleSelection: fileChoice.multiple) { result in
            let urls: [URL]
            switch result {
            case .success(let selected):
                urls = selected
            case .failure(let error):
                let issue = error as NSError
                if issue.domain != NSCocoaErrorDomain || issue.code != NSUserCancelledError {
                    if fileChoice == .profile {
                        behaviors.reportExportError()
                    } else {
                        editor.report(fileChoice.type == .image ? .image : .destination)
                    }
                }
                return
            }
            guard let url = urls.first else { return }
            switch fileChoice {
            case .sheet: request(.importSheet(StudioFileAccess(url)))
            case .sequence: request(.importSequence(urls.map(StudioFileAccess.init)))
            case .batchSheets: editor.importSheetsToLibrary(urls.map(StudioFileAccess.init))
            case .replacement: editor.replaceFrame(with: url)
            case .png: editor.export(to: url, kind: .frames)
            case .package: editor.export(to: url, kind: .package)
            case .profile: behaviors.export(to: url)
            }
        }
        .confirmationDialog(t(pending?.titleKey ?? "unsavedActionTitle"),
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            presenting: pending) { item in
            if item.replacesDraft {
                Button(t("saveAndContinue")) {
                    pending = nil
                    editor.save { execute(item) }
                }
                .disabled(!editor.canSave)
            }
            Button(t(item.destructiveKey), role: .destructive) {
                pending = nil
                execute(item)
            }
            Button(t("cancelAction"), role: .cancel) { pending = nil }
        } message: { item in
            if case .delete(let asset) = item {
                Text(deleteMessage(for: asset))
            } else if case .restoreBuiltin = item {
                Text(t("restoreBuiltinBody"))
            }
        }
        .onChange(of: page) { _, selected in
            dropTarget = false
            if selected != .editor { editor.pause() }
        }
        .onChange(of: editor.document.id) { _, _ in zoom = .fit }
        .task(id: editor.libraryRevision) { await behaviors.refresh() }
        .task(id: editor.playbackVersion) { await editor.animate() }
    }

    private var navigation: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 16)).foregroundStyle(accent).accessibilityHidden(true)
            Picker(t("studioPage"), selection: $page) {
                ForEach(Page.allCases, id: \.self) { item in Text(t(item.rawValue)).tag(item) }
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 12)
            if page == .editor, editor.sheet != nil {
                editorCommands
                    .disabled(behaviors.busy)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12).padding(.vertical, 7)
    }

    @ViewBuilder
    private var spriteEditor: some View {
        if editor.sheet == nil {
            VStack(spacing: 0) {
                importLanding
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                if editor.busy || editor.batchImport != nil || editor.error != nil || editor.notice != nil
                    || behaviors.error != nil || behaviors.notice != nil {
                    Divider()
                    statusBar
                }
            }
        } else {
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    resourceEditorBar
                    Divider()
                    HSplitView {
                        VStack(spacing: 0) {
                            sourcePanel
                            Divider()
                            filmstrip
                        }
                        .frame(minWidth: 354, idealWidth: 600, maxWidth: .infinity, maxHeight: .infinity)
                        inspector(previewHeight: min(182, max(105, geometry.size.height * 0.24)))
                            .frame(minWidth: 250, idealWidth: 270, maxWidth: 370, maxHeight: .infinity)
                    }
                    Divider()
                    statusBar
                }
            }
        }
    }

    private var resourceEditorBar: some View {
        HStack {
            if hasBoardReturn {
                Button { page = .resourceBoard } label: {
                    Label(t("backToBoard"), systemImage: "chevron.left")
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(editor.busy)
            }
            Text(behaviors.characterName).font(.subheadline.weight(.semibold)).lineLimit(1)
            Spacer()
            if let action = editor.document.builtinAction, action == action.frameSet {
                Button(t("restoreBuiltin")) { request(.restoreBuiltin(action)) }
                    .disabled(!editor.canRestoreBuiltin)
            }
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(panel)
    }

    private var editorCommands: some View {
        HStack(spacing: 7) {
            icon("new", "doc.badge.plus") { request(.new) }
                .disabled(editor.busy)
            Button { choose(.sheet) } label: { Label(t("openSheet"), systemImage: "square.and.arrow.down") }
                .keyboardShortcut("o").disabled(editor.busy)
            icon("importSequence", "film.stack") { choose(.sequence) }.disabled(editor.busy)
            icon("batchImportSheets", "square.and.arrow.down.on.square") { choose(.batchSheets) }.disabled(editor.busy)
            Divider().frame(height: 16)
            icon("undo", "arrow.uturn.backward", action: editor.undo)
                .keyboardShortcut("z", modifiers: .command).disabled(!editor.canUndo)
            icon("redo", "arrow.uturn.forward", action: editor.redo)
                .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!editor.canRedo)
            Divider().frame(height: 16)
            Menu {
                Button(t("exportPNG")) { choose(.png) }
                Button(t("exportPackage")) { choose(.package) }
            } label: { Image(systemName: "square.and.arrow.up") }
            .fixedSize().help(t("export")).accessibilityLabel(t("export"))
            .disabled(!editor.canWrite)
            Button { editor.save() } label: { Label(t("save"), systemImage: "checkmark") }
                .buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
                .keyboardShortcut("s").disabled(!editor.canSave)
        }
        .buttonStyle(.bordered)
    }

    private var importLanding: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(language.text("studio.importForCharacter", behaviors.characterName))
                .font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Text(t("editorImportHint")).font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button { choose(.sheet) } label: { Label(t("openSheet"), systemImage: "square.and.arrow.down") }
                    .buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
                    .keyboardShortcut("o").disabled(editor.busy)
                Button { choose(.sequence) } label: { Label(t("importSequence"), systemImage: "film.stack") }
                    .buttonStyle(.bordered).disabled(editor.busy)
                Button { choose(.batchSheets) } label: {
                    Label(t("batchImportSheets"), systemImage: "square.and.arrow.down.on.square")
                }
                .buttonStyle(.bordered).help(t("batchHint")).disabled(editor.busy)
            }
        }
        .padding(14)
        .frame(maxWidth: 690, alignment: .leading)
        .background(panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay { dropOutline }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .dropDestination(for: URL.self) { urls, _ in
            importDropped(urls)
        } isTargeted: { dropTarget = $0 }
    }

    private func openResource(_ entry: StudioLibraryEntry) {
        if editor.document.id == entry.id {
            showResourceEditor()
        } else {
            request(.open(entry))
        }
    }

    private func editResource(_ asset: StudioActionAsset) {
        switch asset {
        case .saved(let card): openResource(card.entry)
        case .builtin(let action, _):
            if editor.document.builtinAction == action { showResourceEditor() }
            else { request(.openBuiltin(action)) }
        }
    }

    private func showResourceEditor() {
        hasBoardReturn = true
        page = .editor
    }

    private var sourcePanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "photo").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(t("actionName"), text: binding(\.name))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(t("actionName"))
                    .frame(minWidth: 78, maxWidth: 265)
                    .disabled(editor.busy)
                Spacer(minLength: 0)
                if let source = editor.displayedSource {
                    if source.id != editor.sheet?.id {
                        icon("showSheet", "rectangle.split.3x1", action: editor.showSheet)
                    }
                    Text("\(source.image.width) × \(source.image.height)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .fixedSize()
                }
                Menu {
                    Picker(t("canvasZoom"), selection: $zoom) {
                        ForEach(CanvasZoom.allCases, id: \.self) { preset in Text(zoomLabel(preset)).tag(preset) }
                    }
                } label: {
                    Label(zoomLabel(zoom), systemImage: "magnifyingglass")
                }
                .fixedSize().accessibilityLabel(t("canvasZoom"))
            }
            .controlSize(.small)
            .padding(.horizontal, 9).padding(.top, 7)
            ZStack {
                Color(white: 0.075)
                if let source = editor.displayedSource {
                    StudioSheetCanvas(editor: editor, source: source, accent: accent, zoom: zoom.scale)
                        .id(source.id)
                        .allowsHitTesting(!editor.busy)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay { dropOutline }
            .padding(.horizontal, 8).padding(.bottom, 7)
            .dropDestination(for: URL.self) { urls, _ in
                importDropped(urls)
            } isTargeted: { dropTarget = $0 }
        }
        .background(panel)
    }

    private var dropOutline: some View {
        RoundedRectangle(cornerRadius: 6)
            .strokeBorder(dropTarget ? accent : .white.opacity(0.09), lineWidth: dropTarget ? 2 : 1)
            .allowsHitTesting(false)
    }

    private func importDropped(_ urls: [URL]) -> Bool {
        guard !editor.busy, !behaviors.busy else { return false }
        let inputs = urls.filter(\.isFileURL).map(StudioFileAccess.init)
        guard let first = inputs.first else { return false }
        request(inputs.count == 1 ? .importSheet(first) : .importSequence(inputs))
        return true
    }

    private func zoomLabel(_ preset: CanvasZoom) -> String {
        preset.scale.map { Double($0).formatted(.percent.locale(language.locale)) } ?? t("zoomFit")
    }

    private func inspector(previewHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            previewPanel(height: previewHeight)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    inspectorSection("playback") { playbackControls }
                    Divider()
                    inspectorSection("frameSettings") {
                        if let frame = editor.selectedFrame {
                            frameInspector(frame).id(frame.id)
                        } else {
                            Text(t("selectFrame")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Divider()
                    inspectorSection("sliceMode") { slicingControls }
                    Divider()
                    inspectorSection("imageProcessing") { processingControls }
                }
                .padding(.bottom, 8)
                .disabled(editor.busy)
            }
        }
        .controlSize(.small)
        .background(panel)
    }

    private func inspectorSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(t(title)).font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 11).padding(.vertical, 9)
    }

    private var slicingControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker(t("sliceMode"), selection: binding(\.mode)) {
                ForEach(StudioSliceMode.allCases, id: \.self) { mode in Text(t(mode.rawValue)).tag(mode) }
            }
            .pickerStyle(.segmented).labelsHidden()
            if editor.document.mode == .manual {
                Text(t("drawHint")).font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 7) {
                    if editor.document.mode == .auto {
                        integer("expected", value: intBinding(\.expected, 1...1024), width: 38)
                    } else {
                        integer("columns", value: intBinding(\.columns, 1...512), width: 34)
                        integer("rows", value: intBinding(\.rows, 1...512), width: 34)
                    }
                    Spacer(minLength: 0)
                    Button(t("slice"), action: editor.slice)
                }
            }
        }
    }

    private var processingControls: some View {
        let processing = editor.document.processing
        return VStack(alignment: .leading, spacing: 6) {
            Toggle(t("removeBackground"), isOn: binding(\.processing.removeBackground))
            HStack(spacing: 6) {
                Text(t("tolerance")).font(.caption).foregroundStyle(.secondary)
                Slider(value: Binding(get: { Double(processing.tolerance) },
                                      set: { editor.update(\.processing.tolerance, Int($0)) }),
                       in: 0...120, step: 1)
                    .accessibilityLabel(t("tolerance"))
                Text(processing.tolerance, format: .number).font(.caption.monospacedDigit()).frame(width: 23)
            }
            .disabled(!processing.removeBackground)
            Toggle(t("trim"), isOn: binding(\.processing.trim))
            Picker(t("alignment"), selection: binding(\.processing.alignment)) {
                ForEach(StudioAlignment.allCases, id: \.self) { alignment in Text(t(alignment.rawValue)).tag(alignment) }
            }
            HStack(spacing: 8) {
                integer("padding", value: intBinding(\.processing.padding, 0...1024), width: 39)
                Spacer(minLength: 0)
                decimal("scale", value: doubleBinding(\.processing.scale, 0.1...4))
            }
            if processing.alignment == .custom {
                HStack(spacing: 8) {
                    decimal("anchorX", value: doubleBinding(\.processing.anchorX, 0...1))
                    Spacer(minLength: 0)
                    decimal("anchorY", value: doubleBinding(\.processing.anchorY, 0...1))
                }
            }
        }
    }

    private func previewPanel(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(t("preview")).font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                if let canvas = editor.preview?.canvas {
                    Text("\(Int(canvas.width)) × \(Int(canvas.height))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            ZStack {
                StudioCheckerboard()
                if let image = editor.currentImage {
                    Image(decorative: image, scale: 1)
                        .resizable().interpolation(.none).scaledToFit().padding(8)
                        .scaleEffect(x: editor.document.mirror ? -1 : 1)
                        .accessibilityLabel(t("preview"))
                } else if !editor.rendering {
                    Image(systemName: "film").foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.09)).allowsHitTesting(false) }
            transport
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .disabled(editor.busy)
    }

    private var transport: some View {
        HStack {
            Spacer()
            icon("previous", "backward.frame.fill") { editor.step(-1) }
            icon(editor.playing ? "pause" : "play", editor.playing ? "pause.fill" : "play.fill") {
                editor.togglePlayback()
            }
            .buttonStyle(.borderedProminent).tint(accent).foregroundStyle(.black)
            .disabled(editor.document.frames.count < 2)
            icon("next", "forward.frame.fill") { editor.step(1) }
            Spacer()
        }
        .disabled(editor.document.frames.isEmpty)
    }

    private var playbackControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                decimal("fps", value: Binding(get: { 1 / editor.document.interval },
                                              set: { if $0.isFinite { editor.update(\.interval, 1 / min(60, max(0.1, $0))) } }))
                Spacer(minLength: 0)
                decimal("interval", value: doubleBinding(\.interval, (1.0 / 60)...10))
            }
            Picker(t("playback"), selection: binding(\.playback)) {
                ForEach(StudioPlayback.allCases, id: \.self) { playback in Text(t(playback.rawValue)).tag(playback) }
            }
            .labelsHidden().fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Toggle(t("reverse"), isOn: binding(\.reverse))
                Toggle(t("mirror"), isOn: binding(\.mirror))
            }
        }
    }

    private var filmstrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(t("frames")).font(.headline)
                Text(editor.document.frames.count, format: .number)
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                icon("addRegion", "plus") { if let source = editor.displayedSource { editor.addFrame(in: source) } }
                    .disabled(editor.displayedSource == nil)
                icon("merge", "rectangle.on.rectangle") { editor.mergeSelected() }
                    .disabled(!editor.canMerge)
                Menu {
                    Button(t("splitColumns")) { editor.splitSelected(acrossWidth: true) }
                        .disabled((editor.selectedFrame?.crop.width ?? 0) < 2)
                    Button(t("splitRows")) { editor.splitSelected(acrossWidth: false) }
                        .disabled((editor.selectedFrame?.crop.height ?? 0) < 2)
                } label: { Image(systemName: "rectangle.split.2x1") }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel(t("split")).help(t("split")).disabled(editor.selectedFrame == nil)
                icon("replace", "arrow.trianglehead.clockwise.rotate.90") { choose(.replacement) }
                    .disabled(editor.selectedFrame == nil)
                icon("deleteFrame", "trash", action: editor.removeSelected)
                    .disabled(editor.selectedFrame == nil)
            }
            .controlSize(.small)
            if editor.document.frames.isEmpty {
                Text(t("emptyFrames")).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 6) {
                        ForEach(Array(editor.document.frames.enumerated()), id: \.element.id) { index, frame in
                            thumbnail(frame, position: index + 1)
                        }
                    }
                    .padding(2)
                }
                .frame(height: 69)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(panel)
        .disabled(editor.busy)
    }

    private func thumbnail(_ frame: StudioFrame, position: Int) -> some View {
        Button { editor.select(frame.id) } label: {
            VStack(spacing: 2) {
                ZStack {
                    StudioCheckerboard()
                    if let image = editor.preview?.frames[frame.id] {
                        Image(decorative: image, scale: 1)
                            .resizable().interpolation(.none).scaledToFit().padding(3)
                    }
                }
                .frame(width: 66, height: 45)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                Text(position, format: .number).font(.caption2.monospacedDigit())
                    .foregroundStyle(editor.playheadID == frame.id ? accent : .secondary)
            }
            .padding(3)
            .background(editor.selectedID == frame.id ? accent.opacity(0.17) : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6).strokeBorder(
                    editor.selectedID == frame.id || dropFrameID == frame.id ? accent : .white.opacity(0.13)
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(language.text("studio.frameNumber", position))
        .draggable(frame.id.uuidString)
        .dropDestination(for: String.self) { strings, _ in
            guard !editor.busy, let value = strings.first, let id = UUID(uuidString: value),
                  editor.document.frames.contains(where: { $0.id == id }) else { return false }
            editor.reorder(id, to: frame.id)
            return true
        } isTargeted: { aimed in
            if aimed { dropFrameID = frame.id } else if dropFrameID == frame.id { dropFrameID = nil }
        }
        .contextMenu {
            Button(t("moveLeft")) { editor.select(frame.id); editor.moveSelected(-1) }
                .disabled(position <= 1)
            Button(t("moveRight")) { editor.select(frame.id); editor.moveSelected(1) }
                .disabled(position >= editor.document.frames.count)
            Button(t("replace")) { editor.select(frame.id); choose(.replacement) }
            Button(t("deleteFrame"), role: .destructive) { editor.select(frame.id); editor.removeSelected() }
        }
    }

    private func frameInspector(_ frame: StudioFrame) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 9, verticalSpacing: 6) {
            GridRow {
                integer("cropX", value: cropBinding(frame, \.x), width: 42)
                integer("cropY", value: cropBinding(frame, \.y), width: 42)
            }
            GridRow {
                integer("cropWidth", value: cropBinding(frame, \.width), width: 42)
                integer("cropHeight", value: cropBinding(frame, \.height), width: 42)
            }
            GridRow {
                integer("offsetX", value: frameIntBinding(frame, \.offsetX), width: 42)
                integer("offsetY", value: frameIntBinding(frame, \.offsetY), width: 42)
            }
            GridRow {
                VStack(alignment: .leading, spacing: 5) {
                    Toggle(t("frameTiming"), isOn: Binding(get: { editor.frame(withID: frame.id)?.duration != nil },
                             set: { editor.updateFrame(\.duration, $0 ? editor.document.interval : nil, id: frame.id) }))
                    if let duration = frame.duration {
                        decimal("seconds", value: Binding(get: { editor.frame(withID: frame.id)?.duration ?? duration }, set: {
                            if $0.isFinite { editor.updateFrame(\.duration, min(10, max(1.0 / 60, $0)), id: frame.id) }
                        }))
                    }
                }
                .gridCellColumns(2)
            }
        }
    }

    private var statusBar: some View {
        HStack {
            if let batch = editor.batchImport {
                if editor.busy {
                    ProgressView().controlSize(.small)
                    Text(language.text("studio.batchProgress", batch.completed, batch.total))
                } else {
                    Label(language.text("studio.batchResult", batch.saved, batch.total),
                          systemImage: batch.issues.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(batch.issues.isEmpty ? accent : .orange)
                    if !batch.issues.isEmpty {
                        Menu(t("batchFailures")) {
                            ForEach(batch.issues) { issue in
                                Text(language.text("studio.batchFileIssue", issue.filename, t(issue.reason)))
                            }
                        }.fixedSize()
                    }
                }
            } else if let reason = editor.error ?? editor.previewError ?? behaviors.error {
                Label(t(reason), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else if editor.busy || editor.rendering {
                ProgressView().controlSize(.small).scaleEffect(0.75)
                Text(t(editor.busy ? "working" : "rendering"))
            } else if let notice = editor.notice ?? (behaviors.notice == "deleted" ? behaviors.notice : nil) {
                Label(t(notice), systemImage: "checkmark.circle").foregroundStyle(accent)
            } else if editor.dirty {
                Text(t("unsaved"))
            }
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(minHeight: 16)
        .padding(.horizontal, 15).padding(.vertical, 5)
    }

    private func choose(_ choice: FileChoice) {
        fileChoice = choice
        choosingFile = true
    }

    private func startProfileSync() {
        showsProfileSync = true
        profileSync.start { try await behaviors.prepareProfileSync() }
    }

    private func request(_ action: Pending) {
        guard !editor.busy, !behaviors.busy else { return }
        if !action.replacesDraft || editor.dirty {
            pending = action
        } else {
            execute(action)
        }
    }

    private func execute(_ action: Pending) {
        switch action {
        case .new:
            hasBoardReturn = false
            page = .editor
            editor.newDocument()
        case .importSheet(let access):
            hasBoardReturn = false
            page = .editor
            editor.importSheet(access)
        case .importSequence(let accesses):
            hasBoardReturn = false
            page = .editor
            editor.importFrameSequence(accesses)
        case .open(let entry):
            showResourceEditor()
            editor.open(entry.id)
        case .openBuiltin(let action):
            showResourceEditor()
            editor.openBuiltin(action, name: t("builtin." + action.rawValue))
        case .delete(let asset):
            behaviors.delete(asset) {
                if isOpen(asset) { editor.newDocument() }
            }
        case .restoreBuiltin(let action):
            editor.restoreBuiltinDefault(name: t("builtin." + action.rawValue))
        }
    }

    private func deleteMessage(for asset: StudioActionAsset) -> String {
        let impact = behaviors.deletionImpact(of: asset)
        let title = language.text("studio.deleteMessage", asset.name(in: language))
        let warnings = impact.unanimated.map { language.text("studio.deleteLeavesEmpty", t("trigger." + $0.rawValue)) }
        let removedLinks = impact.unlinked.map { language.text("studio.deleteUnlinks", t("trigger." + $0.rawValue)) }
        let draft = isOpen(asset) && editor.dirty ? [t("deleteDraft")] : []
        return ([title] + warnings + removedLinks + draft).joined(separator: "\n")
    }

    private func isOpen(_ asset: StudioActionAsset) -> Bool {
        asset.storedCard?.id == editor.document.id
            || (asset.defaultAction != nil && asset.defaultAction == editor.document.builtinAction)
    }

    private func binding<Value>(_ path: WritableKeyPath<StudioDocument, Value>) -> Binding<Value> {
        Binding(get: { editor.document[keyPath: path] }, set: { editor.update(path, $0) })
    }

    private func intBinding(_ path: WritableKeyPath<StudioDocument, Int>, _ range: ClosedRange<Int>) -> Binding<Int> {
        Binding(get: { editor.document[keyPath: path] },
                set: { editor.update(path, max(range.lowerBound, min(range.upperBound, $0))) })
    }

    private func doubleBinding(_ path: WritableKeyPath<StudioDocument, Double>, _ range: ClosedRange<Double>) -> Binding<Double> {
        Binding(get: { editor.document[keyPath: path] }, set: {
            if $0.isFinite { editor.update(path, max(range.lowerBound, min(range.upperBound, $0))) }
        })
    }

    private func cropBinding(_ frame: StudioFrame, _ path: WritableKeyPath<StudioRect, Int>) -> Binding<Int> {
        Binding(get: { editor.visibleCrop(editor.frame(withID: frame.id) ?? frame)[keyPath: path] }, set: { value in
            guard let latest = editor.frame(withID: frame.id), let bounds = editor.source(for: latest)?.bounds else { return }
            var rect = latest.crop
            rect[keyPath: path] = max(0, value)
            rect.width = min(Int(bounds.width), max(1, rect.width))
            rect.height = min(Int(bounds.height), max(1, rect.height))
            rect.x = min(Int(bounds.width) - rect.width, rect.x)
            rect.y = min(Int(bounds.height) - rect.height, rect.y)
            editor.commitCrop(rect, id: frame.id)
        })
    }

    private func frameIntBinding(_ frame: StudioFrame, _ path: WritableKeyPath<StudioFrame, Int>) -> Binding<Int> {
        Binding(get: { (editor.frame(withID: frame.id) ?? frame)[keyPath: path] },
                set: { editor.updateFrame(path, max(-4096, min(4096, $0)), id: frame.id) })
    }

    private func integer(_ key: String, value: Binding<Int>, width: CGFloat = 47) -> some View {
        HStack(spacing: 4) {
            Text(t(key)).font(.caption).foregroundStyle(.secondary)
            TextField(t(key), value: value, format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder).frame(width: width).multilineTextAlignment(.trailing)
                .accessibilityLabel(t(key))
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func decimal(_ key: String, value: Binding<Double>) -> some View {
        HStack(spacing: 4) {
            Text(t(key)).font(.caption).foregroundStyle(.secondary)
            TextField(t(key), value: value, format: .number.precision(.fractionLength(0...3)))
                .textFieldStyle(.roundedBorder).frame(width: 53).multilineTextAlignment(.trailing)
                .accessibilityLabel(t(key))
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func icon(_ key: String, _ systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: systemImage) }
            .help(t(key)).accessibilityLabel(t(key))
    }

    private func t(_ key: String) -> String { language.text("studio." + key) }
}
