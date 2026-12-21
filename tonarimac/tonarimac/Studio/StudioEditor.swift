import AppKit
import CoreGraphics
import Foundation
import Observation

@MainActor @Observable
final class StudioEditor {
    private struct CropDraft {
        let id: UUID
        let rect: StudioRect
    }

    struct BatchImport {
        struct Issue: Identifiable {
            let id = UUID()
            let filename: String
            let reason: String
        }

        let total: Int
        var completed = 0
        var saved = 0
        var issues: [Issue] = []
    }

    private(set) var document = StudioDocument()
    private(set) var preview: StudioPreview?
    private(set) var selectedID: UUID?
    private(set) var playheadID: UUID?
    private(set) var playing = false
    private(set) var playbackVersion = 0
    private(set) var busy = false
    private(set) var rendering = false
    private(set) var libraryRevision = 0
    private(set) var batchImport: BatchImport?
    private(set) var notice: String?
    private(set) var error: String?
    private(set) var previewError: String?
    private var savedBuiltinOverride = false
    private var assets: [UUID: StudioSource] = [:]
    private var original: StudioDocument?
    private var before: [StudioDocument] = []
    private var after: [StudioDocument] = []
    private var cropDraft: CropDraft?
    @ObservationIgnored private var renderTask: Task<Void, Never>?
    @ObservationIgnored private var previewPending = false
    @ObservationIgnored private var windowVisible = false
    @ObservationIgnored private var autoplay = false
    @ObservationIgnored private let renderer = StudioRenderer()
    @ObservationIgnored private let library: StudioLibrary

    init(library: StudioLibrary) { self.library = library }

    var dirty: Bool { original.map { $0 != document } ?? (document.sheetID != nil) }
    var canUndo: Bool { !before.isEmpty && !busy }
    var canRedo: Bool { !after.isEmpty && !busy }
    var selectedFrame: StudioFrame? { selectedID.flatMap(frame(withID:)) }
    var sheet: StudioSource? { document.sheetID.flatMap { assets[$0] } }
    var displayedSource: StudioSource? { selectedFrame.flatMap(source(for:)) ?? sheet }
    var currentImage: CGImage? { playheadID.flatMap { preview?.frames[$0] } }
    var canWrite: Bool { !busy && !rendering && previewError == nil && preview != nil && !document.frames.isEmpty }
    var canSave: Bool { canWrite && (document.builtinAction == nil || dirty) }
    var canRestoreBuiltin: Bool {
        guard let action = document.builtinAction, action == action.frameSet else { return false }
        return (dirty || savedBuiltinOverride) && !busy
    }

    func frame(withID id: UUID) -> StudioFrame? { document.frames.first { $0.id == id } }

    func source(for frame: StudioFrame) -> StudioSource? { assets[frame.sourceID] }

    func visibleCrop(_ frame: StudioFrame) -> StudioRect {
        cropDraft?.id == frame.id ? cropDraft?.rect ?? frame.crop : frame.crop
    }

    func select(_ id: UUID) {
        guard document.frames.contains(where: { $0.id == id }) else { return }
        selectedID = id
        if !playing { playheadID = id }
    }

    func showSheet() {
        if let first = document.frames.first(where: { $0.sourceID == document.sheetID }) {
            select(first.id)
        } else {
            selectedID = nil
        }
    }

    func update<Value>(_ path: WritableKeyPath<StudioDocument, Value>, _ value: Value) {
        change { $0[keyPath: path] = value }
    }

    func updateFrame<Value>(_ path: WritableKeyPath<StudioFrame, Value>, _ value: Value, id: UUID) {
        change { copy in
            guard let index = copy.frames.firstIndex(where: { $0.id == id }) else { return }
            copy.frames[index][keyPath: path] = value
        }
    }

    func importSheet(_ access: StudioFileAccess) {
        perform {
            let (base, source) = try await self.sheetSource(from: access)
            var draft = base
            do {
                draft.frames = try await self.renderer.slice(source, document: draft)
                self.replaceDocument(draft, assets: [source.id: source], saved: false, autoplay: true)
            } catch StudioFailure.noForeground {
                self.replaceDocument(draft, assets: [source.id: source], saved: false)
                self.error = StudioFailure.noForeground.key
            }
        }
    }

    func importSheetsToLibrary(_ accesses: [StudioFileAccess]) {
        guard !accesses.isEmpty else { return }
        perform {
            var batch = BatchImport(total: accesses.count)
            self.batchImport = batch
            for access in accesses {
                do {
                    let (draft, source) = try await self.sheetSource(from: access)
                    var action = draft
                    action.frames = try await self.renderer.slice(source, document: action)
                    try await self.library.save(action, sources: [source.id: source])
                    batch.saved += 1
                } catch {
                    let reason = (error as? StudioFailure)?.key ?? StudioFailure.library.key
                    batch.issues.append(.init(filename: access.url.lastPathComponent, reason: reason))
                }
                batch.completed += 1
                self.batchImport = batch
            }
            if batch.saved > 0 { self.libraryRevision += 1 }
        }
    }

    func importFrameSequence(_ accesses: [StudioFileAccess]) {
        guard !accesses.isEmpty else { return }
        perform {
            let ordered = accesses.sorted {
                let result = $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent)
                return result == .orderedSame ? $0.url.path < $1.url.path : result == .orderedAscending
            }
            var draft = StudioDocument()
            let basename = ordered[0].url.deletingPathExtension().lastPathComponent
            let actionName = basename.replacingOccurrences(of: #"[-_. ]?\d+$"#, with: "", options: .regularExpression)
            draft.name = String((actionName.isEmpty ? basename : actionName).prefix(80))
            draft.mode = .manual
            draft.processing.removeBackground = false
            draft.processing.trim = false
            draft.processing.padding = 0
            draft.processing.alignment = .preserveCanvas
            var images: [UUID: StudioSource] = [:]
            var pixelsLeft = 48_000_000
            for access in ordered {
                let source = try await self.readSource(access)
                pixelsLeft -= source.image.width * source.image.height
                guard pixelsLeft >= 0 else { throw StudioFailure.imageLimit }
                if draft.sheetID == nil { draft.sheetID = source.id }
                draft.frames.append(StudioFrame(sourceID: source.id, crop: StudioRect(source.bounds)))
                images[source.id] = source
            }
            self.replaceDocument(draft, assets: images, saved: false, autoplay: true)
        }
    }

    private func sheetSource(from access: StudioFileAccess) async throws -> (StudioDocument, StudioSource) {
        let source = try await readSource(access)
        var draft = StudioDocument()
        draft.sheetID = source.id
        draft.name = String(access.url.deletingPathExtension().lastPathComponent.prefix(80))
        return (draft, source)
    }

    private func readSource(_ access: StudioFileAccess) async throws -> StudioSource {
        defer { withExtendedLifetime(access) {} }
        return try await renderer.read(access.url)
    }

    func replaceFrame(with url: URL) {
        guard let selectedFrame else { return }
        perform {
            let source = try await self.renderer.read(url)
            var draft = self.document
            guard let index = draft.frames.firstIndex(where: { $0.id == selectedFrame.id }) else { return }
            draft.frames[index].sourceID = source.id
            draft.frames[index].crop = StudioRect(source.bounds)
            draft.frames[index].bodyHint = nil
            var all = self.assets
            all[source.id] = source
            guard self.pixelCount(draft.sourceIDs, in: all) <= 48_000_000 else { throw StudioFailure.imageLimit }
            self.assets = all
            self.change(whileBusy: true) { $0 = draft }
        }
    }

    func slice() {
        guard let sheet, document.mode != .manual else { return }
        let draft = document
        perform {
            let frames = try await self.renderer.slice(sheet, document: draft)
            self.change(whileBusy: true) { $0.frames = frames }
            self.select(frames[0].id)
        }
    }

    func addFrame(in source: StudioSource, rect: CGRect? = nil) {
        let initial = source.bounds.insetBy(dx: source.bounds.width * 0.3, dy: source.bounds.height * 0.3)
        let bounds = (rect ?? initial).integral.intersection(source.bounds)
        guard !bounds.isNull, !bounds.isEmpty else { return }
        let frame = StudioFrame(sourceID: source.id, crop: StudioRect(bounds))
        change { $0.frames.append(frame) }
        select(frame.id)
    }

    func updateCrop(_ rect: StudioRect, id: UUID) {
        guard document.frames.first(where: { $0.id == id })?.crop != rect else {
            cancelCrop()
            return
        }
        guard cropDraft?.id != id || cropDraft?.rect != rect else { return }
        cropDraft = CropDraft(id: id, rect: rect)
        queuePreview()
    }

    func commitCrop(_ rect: StudioRect, id: UUID) {
        let hadDraft = cropDraft != nil
        cropDraft = nil
        guard document.frames.first(where: { $0.id == id })?.crop != rect else {
            if hadDraft { queuePreview() }
            return
        }
        change { copy in
            guard let index = copy.frames.firstIndex(where: { $0.id == id }) else { return }
            copy.frames[index].crop = rect
            copy.frames[index].bodyHint = nil
        }
    }

    func cancelCrop() {
        guard cropDraft != nil else { return }
        cropDraft = nil
        queuePreview()
    }

    func removeSelected() {
        guard let selectedID else { return }
        change { $0.frames.removeAll { $0.id == selectedID } }
    }

    func splitSelected(acrossWidth: Bool) {
        guard let index = document.frames.firstIndex(where: { $0.id == selectedID }) else { return }
        var first = document.frames[index]
        var second = first
        second.id = UUID()
        if acrossWidth {
            guard first.crop.width >= 2 else { return }
            first.crop.width /= 2
            second.crop.x += first.crop.width
            second.crop.width -= first.crop.width
        } else {
            guard first.crop.height >= 2 else { return }
            first.crop.height /= 2
            second.crop.y += first.crop.height
            second.crop.height -= first.crop.height
        }
        first.bodyHint = nil
        second.bodyHint = nil
        change { $0.frames.replaceSubrange(index...index, with: [first, second]) }
    }

    private var mergePair: (Int, Int)? {
        guard document.frames.count > 1, let index = document.frames.firstIndex(where: { $0.id == selectedID }) else { return nil }
        let frames = document.frames
        if index + 1 < frames.count, frames[index].sourceID == frames[index + 1].sourceID { return (index, index + 1) }
        if index > 0, frames[index].sourceID == frames[index - 1].sourceID { return (index, index - 1) }
        return nil
    }

    var canMerge: Bool { mergePair != nil }

    func mergeSelected() {
        guard let (primary, adjacent) = mergePair else { return }
        change { draft in
            var frame = draft.frames[primary]
            frame.crop = StudioRect(frame.crop.cgRect.union(draft.frames[adjacent].crop.cgRect))
            frame.bodyHint = nil
            draft.frames[primary] = frame
            draft.frames.remove(at: adjacent)
        }
    }

    func reorder(_ id: UUID, to target: UUID) {
        guard id != target else { return }
        change { draft in
            guard let from = draft.frames.firstIndex(where: { $0.id == id }),
                  let to = draft.frames.firstIndex(where: { $0.id == target }) else { return }
            let frame = draft.frames.remove(at: from)
            draft.frames.insert(frame, at: to)
        }
    }

    func moveSelected(_ delta: Int) {
        guard let index = document.frames.firstIndex(where: { $0.id == selectedID }) else { return }
        let target = index + delta
        guard document.frames.indices.contains(target) else { return }
        reorder(document.frames[index].id, to: document.frames[target].id)
    }

    func undo() {
        guard !busy, let last = before.popLast() else { return }
        after.append(document)
        apply(last)
    }

    func redo() {
        guard !busy, let next = after.popLast() else { return }
        before.append(document)
        apply(next)
    }

    func newDocument() {
        guard !busy else { return }
        replaceDocument(StudioDocument(), assets: [:], saved: false)
    }

    func open(_ id: UUID) {
        perform {
            let (document, sources) = try await self.library.open(id)
            self.replaceDocument(document, assets: sources, saved: true)
        }
    }

    func openBuiltin(_ action: StudioBuiltinAction, name: String) {
        perform {
            if let (document, sources) = try await self.library.openBuiltin(action) {
                self.replaceDocument(document, assets: sources, saved: true, builtinOverride: true)
            } else {
                let (document, sources) = try await self.builtinDefaults(action, name: name)
                self.replaceDocument(document, assets: sources, saved: true)
            }
        }
    }

    func restoreBuiltinDefault(name: String) {
        guard let action = document.builtinAction, canRestoreBuiltin else { return }
        perform {
            let (document, sources) = try await self.builtinDefaults(action, name: name)
            try await self.library.restoreBuiltinDefault(action)
            self.replaceDocument(document, assets: sources, saved: true)
            self.libraryRevision += 1
            self.notice = "restoredBuiltin"
        }
    }

    private func builtinDefaults(_ action: StudioBuiltinAction, name: String) async throws
        -> (StudioDocument, [UUID: StudioSource]) {
        let motion = action.motion
        var draft = StudioDocument()
        draft.name = name
        draft.builtinAction = action
        draft.mode = .manual
        draft.processing.removeBackground = false
        draft.processing.trim = false
        draft.processing.padding = 0
        draft.processing.alignment = .preserveCanvas
        draft.interval = motion.frames.first?.duration ?? draft.interval
        draft.playback = motion.playback
        var sources: [UUID: StudioSource] = [:]
        for frame in motion.frames {
            guard case .asset(let imageName) = frame.source,
                  let asset = NSImage(named: NSImage.Name(imageName)),
                  let image = asset.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw StudioFailure.image
            }
            let source = try await renderer.encodeSource(image)
            sources[source.id] = source
            var editable = StudioFrame(sourceID: source.id, crop: StudioRect(source.bounds))
            if frame.duration != draft.interval { editable.duration = frame.duration }
            draft.frames.append(editable)
        }
        draft.sheetID = draft.frames.first?.sourceID
        return (draft, sources)
    }

    func save(then completion: (@MainActor () -> Void)? = nil) {
        guard canSave else { return }
        perform(onSuccess: completion) {
            let draft = try self.namedDocument()
            try await self.library.save(draft, sources: self.assets)
            self.document = draft
            self.original = draft
            self.savedBuiltinOverride = draft.builtinAction != nil
            self.libraryRevision += 1
            self.notice = "saved"
        }
    }

    func export(to url: URL, kind: StudioExport) {
        guard canWrite else { return }
        perform {
            let draft = try self.namedDocument()
            do {
                try await self.library.export(draft, sources: self.assets, to: url, kind: kind)
            } catch let failure as StudioFailure {
                throw failure
            } catch {
                throw StudioFailure.destination
            }
            self.notice = "exported"
        }
    }

    private func namedDocument() throws -> StudioDocument {
        var draft = document
        draft.name = String(document.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !draft.name.isEmpty else { throw StudioFailure.name }
        return draft
    }

    func report(_ problem: StudioFailure) {
        notice = nil
        error = problem.key
    }

    private var order: [StudioFrame] { document.reverse ? Array(document.frames.reversed()) : document.frames }

    func togglePlayback() {
        guard !playing else { pause(); return }
        guard order.count > 1 else { return }
        if playheadID == nil || order.last?.id == playheadID { playheadID = order.first?.id }
        playing = true
        playbackVersion += 1
    }

    func pause() {
        playing = false
        playbackVersion += 1
    }

    func step(_ delta: Int) {
        pause()
        let frames = order
        guard !frames.isEmpty else { return }
        let index = frames.firstIndex(where: { $0.id == playheadID }) ?? 0
        let frame = frames[(index + delta + frames.count) % frames.count]
        select(frame.id)
    }

    func animate() async {
        while playing && !Task.isCancelled {
            let frames = order
            guard frames.count > 1 else { pause(); return }
            let index = frames.firstIndex(where: { $0.id == playheadID }) ?? 0
            do { try await Task.sleep(for: .seconds(document.duration(of: frames[index]))) }
            catch { return }
            guard playing, !Task.isCancelled else { return }
            if index + 1 < frames.count {
                playheadID = frames[index + 1].id
            } else {
                switch document.playback {
                case .loop: playheadID = frames[0].id
                case .once: playheadID = frames[0].id; pause()
                case .holdLast: pause()
                }
            }
        }
    }

    func closeWindow() {
        windowVisible = false
        autoplay = false
        pause()
        renderTask?.cancel()
        renderTask = nil
        cropDraft = nil
        previewPending = false
        preview = nil
        rendering = false
        Task { await renderer.discardCache() }
    }

    func reopenWindow() {
        windowVisible = true
        if document.sheetID != nil { queuePreview() }
    }

    private func change(whileBusy: Bool = false, _ edit: (inout StudioDocument) -> Void) {
        guard !busy || whileBusy else { return }
        var next = document
        edit(&next)
        guard next != document else { return }
        before.append(document)
        after.removeAll()
        if before.count > 60 { before.removeFirst() }
        apply(next)
        pruneAssets()
    }

    private func apply(_ next: StudioDocument) {
        let previous = document
        let hadCropDraft = cropDraft != nil
        cropDraft = nil
        document = next
        error = nil
        notice = nil
        if selectedID == nil || !next.frames.contains(where: { $0.id == selectedID }) {
            selectedID = next.frames.first?.id
        }
        if !next.frames.contains(where: { $0.id == playheadID }) { playheadID = selectedID }
        if next.frames.count <= 1 { pause() }
        if previous.frames != next.frames || previous.interval != next.interval
            || previous.reverse != next.reverse || previous.playback != next.playback {
            playbackVersion += 1
        }
        let sameFraming = previous.frames.count == next.frames.count && zip(previous.frames, next.frames).allSatisfy { a, b in
            a.id == b.id && a.sourceID == b.sourceID && a.crop == b.crop && a.bodyHint == b.bodyHint
                && a.offsetX == b.offsetX && a.offsetY == b.offsetY
        }
        if hadCropDraft || !sameFraming || previous.processing != next.processing { queuePreview() }
    }

    private func replaceDocument(
        _ document: StudioDocument, assets: [UUID: StudioSource], saved: Bool,
        autoplay: Bool = false, builtinOverride: Bool = false
    ) {
        pause()
        renderTask?.cancel()
        renderTask = nil
        self.autoplay = autoplay && windowVisible
        self.document = document
        self.assets = assets
        original = saved ? document : nil
        savedBuiltinOverride = builtinOverride
        before.removeAll()
        after.removeAll()
        selectedID = document.frames.first?.id
        playheadID = selectedID
        preview = nil
        cropDraft = nil
        queuePreview()
    }

    private func queuePreview() {
        guard windowVisible, !document.frames.isEmpty else {
            renderTask?.cancel()
            renderTask = nil
            previewPending = false
            preview = nil
            previewError = nil
            rendering = false
            return
        }
        previewPending = true
        rendering = true
        guard renderTask == nil else { return }
        renderTask = Task {
            while previewPending && !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(42))
                    previewPending = false
                    let result = try await renderer.preview(draftForPreview(), sources: assets)
                    guard !Task.isCancelled else { return }
                    preview = result
                    previewError = nil
                    if autoplay {
                        autoplay = false
                        if !playing { togglePlayback() }
                    }
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    previewError = (error as? StudioFailure)?.key ?? StudioFailure.image.key
                    preview = nil
                    autoplay = false
                }
            }
            guard !Task.isCancelled else { return }
            renderTask = nil
            rendering = false
        }
    }

    private func draftForPreview() -> StudioDocument {
        var draft = document
        if let cropDraft, let index = draft.frames.firstIndex(where: { $0.id == cropDraft.id }) {
            draft.frames[index].crop = cropDraft.rect
            draft.frames[index].bodyHint = nil
        }
        return draft
    }

    private func perform(
        onSuccess: (@MainActor () -> Void)? = nil, _ operation: @escaping @MainActor () async throws -> Void
    ) {
        guard !busy else { return }
        busy = true
        batchImport = nil
        error = nil
        notice = nil
        Task {
            do {
                try await operation()
                busy = false
                onSuccess?()
            } catch {
                busy = false
                self.error = (error as? StudioBehaviorFailure)?.key
                    ?? (error as? StudioFailure)?.key ?? StudioFailure.library.key
            }
        }
    }

    private func pixelCount(_ ids: Set<UUID>, in sources: [UUID: StudioSource]) -> Int {
        ids.reduce(0) { result, id in
            guard let image = sources[id]?.image else { return result }
            return result + image.width * image.height
        }
    }

    private func pruneAssets() {
        var retained = Set(([document] + before + after).flatMap { $0.sourceIDs })
        while pixelCount(retained, in: assets) > 72_000_000, !before.isEmpty {
            before.removeFirst()
            retained = Set(([document] + before + after).flatMap { $0.sourceIDs })
        }
        assets = assets.filter { retained.contains($0.key) }
    }
}
