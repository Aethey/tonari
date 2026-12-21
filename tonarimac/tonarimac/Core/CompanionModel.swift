import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

@Observable
final class CompanionModel {
    struct Display: Equatable {
        var sessionID: String?
        var projectName: String?
        var taskName: String?
        var status: AgentStatus = .unknown
        var activity: AgentActivity?
        var failureCode: AgentFailureCode?
        var startedAt: Date?
        var updatedAt: Date?
    }

    struct Diagnostic: Identifiable {
        let id = UUID()
        let time = Date()
        let key: String
        let argument: String?

        func localized(in language: TonariLanguage) -> String {
            argument.map { language.text(key, $0) } ?? language.text(key)
        }
    }

    private enum Preference {
        static let device = "deviceID"
        static let sourceBookmark = "codexSourceBookmark"
        static let hookPromptFolder = "codexHookPromptFolder"
        static let folderPromptOffered = "codexFolderPromptOffered"
        static let autoStart = "bluetoothAutoStart"
        static let project = "shareProjectName"
        static let task = "shareTaskTitle"
        static let usage = "shareCodexUsage"
        static let language = "interfaceLanguage"
    }

    let crossing = DesktopCrossing()
    let peripheral: TonariPeripheral
    private(set) var display = Display()
    private(set) var health = AgentProviderHealth.needsFolder
    private(set) var sessions = AgentSessions()
    private(set) var latestUsage: CodexUsage?
    private(set) var selectedSessionID: String?
    var requestingFolder: Bool { folderRequest != nil }
    private(set) var diagnostics: [Diagnostic] = []
    var language: TonariLanguage {
        didSet { defaults.set(language.rawValue, forKey: Preference.language) }
    }
    var autoStart: Bool {
        didSet { defaults.set(autoStart, forKey: Preference.autoStart) }
    }
    var shareProject: Bool {
        didSet {
            defaults.set(shareProject, forKey: Preference.project)
            refresh(at: Date(), forceSnapshot: oldValue != shareProject)
        }
    }
    var shareTask: Bool {
        didSet {
            defaults.set(shareTask, forKey: Preference.task)
            refresh(at: Date(), forceSnapshot: oldValue != shareTask)
        }
    }
    var shareUsage: Bool {
        didSet {
            defaults.set(shareUsage, forKey: Preference.usage)
            refresh(at: Date(), forceSnapshot: oldValue != shareUsage)
        }
    }

    private let defaults = UserDefaults.standard
    private let provider: any AgentEventProvider = CodexSessionProvider()
    private var folderRequest: (panel: NSOpenPanel, forHooks: Bool)?
    @ObservationIgnored private var sourceDirectory: URL?
    @ObservationIgnored private var startupBluetoothPending = false
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var publishedSnapshot: StateSnapshot?
    @ObservationIgnored private var publishedAt = Date.distantPast

    init() {
        let existing = defaults.string(forKey: Preference.device).flatMap { UUID(uuidString: $0) }
        let deviceID = (existing ?? UUID()).uuidString.lowercased()
        defaults.set(deviceID, forKey: Preference.device)
        peripheral = TonariPeripheral(deviceID: deviceID)
        autoStart = defaults.object(forKey: Preference.autoStart) as? Bool ?? true
        shareProject = defaults.bool(forKey: Preference.project)
        shareTask = defaults.bool(forKey: Preference.task)
        shareUsage = defaults.object(forKey: Preference.usage) as? Bool ?? true
        language = defaults.string(forKey: Preference.language).flatMap(TonariLanguage.init(rawValue:))
            ?? .preferred

        peripheral.diagnose = { [weak self] key, argument in self?.addDiagnostic(key, argument: argument) }
        peripheral.taskDetailProvider = { [weak self] taskID in self?.taskDetail(for: taskID, at: Date()) }
        peripheral.dailyReportProvider = { [weak self] query, day in
            self?.dailyReport(for: query, in: day, now: Date()) ?? DailyReportMessage(requestId: query.requestId)
        }
    }

    func start() {
        crossing.start(self)
        refresh(at: Date(), forceSnapshot: true)
        restoreFolder()
        startupBluetoothPending = true
        if sourceDirectory == nil && !defaults.bool(forKey: Preference.folderPromptOffered) {
            chooseFolder()
            return
        }
        startBluetoothIfReady()
    }

    func chooseFolder() { presentFolderPanel(forHooks: false) }

    func setupHooks() { presentFolderPanel(forHooks: true) }

    private func presentFolderPanel(forHooks: Bool) {
        if let current = folderRequest {
            if current.forHooks == forHooks && current.panel.isVisible {
                NSApp.activate()
                current.panel.makeKeyAndOrderFront(nil)
                return
            }
            // Invalidate before cancel: a late callback must not finish a newer request.
            folderRequest = nil
            current.panel.cancel(nil)
        }
        let panel = NSOpenPanel()
        panel.title = language.text(forHooks ? "hook.setup" : "folder.title")
        panel.message = language.text(forHooks ? "hook.message" : "folder.message")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.allowedContentTypes = [.folder]
        panel.prompt = language.text(forHooks ? "hook.install" : "folder.allow")
        let suggested = suggestedCodexDirectory()
        panel.directoryURL = sourceDirectory ?? suggested
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        folderRequest = (panel, forHooks)
        NSApp.activate()
        panel.begin { [weak self, weak panel] response in
            guard let self, let panel, self.folderRequest?.panel === panel else { return }
            self.folderRequest = nil
            if !forHooks && response == .cancel {
                self.defaults.set(true, forKey: Preference.folderPromptOffered)
            }
            if response == .OK, let folder = panel.url {
                if forHooks {
                    self.installHooks(in: folder)
                } else {
                    self.authorize(folder, suggested: suggested)
                }
            }
            self.startBluetoothIfReady()
        }
        if folderRequest?.panel === panel {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private func installHooks(in folder: URL) {
        defer { folder.stopAccessingSecurityScopedResource() }
        let result: String
        do {
            guard folder.standardizedFileURL.path == sourceDirectory?.standardizedFileURL.path else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            try CodexHookInstaller.install(in: folder)
            result = "hook.review"
        } catch CodexHookInstaller.Issue.conflict {
            result = "hook.conflict"
        } catch {
            result = "hook.failed"
        }
        addDiagnostic(result)
        let alert = NSAlert()
        alert.messageText = language.text("hook.setup")
        alert.informativeText = language.text(result)
        alert.runModal()
    }

    private func suggestedCodexDirectory() -> URL? {
        let user = NSUserName()
        let home = FileManager.default.homeDirectory(forUser: user)
            ?? NSHomeDirectoryForUser(user).map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let path = ProcessInfo.processInfo.environment["CODEX_HOME"] {
            if path.hasPrefix("/") { return URL(fileURLWithPath: path, isDirectory: true) }
            if path.hasPrefix("~/"), let home {
                return home.appending(path: String(path.dropFirst(2)), directoryHint: .isDirectory)
            }
        }
        return home?.appending(path: ".codex", directoryHint: .isDirectory)
    }

    private func authorize(_ folder: URL, suggested: URL?) {
        defer { folder.stopAccessingSecurityScopedResource() }
        do {
            var isDirectory = ObjCBool(false)
            let manager = FileManager.default
            let path = folder.appending(path: "sessions", directoryHint: .isDirectory)
            let hasSessions = manager.fileExists(atPath: path.path, isDirectory: &isDirectory) && isDirectory.boolValue
            let isSuggested = folder.standardizedFileURL.path == suggested?.standardizedFileURL.path
            let hasConfig = manager.fileExists(atPath: folder.appending(path: "config.toml").path)
            guard hasSessions || isSuggested || hasConfig else {
                addDiagnostic("diagnostic.invalidFolder")
                return
            }
            try startMonitoring(from: makeBookmark(folder))
        } catch {
            addDiagnostic("diagnostic.bookmarkFailed")
        }
    }

    private func startBluetoothIfReady() {
        guard startupBluetoothPending else { return }
        guard autoStart else {
            startupBluetoothPending = false
            return
        }
        guard sourceDirectory != nil || defaults.bool(forKey: Preference.autoStart) else { return }
        startupBluetoothPending = false
        peripheral.setEnabled(true)
    }

    func stopMonitoring() {
        generation = UUID()
        provider.stop()
        defaults.removeObject(forKey: Preference.sourceBookmark)
        sourceDirectory = nil
        selectedSessionID = nil
        health = .needsFolder
        sessions = AgentSessions()
        latestUsage = nil
        refresh(at: Date(), forceSnapshot: true)
        addDiagnostic("diagnostic.monitorStopped")
    }

    func selectSession(_ id: String?) {
        selectedSessionID = id
        refresh(at: Date())
    }

    func quit() {
        let panel = folderRequest?.panel
        folderRequest = nil
        panel?.cancel(nil)
        timer?.invalidate()
        provider.stop()
        peripheral.setEnabled(false)
        NSApp.terminate(nil)
    }

    private func restoreFolder() {
        guard let bookmark = defaults.data(forKey: Preference.sourceBookmark) else { return }
        do {
            try startMonitoring(from: bookmark)
        } catch {
            health = .inaccessible
            refresh(at: Date())
            addDiagnostic("diagnostic.bookmarkExpired")
        }
    }

    private func startMonitoring(from bookmark: Data) throws {
        var stale = false
        let folder = try URL(
            resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI],
            relativeTo: nil, bookmarkDataIsStale: &stale
        )
        guard folder.startAccessingSecurityScopedResource() else {
            throw CocoaError(.fileReadNoPermission)
        }
        defer { folder.stopAccessingSecurityScopedResource() }
        let currentBookmark = stale ? try makeBookmark(folder) : bookmark
        defaults.set(currentBookmark, forKey: Preference.sourceBookmark)
        defaults.set(true, forKey: Preference.folderPromptOffered)

        generation = UUID()
        let currentGeneration = generation
        sourceDirectory = folder
        selectedSessionID = nil
        sessions = AgentSessions()
        latestUsage = nil
        health = .reading
        refresh(at: Date(), forceSnapshot: true)
        provider.start(at: folder) { [weak self] update in
            guard let self, self.generation == currentGeneration else { return }
            self.receive(update)
        }
        addDiagnostic("diagnostic.monitorStarted")
        if defaults.string(forKey: Preference.hookPromptFolder) != folder.path {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == currentGeneration, !self.requestingFolder else { return }
                self.defaults.set(folder.path, forKey: Preference.hookPromptFolder)
                self.setupHooks()
            }
        }
    }

    private func makeBookmark(_ folder: URL) throws -> Data {
        try folder.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil, relativeTo: nil
        )
    }

    private func receive(_ update: AgentProviderUpdate) {
        switch update {
        case let .health(value):
            health = value
            if value == .inaccessible || value == .delayed { addDiagnostic(value.localizationKey) }
        case let .events(events):
            var newestUsage = latestUsage
            for event in events {
                if case let .tokens(usage?, _) = event.kind, usage.observedAt > (newestUsage?.observedAt ?? .distantPast) {
                    newestUsage = usage
                }
            }
            if newestUsage != latestUsage { latestUsage = newestUsage }
            sessions.apply(events)
            if let selectedSessionID, sessions.all[selectedSessionID] == nil {
                self.selectedSessionID = nil
            }
        case let .titles(titles):
            sessions.applyTitles(titles)
        case let .removed(id):
            sessions.remove(id)
            if selectedSessionID == id { selectedSessionID = nil }
        case let .historyMayBePartial(date):
            sessions.markHistoryIncomplete(through: date)
        }
        refresh(at: Date())
    }

    private func refresh(at now: Date, forceSnapshot: Bool = false) {
        let available = health == .watching || health == .delayed || health == .empty
        let current = available ? sessions.primary(preferredID: selectedSessionID, at: now) : nil
        var next = Display()
        var nextRefresh: Date?
        if let current {
            let (status, activity, deadline) = current.presentation(at: now)
            nextRefresh = deadline
            if selectedSessionID == nil, let window = current.followWindow(at: now) {
                nextRefresh = min(nextRefresh ?? window.expires, window.expires)
            }
            next = Display(
                sessionID: current.id, projectName: current.projectName,
                taskName: activity == nil ? nil : current.taskTitle,
                status: status, activity: activity, failureCode: current.failureCode,
                startedAt: status == .unknown || status == .idle && activity == nil ? nil : current.startedAt,
                updatedAt: current.updatedAt == .distantPast ? nil : current.updatedAt
            )
        }
        if next != display { display = next }
        let active = available ? activeTasks(at: now, nextRefresh: &nextRefresh) : nil
        let failure = available ? recentFailure(at: now, primaryID: current?.id, nextRefresh: &nextRefresh) : nil
        let snapshot = StateSnapshot(
            deviceId: peripheral.deviceID,
            sessionId: next.sessionID,
            sequence: (publishedSnapshot?.sequence ?? 0) &+ 1,
            projectName: shareProject ? next.projectName.flatMap { CodexRollout.displayText($0, maxBytes: 72) } : nil,
            taskName: shareTask ? next.taskName : nil,
            status: next.status,
            activity: next.activity?.label,
            startedAt: next.startedAt,
            updatedAt: next.updatedAt ?? now,
            codexUsage: available && shareUsage ? latestUsage : nil,
            activeTasks: active,
            dailyAccess: DailyAccess(titles: shareTask, projects: shareProject, tokens: shareUsage),
            failureCode: next.failureCode, recentFailure: failure
        )
        let timeChanged = next.updatedAt.map { $0 != publishedSnapshot?.updatedAt } ?? false
        let usageTimeChanged = snapshot.codexUsage?.observedAt != publishedSnapshot?.codexUsage?.observedAt
        if forceSnapshot || publishedSnapshot?.hasSameContent(as: snapshot) != true {
            publish(snapshot, at: now, discardPending: forceSnapshot)
        } else if timeChanged || usageTimeChanged {
            let canSendAt = publishedAt.addingTimeInterval(5)
            if now >= canSendAt {
                publish(snapshot, at: now)
            } else {
                nextRefresh = min(nextRefresh ?? canSendAt, canSendAt)
            }
        }
        scheduleRefresh(at: nextRefresh, now: now)
        peripheral.refreshTaskDetail()
    }

    private func activeTasks(at now: Date, nextRefresh: inout Date?) -> [BlackboardTask] {
        let active = sessions.all.values.filter { $0.isActive(at: now) }
        let activeIDs = Set(active.map(\.id))
        var tasks: [BlackboardTask] = []
        for session in active {
            let (status, activity, deadline) = session.presentation(at: now)
            if let deadline { nextRefresh = min(nextRefresh ?? deadline, deadline) }
            let parent = session.parentID.flatMap { activeIDs.contains($0) ? $0 : nil }
            tasks.append(taskSummary(session, status: status, activity: activity, parentID: parent, at: now))
        }
        return tasks.sorted { $0.id < $1.id }
    }

    private func recentFailure(at now: Date, primaryID: String?, nextRefresh: inout Date?) -> BlackboardTask? {
        let failed = sessions.all.values.filter { session in
            guard let deadline = session.failureNoticeDeadline else { return false }
            return session.id == primaryID || now < deadline
        }.max { first, second in
            let lhs = first.endedAt ?? .distantPast
            let rhs = second.endedAt ?? .distantPast
            return lhs == rhs ? first.id < second.id : lhs < rhs
        }
        guard let failed else { return nil }
        if failed.id != primaryID, let deadline = failed.failureNoticeDeadline {
            nextRefresh = min(nextRefresh ?? deadline, deadline)
        }
        return taskSummary(failed, status: .error, activity: .error, parentID: failed.parentID, at: now)
    }

    private func taskSummary(
        _ session: AgentSession, status: AgentStatus, activity: AgentActivity?, parentID: String?, at now: Date
    ) -> BlackboardTask {
        let toolCount = session.activeToolCount
        let phase: BlackboardTask.Phase
        switch status {
        case .waiting: phase = .waiting
        case _ where toolCount > 0: phase = .callingTool
        case .thinking: phase = .thinking
        case .reviewing: phase = .reviewing
        case _ where activity == .receivedPrompt: phase = .received
        default: phase = .working
        }
        let summary = phase == .callingTool && (activity == nil || activity == .working || activity == .thinking)
            ? AgentActivity.callingTool.label : activity?.label
        return BlackboardTask(
            id: session.id.replacingOccurrences(of: "-", with: ""), phase: phase,
            title: shareTask ? session.taskTitle : nil,
            project: shareProject ? session.projectName.flatMap { CodexRollout.displayText($0, maxBytes: 72) } : nil,
            activity: summary, startedAt: session.startedAt,
            toolCount: toolCount > 0 ? toolCount : nil, isSubagent: session.parentID != nil ? true : nil,
            parentID: parentID?.replacingOccurrences(of: "-", with: ""), step: session.currentStep(at: now),
            stepText: shareTask ? session.currentStepText(at: now) : nil, failureCode: session.failureCode
        )
    }

    private func taskDetail(for taskID: String, at now: Date) -> TaskDetail? {
        guard health == .watching || health == .delayed || health == .empty,
              let session = sessions.all.values.first(where: { $0.id.replacingOccurrences(of: "-", with: "") == taskID })
        else { return nil }
        let (status, activity, _) = session.presentation(at: now)
        return TaskDetail(
            task: taskSummary(session, status: status, activity: activity, parentID: session.parentID, at: now),
            status: session.terminalStatus ?? status, isActive: session.isActive(at: now),
            instruction: shareTask ? session.instructionPreview : nil,
            tokens: shareUsage ? session.tokenReading : nil
        )
    }

    private func dailyReport(for query: DailyQuery, in day: DateInterval, now: Date) -> DailyReportMessage {
        var reply = DailyReportMessage(requestId: query.requestId)
        guard health == .watching || health == .delayed || health == .empty else { return reply }
        let finished = sessions.daily.finished(in: day)
        let usage = sessions.daily.usage(in: day)
        reply.summary = .init(
            completed: finished.count { $0.status == .completed },
            totalTokens: shareUsage ? usage.total : nil,
            incomplete: sessions.daily.incompleteThrough >= day.start || (shareUsage && usage.incomplete)
        )
        guard query.includeTasks else { return reply }
        let active = sessions.all.values.filter { session in
            guard let start = session.startedAt, start < day.end else { return false }
            return start >= day.start || session.isActive(at: now)
        }.compactMap { $0.dailyActiveTask(at: now) }
        let ordered = (active + finished).sorted {
            $0.sortDate == $1.sortDate ? $0.id < $1.id : $0.sortDate > $1.sortDate
        }
        let start = query.after.flatMap { id in ordered.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
        let page = ordered.dropFirst(start).prefix(3)
        reply.tasks = page.map {
            var task = $0
            if !shareTask { task.title = nil }
            if !shareProject { task.project = nil }
            if !shareUsage { task.tokens = nil }
            return task
        }
        if start + page.count < ordered.count { reply.next = page.last?.id }
        return reply
    }

    private func publish(_ snapshot: StateSnapshot, at now: Date, discardPending: Bool = false) {
        publishedSnapshot = snapshot
        publishedAt = now
        peripheral.publish(snapshot, discardPendingSnapshot: discardPending)
    }

    private func scheduleRefresh(at deadline: Date?, now: Date) {
        if let timer, timer.isValid, timer.fireDate == deadline { return }
        timer?.invalidate()
        timer = nil
        guard let deadline else { return }
        let timer = Timer(timeInterval: max(0, deadline.timeIntervalSince(now)), repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh(at: Date())
            }
        }
        timer.fireDate = deadline
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func addDiagnostic(_ key: String, argument: String? = nil) {
        diagnostics.append(Diagnostic(key: key, argument: argument))
        if diagnostics.count > 30 { diagnostics.removeFirst() }
    }
}
