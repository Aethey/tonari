import CoreServices
import Darwin
import Dispatch
import Foundation

final class CodexSessionProvider: AgentEventProvider {
    private var reader: RolloutReader?

    func start(at directory: URL, receive: @escaping @MainActor @Sendable (AgentProviderUpdate) -> Void) {
        stop()
        let reader = RolloutReader(directory: directory) { update in
            DispatchQueue.main.async { receive(update) }
        }
        self.reader = reader
        reader.start()
    }

    func stop() {
        reader?.stop()
        reader = nil
    }
}

private nonisolated final class RolloutReader: @unchecked Sendable {
    private struct FileStamp {
        let number: UInt64
        let size: UInt64
        let modifiedAt: Date
    }

    private struct WriteWatch {
        let id: UUID
        let fileNumber: UInt64
        var modifiedAt: Date
        let source: any DispatchSourceFileSystemObject
    }

    private struct Tail {
        let sessionID: String
        let fileNumber: UInt64
        var modifiedAt: Date
        var offset: UInt64 = 0
        var lines = JSONLines()
    }

    private struct JSONLines {
        var partial = Data()
        var skipLine = false

        mutating func ingest(_ data: Data, lineLimit: Int, receive: (Data) -> Void) {
            var start = data.startIndex
            while start < data.endIndex {
                let newline = data[start...].firstIndex(of: 10)
                let end = newline ?? data.endIndex
                let fragment = data[start..<end]
                if !skipLine {
                    if partial.count + fragment.count <= lineLimit {
                        if newline != nil, partial.isEmpty {
                            receive(fragment)
                        } else {
                            partial.append(contentsOf: fragment)
                            if newline != nil { receive(partial) }
                        }
                    } else {
                        partial = Data()
                        skipLine = true
                    }
                }
                guard let newline else { break }
                partial = Data()
                skipLine = false
                start = data.index(after: newline)
            }
        }
    }

    private static let fileBudget = 48
    private static let liveWatchBudget = 8
    private static let liveWatchLifetime: TimeInterval = 120
    private static let readBudget = 1_048_576
    private let queue = DispatchQueue(label: "tonari.codex-rollout", qos: .utility)
    private let root: URL
    private let sessions: URL
    private let index: URL
    private let hookEvents: URL
    private let receive: @Sendable (AgentProviderUpdate) -> Void
    private let decoder = CodexRollout.Decoder()
    private var tails: [String: Tail] = [:]
    private var excluded: [String: FileStamp] = [:]
    private var writeWatches: [String: WriteWatch] = [:]
    private var stream: FSEventStreamRef?
    private var timer: DispatchSourceTimer?
    private var nextDiscovery = Date.distantPast
    private var indexStamp: (UInt64, UInt64, Date)?
    private var hookTail: (stamp: FileStamp, offset: UInt64, lines: JSONLines)?
    private var hasScope = false
    private var running = false
    private var health: AgentProviderHealth = .reading

    init(directory: URL, receive: @escaping @Sendable (AgentProviderUpdate) -> Void) {
        root = directory
        sessions = root.appending(path: "sessions", directoryHint: .isDirectory)
        index = root.appending(path: "session_index.jsonl", directoryHint: .notDirectory)
        hookEvents = root.appending(path: "tonari-hook-events.jsonl", directoryHint: .notDirectory)
        self.receive = receive
    }

    func start() {
        queue.async { self.open() }
    }

    func stop() {
        queue.async { self.close() }
    }

    private func open() {
        guard root.startAccessingSecurityScopedResource() else {
            setHealth(.inaccessible)
            return
        }
        hasScope = true
        running = true
        startStream()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .seconds(45), repeating: .seconds(45), leeway: .seconds(5))
        timer.setEventHandler { [weak self] in self?.reconcile() }
        self.timer = timer
        timer.resume()
        reconcile(discover: true)
    }

    private func close() {
        running = false
        timer?.cancel()
        timer = nil
        for watch in writeWatches.values { watch.source.cancel() }
        writeWatches.removeAll()
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        if hasScope {
            root.stopAccessingSecurityScopedResource()
            hasScope = false
        }
    }

    private func startStream() {
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes |
            kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagWatchRoot
        )
        guard let eventStream = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, _, paths, flags, _ in
                guard let info else { return }
                let owner = Unmanaged<RolloutReader>.fromOpaque(info).takeUnretainedValue()
                if let events = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray as? [String] {
                    owner.changed(events, flags: flags)
                }
            },
            &context,
            [root.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.8,
            flags
        ) else { return }

        FSEventStreamSetDispatchQueue(eventStream, queue)
        guard FSEventStreamStart(eventStream) else {
            FSEventStreamInvalidate(eventStream)
            FSEventStreamRelease(eventStream)
            return
        }
        stream = eventStream
    }

    private func reconcile(discover: Bool = false) {
        guard running else { return }
        if stream == nil { startStream() }
        defer { refreshHookEvents() }
        guard sessionDirectoryReady() else {
            nextDiscovery = .distantPast
            return
        }

        let now = Date()
        let cutoff = now.addingTimeInterval(-Self.liveWatchLifetime)
        let expired = writeWatches.compactMap { path, watch in
            path != hookEvents.path && watch.modifiedAt < cutoff ? path : nil
        }
        for path in expired { stopWatchingWrites(at: path) }
        let needsDiscovery = discover || stream == nil || now >= nextDiscovery
        // Keep the append cursors current even if the watcher misses an event.
        let tracked = tails.sorted { $0.value.modifiedAt > $1.value.modifiedAt }.map { $0.key }
        for path in tracked { _ = refresh(path) }
        if needsDiscovery {
            discoverRecent(at: now, alreadyChecked: Set(tracked))
            nextDiscovery = now.addingTimeInterval(300)
        }
        refreshTitles()
        reportHealth()
    }

    private func discoverRecent(at now: Date, alreadyChecked: Set<String>) {
        let calendar = Calendar.current
        let layout = DateFormatter()
        layout.locale = Locale(identifier: "en_US_POSIX")
        layout.calendar = Calendar(identifier: .gregorian)
        layout.dateFormat = "yyyy/MM/dd"
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isSymbolicLinkKey]
        var files: [(url: URL, date: Date)] = []
        for delta in -7...1 {
            guard let day = calendar.date(byAdding: .day, value: delta, to: now) else { continue }
            let folder = sessions.appending(path: layout.string(from: day), directoryHint: .isDirectory)
            guard let urls = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
            ) else { continue }
            for url in urls where isRollout(url.path) {
                guard let metadata = try? url.resourceValues(forKeys: keys), metadata.isSymbolicLink == false else { continue }
                files.append((url, metadata.contentModificationDate ?? .distantPast))
            }
        }

        var found = 0
        for file in files.sorted(by: { $0.date > $1.date }) {
            if found >= Self.fileBudget {
                receive(.historyMayBePartial(through: file.date))
                break
            }
            let path = file.url.path
            let trackedSession = alreadyChecked.contains(path) ? tails[path] != nil : refresh(path)
            if trackedSession {
                found += 1
            }
        }
    }

    private func changed(_ paths: [String], flags: UnsafePointer<FSEventStreamEventFlags>) {
        guard running else { return }
        let dropped = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
        )
        let directoryChange = FSEventStreamEventFlags(
            kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed
        )
        let isDirectory = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)
        var rollouts: Set<String> = []
        var titlesChanged = false
        var hooksChanged = false
        var needsDiscovery = false
        for (offset, path) in paths.enumerated() {
            let inSessions = path == sessions.path || path.hasPrefix(sessions.path + "/")
            let relevant = path == root.path || inSessions || path == index.path || path == hookEvents.path
            let change = flags[offset]
            if (relevant && change & dropped != 0)
                || (inSessions && change & isDirectory != 0 && change & directoryChange != 0) {
                needsDiscovery = true
            }
            if path == index.path { titlesChanged = true }
            if path == hookEvents.path { hooksChanged = true }
            if inSessions, isRollout(path) { rollouts.insert(path) }
        }
        guard needsDiscovery || titlesChanged || hooksChanged || !rollouts.isEmpty else { return }
        for path in rollouts { _ = refresh(path) }
        if needsDiscovery {
            reconcile(discover: true)
        } else {
            if titlesChanged { refreshTitles() }
            reportHealth()
            if hooksChanged { refreshHookEvents() }
        }
    }

    private func isRollout(_ path: String) -> Bool {
        guard path.hasPrefix(sessions.path + "/"), path.hasSuffix(".jsonl") else { return false }
        return URL(fileURLWithPath: path).lastPathComponent.hasPrefix("rollout-")
    }

    private func watchWrites(at path: String, stamp: FileStamp) {
        if let watch = writeWatches[path], watch.fileNumber == stamp.number {
            writeWatches[path]?.modifiedAt = stamp.modifiedAt
            return
        }
        stopWatchingWrites(at: path)

        if path != hookEvents.path {
            guard stamp.modifiedAt >= Date().addingTimeInterval(-Self.liveWatchLifetime) else { return }
            let rolloutWatches = writeWatches.filter { $0.key != hookEvents.path }
            if rolloutWatches.count >= Self.liveWatchBudget,
               let oldest = rolloutWatches.min(by: { $0.value.modifiedAt < $1.value.modifiedAt }) {
                guard stamp.modifiedAt > oldest.value.modifiedAt else { return }
                stopWatchingWrites(at: oldest.key)
            }
        }

        let descriptor = path.withCString { Darwin.open($0, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW) }
        guard descriptor >= 0 else { return }
        var identity = stat()
        guard Darwin.fstat(descriptor, &identity) == 0, identity.st_ino == stamp.number else {
            Darwin.close(descriptor)
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename, .revoke], queue: queue
        )
        let id = UUID()
        writeWatches[path] = WriteWatch(id: id, fileNumber: stamp.number, modifiedAt: stamp.modifiedAt, source: source)
        source.setCancelHandler { _ = Darwin.close(descriptor) }
        // Reconcile any append between the initial read and the source registration.
        source.setRegistrationHandler { [weak self] in self?.readWatchedFile(path, id: id) }
        source.setEventHandler { [weak self] in self?.readWatchedFile(path, id: id) }
        source.activate()
    }

    private func readWatchedFile(_ path: String, id: UUID) {
        guard running, let watch = writeWatches[path], watch.id == id else { return }
        if !watch.source.data.intersection([.delete, .rename, .revoke]).isEmpty {
            stopWatchingWrites(at: path)
        }
        if path == hookEvents.path {
            refreshHookEvents()
        } else {
            _ = refresh(path)
        }
    }

    private func stopWatchingWrites(at path: String) {
        writeWatches.removeValue(forKey: path)?.source.cancel()
    }

    private func refresh(_ path: String) -> Bool {
        let manager = FileManager.default
        guard let attributes = try? manager.attributesOfItem(atPath: path) else {
            if !manager.fileExists(atPath: path) { removeTrackedFile(at: path) }
            return false
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
              let size = (attributes[.size] as? NSNumber)?.uint64Value else {
            removeTrackedFile(at: path)
            return false
        }
        let modifiedAt = attributes[.modificationDate] as? Date ?? .distantPast
        let stamp = FileStamp(number: fileNumber, size: size, modifiedAt: modifiedAt)
        if let watch = writeWatches[path], watch.fileNumber != fileNumber { stopWatchingWrites(at: path) }
        if let ignored = excluded[path] {
            if ignored.number == fileNumber, ignored.size <= size,
               ignored.size != size || ignored.modifiedAt == modifiedAt {
                excluded[path] = stamp
                return false
            }
            excluded.removeValue(forKey: path)
        }
        if let previous = tails[path], previous.fileNumber == fileNumber, previous.offset == size,
           previous.modifiedAt == modifiedAt {
            watchWrites(at: path, stamp: stamp)
            return true
        }
        guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return tails[path] != nil }
        defer { try? handle.close() }

        do {
            let known = tails[path]
            var tail: Tail
            var events: [AgentEvent] = []
            var originFromStart: Bool?
            if let known, known.fileNumber == fileNumber, known.offset < size {
                tail = known
            } else {
                if let known { receive(.removed(known.sessionID)) }
                tails.removeValue(forKey: path)
                guard let head = try readHeader(from: handle),
                      let metadata = decoder.metadata(head) else { return false }
                guard case let .session(id, project, parentID, nickname) = metadata else {
                    excluded[path] = stamp
                    if excluded.count > 256, let oldest = excluded.filter({ $0.key != path })
                        .min(by: { $0.value.modifiedAt < $1.value.modifiedAt }) {
                        excluded.removeValue(forKey: oldest.key)
                    }
                    return false
                }
                tail = Tail(sessionID: id, fileNumber: fileNumber, modifiedAt: modifiedAt)
                tail.offset = UInt64(head.count + 1)
                let fromStart = size <= tail.offset + UInt64(Self.readBudget)
                originFromStart = fromStart
                if !fromStart {
                    tail.offset = size - UInt64(Self.readBudget)
                    try handle.seek(toOffset: tail.offset - 1)
                    tail.lines.skipLine = try handle.read(upToCount: 1)?.first != 10
                }
                if let project {
                    events.append(AgentEvent(sessionID: id, turnID: nil, date: .distantPast, kind: .projectPath(project)))
                }
                if let parentID {
                    events.append(AgentEvent(sessionID: id, turnID: nil, date: .distantPast, kind: .spawned(parentID: parentID, nickname: nickname)))
                }
            }

            watchWrites(at: path, stamp: stamp)
            let offset = tail.offset
            try handle.seek(toOffset: offset)
            if let data = try handle.read(upToCount: Self.readBudget), !data.isEmpty {
                tail.offset += UInt64(data.count)
                let sessionID = tail.sessionID
                tail.lines.ingest(data, lineLimit: Self.readBudget) { line in
                    if let event = decoder.event(line, sessionID: sessionID) { events.append(event) }
                }
            }
            tail.modifiedAt = modifiedAt
            tails[path] = tail
            if tails.count > Self.fileBudget + 16, let oldest = tails.filter({ $0.key != path })
                .min(by: { $0.value.modifiedAt < $1.value.modifiedAt }) {
                tails.removeValue(forKey: oldest.key)
                stopWatchingWrites(at: oldest.key)
            }
            if let originFromStart {
                let firstEvent = events.first { $0.date != .distantPast }?.date ?? modifiedAt
                events.insert(AgentEvent(
                    sessionID: tail.sessionID, turnID: nil, date: firstEvent,
                    kind: .rolloutOrigin(fromStart: originFromStart)
                ), at: 0)
            }
            if !events.isEmpty { receive(.events(events)) }
            if offset < tail.offset, tail.offset < size {
                queue.async { [weak self] in
                    guard let self, self.running else { return }
                    _ = self.refresh(path)
                }
            }
        } catch {
            // The file can change between the metadata lookup and the read. Reopen on the next update.
        }
        return tails[path] != nil
    }

    private func removeTrackedFile(at path: String) {
        stopWatchingWrites(at: path)
        excluded.removeValue(forKey: path)
        if let previous = tails.removeValue(forKey: path) { receive(.removed(previous.sessionID)) }
    }

    private func readHeader(from handle: FileHandle) throws -> Data? {
        var header = Data()
        while header.count < Self.readBudget {
            let count = min(8_192, Self.readBudget - header.count)
            guard let part = try handle.read(upToCount: count), !part.isEmpty else { return nil }
            if let newline = part.firstIndex(of: 10) {
                header.append(contentsOf: part[..<newline])
                return header
            }
            header.append(part)
        }
        return nil
    }

    private func refreshTitles() {
        let manager = FileManager.default
        guard let attributes = try? manager.attributesOfItem(atPath: index.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
              let size = (attributes[.size] as? NSNumber)?.uint64Value,
              let date = attributes[.modificationDate] as? Date else {
            if indexStamp != nil {
                indexStamp = nil
                receive(.titles([:]))
            }
            return
        }
        guard indexStamp?.0 != fileNumber || indexStamp?.1 != size || indexStamp?.2 != date,
              let handle = try? FileHandle(forReadingFrom: index) else { return }
        defer { try? handle.close() }

        do {
            let budget: UInt64 = 262_144
            let offset = size > budget ? size - budget : 0
            try handle.seek(toOffset: offset)
            let bytes = try handle.read(upToCount: Int(budget)) ?? Data()
            let lines = bytes.split(separator: 10)
            var titles: [String: String] = [:]
            for line in lines.dropFirst(offset == 0 ? 0 : 1) {
                if let (id, title) = decoder.title(line) {
                    titles[id] = title.isEmpty ? nil : title
                }
            }
            indexStamp = (fileNumber, size, date)
            receive(.titles(titles))
        } catch {
            // Keep the current titles until the next notification or reconciliation.
        }
    }

    private func refreshHookEvents() {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: hookEvents.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let number = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
              let size = (attributes[.size] as? NSNumber)?.uint64Value,
              let modifiedAt = attributes[.modificationDate] as? Date else {
            hookTail = nil
            stopWatchingWrites(at: hookEvents.path)
            return
        }
        let stamp = FileStamp(number: number, size: size, modifiedAt: modifiedAt)
        watchWrites(at: hookEvents.path, stamp: stamp)
        let previous = hookTail
        if previous?.stamp.number == number, previous?.offset == size, previous?.stamp.modifiedAt == modifiedAt { return }
        guard let handle = try? FileHandle(forReadingFrom: hookEvents) else { return }
        defer { try? handle.close() }

        let budget: UInt64 = 131_072
        let firstByte = size > budget ? size - budget : 0
        do {
            var offset = firstByte
            var lines = JSONLines()
            if let previous, previous.stamp.number == number, previous.offset >= firstByte, previous.offset < size {
                offset = previous.offset
                lines = previous.lines
            } else if firstByte > 0 {
                try handle.seek(toOffset: firstByte - 1)
                lines.skipLine = try handle.read(upToCount: 1)?.first != 10
            }
            try handle.seek(toOffset: offset)
            let data = try handle.read(upToCount: Int(size - offset)) ?? Data()
            var events: [AgentEvent] = []
            let now = Date()
            lines.ingest(data, lineLimit: 1_024) { line in
                if let event = decoder.hookEvent(line, now: now) { events.append(event) }
            }
            hookTail = (stamp, offset + UInt64(data.count), lines)
            // Read a newly created rollout immediately, without waiting for the
            // coalesced directory notification. Only the log can start a turn.
            var checked = Set<String>()
            for event in events.reversed() where event.date > now.addingTimeInterval(-30) {
                guard case .promptReceived = event.kind,
                      checked.insert(event.sessionID).inserted else { continue }
                refreshPromptSession(event)
            }
            if !events.isEmpty { receive(.events(events)) }
        } catch {
            // A replacement can race the read. The watcher or reconciliation will reopen it.
        }
    }

    private func refreshPromptSession(_ event: AgentEvent) {
        if let path = tails.first(where: { $0.value.sessionID == event.sessionID })?.key {
            _ = refresh(path)
            return
        }
        let layout = DateFormatter()
        layout.locale = Locale(identifier: "en_US_POSIX")
        layout.calendar = Calendar(identifier: .gregorian)
        layout.dateFormat = "yyyy/MM/dd"
        let folder = sessions.appending(path: layout.string(from: event.date), directoryHint: .isDirectory)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
              let name = names.first(where: {
                  $0.hasPrefix("rollout-") && $0.hasSuffix("-\(event.sessionID).jsonl")
              }) else { return }
        if refresh(folder.appending(path: name).path) { reportHealth() }
    }

    private func reportHealth() {
        guard sessionDirectoryReady() else { return }
        setHealth(stream == nil ? .delayed : tails.isEmpty ? .empty : .watching)
    }

    private func sessionDirectoryReady() -> Bool {
        let manager = FileManager.default
        guard manager.isReadableFile(atPath: root.path) else {
            setHealth(.inaccessible)
            return false
        }
        var isDirectory = ObjCBool(false)
        guard manager.fileExists(atPath: sessions.path, isDirectory: &isDirectory) else {
            if !tails.isEmpty {
                for path in Array(tails.keys) { removeTrackedFile(at: path) }
                excluded.removeAll()
            }
            setHealth(.empty)
            return false
        }
        guard isDirectory.boolValue, manager.isReadableFile(atPath: sessions.path) else {
            setHealth(.inaccessible)
            return false
        }
        return true
    }

    private func setHealth(_ value: AgentProviderHealth) {
        guard value != health else { return }
        health = value
        receive(.health(value))
    }
}
