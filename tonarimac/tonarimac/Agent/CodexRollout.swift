import Foundation

nonisolated enum CodexRollout {
    enum Metadata {
        case session(id: String, path: String?, parentID: String?, nickname: String?)
        case excluded
    }

    struct Decoder {
        private let json = JSONDecoder()
        private let fractional: ISO8601DateFormatter
        private let standard = ISO8601DateFormatter()

        init() {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            self.fractional = formatter
        }

        func metadata(_ line: Data) -> Metadata? {
            guard let record = try? json.decode(Header.self, from: line), record.type == "session_meta",
                  let id = UUID(uuidString: record.payload.id)?.uuidString.lowercased() else { return nil }
            let source = record.payload.source
            if let spawn = source.spawn, let parentID = UUID(uuidString: spawn.parentThreadID)?.uuidString.lowercased(),
               parentID != id {
                let nickname = spawn.nickname.flatMap { displayText($0, maxBytes: 72) }
                return .session(id: id, path: record.payload.cwd, parentID: parentID, nickname: nickname)
            }
            guard let name = source.name, !["subagent", "unknown"].contains(name.lowercased()) else { return .excluded }
            return .session(id: id, path: record.payload.cwd, parentID: nil, nickname: nil)
        }

        func event(_ line: Data, sessionID: String) -> AgentEvent? {
            guard let record = try? json.decode(Record.self, from: line),
                  let observation = record.observation, let timestamp = record.timestamp,
                  let date = fractional.date(from: timestamp) ?? standard.date(from: timestamp),
                  date.timeIntervalSinceNow < 30 else { return nil }
            let kind: AgentEvent.Kind
            switch observation {
            case let .turnStart(seconds):
                let started = seconds.map { Date(timeIntervalSince1970: $0) }
                kind = .turnStarted(started.flatMap { abs($0.timeIntervalSince(date)) < 3_600 ? $0 : nil } ?? date)
            case let .event(value):
                kind = value
            case let .tokens(limits, counts):
                let usage: CodexUsage? = limits.flatMap { limits in
                    guard limits.primary != nil || limits.secondary != nil else { return nil }
                    return CodexUsage(observedAt: date, primary: limits.primary, secondary: limits.secondary,
                                      prefersFiveHourWindow: limits.planType.map { $0 == "plus" })
                }
                kind = .tokens(limits: usage, totals: counts)
            }
            return AgentEvent(sessionID: sessionID, turnID: record.turnID, date: date, kind: kind)
        }

        func title(_ line: Data) -> (String, String)? {
            guard let index = try? json.decode(IndexEntry.self, from: line),
                  let id = UUID(uuidString: index.id)?.uuidString.lowercased() else { return nil }
            return (id, displayText(index.threadName, maxBytes: 120) ?? "")
        }

        func hookEvent(_ line: Data, now: Date) -> AgentEvent? {
            guard line.count <= 1_024, let hook = try? json.decode(HookEntry.self, from: line),
                  hook.version == 1, hook.at.isFinite, (1...128).contains(hook.turnId.utf8.count),
                  let id = UUID(uuidString: hook.sessionId)?.uuidString.lowercased() else { return nil }
            let date = Date(timeIntervalSince1970: hook.at)
            guard (-120...30).contains(date.timeIntervalSince(now)) else { return nil }
            let kind: AgentEvent.Kind
            switch hook.event {
            case "prompt_received": kind = .promptReceived(hook.title.flatMap(safeTaskTitle))
            case "model_requested": kind = .modelRequested
            default: return nil
            }
            return AgentEvent(sessionID: id, turnID: hook.turnId, date: date, kind: kind)
        }
    }

    private struct Header: Decodable {
        struct Payload: Decodable {
            let id: String
            let cwd: String?
            let source: Source
        }

        struct Source: Decodable {
            struct Spawn: Decodable {
                let parentThreadID: String
                let nickname: String?

                enum CodingKeys: String, CodingKey {
                    case parentThreadID = "parent_thread_id"
                    case nickname = "agent_nickname"
                }
            }

            private struct ChildSource: Decodable {
                let subagent: Child

                struct Child: Decodable {
                    let threadSpawn: Spawn?
                    enum CodingKeys: String, CodingKey { case threadSpawn = "thread_spawn" }
                }
            }

            let name: String?
            let spawn: Spawn?

            init(from decoder: any Swift.Decoder) throws {
                let value = try decoder.singleValueContainer()
                name = try? value.decode(String.self)
                spawn = (try? value.decode(ChildSource.self))?.subagent.threadSpawn
            }
        }

        let type: String
        let payload: Payload
    }

    private struct IndexEntry: Decodable {
        enum CodingKeys: String, CodingKey {
            case id
            case threadName = "thread_name"
        }

        let id: String
        let threadName: String
    }

    private struct HookEntry: Decodable {
        let version: Int
        let event: String
        let sessionId: String
        let turnId: String
        let at: Double
        let title: String?
    }

    private struct UserContent: Decodable {
        let type: String
        let text: String?
    }

    private enum Field: String, CodingKey {
        case type, timestamp, payload, cwd, id, name, item, arguments, input, command, commandActions, content, message, role, info
        case changes, tool, summary, error
        case summaryText = "summary_text"
        case turnID = "turn_id"
        case startedAt = "started_at"
        case callID = "call_id"
        case willRetry = "will_retry"
        case codexErrorInfo = "codex_error_info"
        case parsedCommand = "parsed_cmd"
        case rateLimits = "rate_limits"
    }

    private typealias Fields = KeyedDecodingContainer<Field>

    private struct Record: Decodable {
        enum Observation {
            case turnStart(TimeInterval?)
            case event(AgentEvent.Kind)
            case tokens(RateLimits?, AgentTokenTotals?)
        }

        var timestamp: String?
        var turnID: String?
        var observation: Observation?

        init(from decoder: any Swift.Decoder) throws {
            let record = try decoder.container(keyedBy: Field.self)
            let type = try record.decode(String.self, forKey: .type)
            guard type == "event_msg" || type == "turn_context" || type == "response_item" else { return }
            let payload = try record.nestedContainer(keyedBy: Field.self, forKey: .payload)
            timestamp = try record.decode(String.self, forKey: .timestamp)
            turnID = try? payload.decode(String.self, forKey: .turnID)

            switch type {
            case "turn_context":
                observation = (try? payload.decode(String.self, forKey: .cwd)).map { .event(.projectPath($0)) }
            case "response_item":
                observation = responseItem(payload).map { .event($0) }
            default:
                if let type = try? payload.decode(String.self, forKey: .type) {
                    if type == "task_started" || type == "turn_started" {
                        observation = .turnStart(try? payload.decode(TimeInterval.self, forKey: .startedAt))
                    } else if type == "token_count" {
                        observation = .tokens(
                            try? payload.decode(RateLimits.self, forKey: .rateLimits),
                            (try? payload.decode(TokenInfo.self, forKey: .info))?.total.counts
                        )
                    } else {
                        observation = eventKind(type, payload).map { .event($0) }
                    }
                }
            }
        }
    }

    private struct TokenInfo: Decodable {
        struct Total: Decodable {
            let input: UInt64
            let output: UInt64
            let total: UInt64

            enum CodingKeys: String, CodingKey {
                case input = "input_tokens", output = "output_tokens", total = "total_tokens"
            }

            var counts: AgentTokenTotals { AgentTokenTotals(input: input, output: output, total: total) }
        }

        let total: Total
        enum CodingKeys: String, CodingKey { case total = "total_token_usage" }
    }

    private struct RateLimits: Decodable {
        private struct Window: Decodable {
            let usedPercent: Double
            let windowMinutes: Int?
            let resetsAt: Int64?

            enum CodingKeys: String, CodingKey {
                case usedPercent = "used_percent"
                case windowMinutes = "window_minutes"
                case resetsAt = "resets_at"
            }

            var summary: CodexUsage.Window? {
                guard usedPercent.isFinite, usedPercent >= 0 else { return nil }
                let remaining = usedPercent >= 100 ? 0 : max(1, 100 - Int(usedPercent.rounded(.up)))
                let reset = resetsAt.flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0)) : nil }
                let minutes = windowMinutes.flatMap { $0 > 0 ? $0 : nil }
                return CodexUsage.Window(remainingPercent: remaining, windowMinutes: minutes, resetsAt: reset)
            }
        }

        let primary: CodexUsage.Window?
        let secondary: CodexUsage.Window?
        let planType: String?

        enum CodingKeys: String, CodingKey {
            case limitID = "limit_id"
            case planType = "plan_type"
            case primary, secondary
        }

        init(from decoder: any Swift.Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            planType = (try? fields.decode(String.self, forKey: .planType))?.lowercased()
            let id = try fields.decodeIfPresent(String.self, forKey: .limitID)
            guard id == nil || id?.lowercased() == "codex" else {
                primary = nil
                secondary = nil
                return
            }
            primary = (try? fields.decode(Window.self, forKey: .primary))?.summary
            secondary = (try? fields.decode(Window.self, forKey: .secondary))?.summary
        }
    }

    private static func responseItem(_ payload: Fields) -> AgentEvent.Kind? {
        guard let type = try? payload.decode(String.self, forKey: .type) else { return nil }
        if type == "reasoning" {
            let parts = try? payload.decode([SummaryPart].self, forKey: .summary)
            let summaries = (parts ?? []).filter { $0.type == "summary_text" }.map(\.text)
            return .activity(.thinking, heading: progressHeading(in: summaries))
        }
        if type == "message", (try? payload.decode(String.self, forKey: .role)) == "user" {
            return userInstruction(in: payload)
        }
        guard let id = try? payload.decode(String.self, forKey: .callID) else { return nil }
        switch type {
        case "function_call", "custom_tool_call":
            let name = try? payload.decode(String.self, forKey: .name)
            let step: AgentStep
            switch name {
            case "apply_patch":
                let patch = (try? payload.decode(String.self, forKey: .input))
                    ?? (try? payload.decode(String.self, forKey: .arguments)) ?? ""
                step = patchStep(patch)
            case "web_search":
                step = .searchingWeb
            case "update_plan":
                step = .updatingPlan
            case "shell", "shell_command", "exec_command", "unified_exec":
                if let value = try? payload.decode(String.self, forKey: .arguments), value.utf8.count <= 16_384,
                   let args = try? JSONDecoder().decode(ShellArguments.self, from: Data(value.utf8)) {
                    step = args.step
                } else {
                    step = .runningCommand
                }
            case "exec" where type == "custom_tool_call":
                let input = (try? payload.decode(String.self, forKey: .input)) ?? ""
                step = wrapperStep(input)
            default:
                step = toolStep(name)
            }
            return .operationRequested(id, finished(step.activity) ?? .working, step: step)
        case "function_call_output", "custom_tool_call_output":
            return .operationEnded(id, nil)
        default:
            return nil
        }
    }

    private static func eventKind(_ type: String, _ payload: Fields) -> AgentEvent.Kind? {
        let id = (try? payload.decode(String.self, forKey: .callID)) ?? (try? payload.decode(String.self, forKey: .id))
        switch type {
        case "task_complete", "task_completed", "turn_complete", "turn_completed":
            if payload.contains(.error), (try? payload.decodeNil(forKey: .error)) == false {
                return .turnEnded(.error, failure: failureCode(in: payload))
            }
            return .turnEnded(.completed)
        case "turn_aborted", "task_aborted":
            return .turnEnded(.cancelled)
        case "error":
            guard (try? payload.decode(Bool.self, forKey: .willRetry)) == false,
                  (try? payload.decode(String.self, forKey: .turnID)) != nil else { return nil }
            return .turnEnded(.error, failure: failureCode(in: payload))
        case "exec_command_begin":
            let step = commandStep(payload)
            return id.map { .operationStarted($0, step.activity, step: step) }
        case "exec_command_end":
            return .operationEnded(id, finished(commandStep(payload).activity))
        case "patch_apply_begin":
            return id.map { .operationStarted($0, .editing, step: changeStep(payload)) }
        case "patch_apply_end":
            return .operationEnded(id, .edited)
        case "web_search_begin":
            return id.map { .operationStarted($0, .searching, step: .searchingWeb) }
        case "web_search_end":
            return .operationEnded(id, .searched)
        case "mcp_tool_call_begin":
            return id.map { .operationStarted($0, .callingTool, step: toolStep(try? payload.decode(String.self, forKey: .tool))) }
        case "mcp_tool_call_end":
            return .operationEnded(id, nil)
        case "entered_review_mode":
            return .operationStarted("review", .reviewing, step: .reviewingChanges)
        case "exited_review_mode":
            return .operationEnded("review", nil)
        case "exec_approval_request", "apply_patch_approval_request", "request_user_input", "request_permissions":
            return id.map { .waiting($0) }
        case "user_message":
            guard let text = try? payload.decode(String.self, forKey: .message) else { return nil }
            return userInstruction(text) ?? .taskInstruction(title: nil, preview: nil)
        case "item_started", "item_completed":
            guard let item = try? payload.nestedContainer(keyedBy: Field.self, forKey: .item),
                  let itemID = try? item.decode(String.self, forKey: .id) else { return nil }
            if type == "item_completed", let itemType = try? item.decode(String.self, forKey: .type),
               ["UserMessage", "userMessage", "user_message"].contains(itemType) {
                return userInstruction(in: item) ?? .taskInstruction(title: nil, preview: nil)
            }
            if (try? item.decode(String.self, forKey: .type))?.lowercased() == "reasoning" {
                if type == "item_started" { return .operationStarted(itemID, .thinking) }
                let summaries = (try? item.decode([String].self, forKey: .summaryText)) ?? []
                return .operationEnded(itemID, nil, heading: progressHeading(in: summaries))
            }
            guard let step = itemStep(item) else { return .heartbeat }
            if type == "item_started" { return .operationStarted(itemID, step.activity, step: step) }
            return .operationEnded(itemID, finished(step.activity))
        default:
            return nil
        }
    }

    private static func failureCode(in payload: Fields) -> AgentFailureCode? {
        let error = try? payload.nestedContainer(keyedBy: Field.self, forKey: .error)
        let code = (try? error?.decode(String.self, forKey: .codexErrorInfo))
            ?? (try? payload.decode(String.self, forKey: .codexErrorInfo))
        return code.flatMap(AgentFailureCode.init(rawValue:))
    }

    private struct SummaryPart: Decodable {
        let type: String
        let text: String
    }

    private static func progressHeading(in summaries: [String]) -> AgentEvent.ProgressHeading? {
        // The desktop client shows the bold heading of the latest display summary.
        // Only that heading is eligible for sharing. The summary body stays local.
        guard let summary = summaries.last else { return nil }
        let line = summary.prefix(512).split(whereSeparator: \.isNewline).first?
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard line.count > 4, line.hasPrefix("**"), line.hasSuffix("**") else {
            return .init(text: nil)
        }
        let text = String(line.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
        guard !text.contains("**"), isSafeTitleText(text),
              displayText(text, maxBytes: 120) == text else { return .init(text: nil) }
        return .init(text: text)
    }

    private static func userInstruction(in fields: Fields) -> AgentEvent.Kind? {
        let content = (try? fields.decode([UserContent].self, forKey: .content)) ?? []
        return content.prefix(8).lazy.compactMap { part -> AgentEvent.Kind? in
            guard part.type == "text" || part.type == "input_text", let text = part.text else { return nil }
            return userInstruction(text)
        }.first
    }

    private static func userInstruction(_ text: String) -> AgentEvent.Kind? {
        let prefix = String(text.prefix(2_048)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty, !prefix.hasPrefix("<"), !prefix.hasPrefix("# AGENTS.md"),
              !prefix.hasPrefix("## Skills") else { return nil }
        for line in prefix.split(whereSeparator: \.isNewline).prefix(8) {
            let content = line.trimmingCharacters(in: .whitespaces)
            if content.hasPrefix("```") || content.hasPrefix("~~~") { break }
            guard !content.hasPrefix("#") else { continue }
            let safetyText = content.replacingOccurrences(
                of: #"(?i)\btokens?\s*(?:usage|用量|消費|数|limits?)"#, with: "usage", options: .regularExpression
            )
            guard isSafeTitleText(safetyText), let preview = displayText(content, maxBytes: 213) else { continue }
            let title = taskTitle(prefix)
            if content == prefix, content.utf8.count <= 213, text.count <= 2_048 {
                // Even a short single-line prompt is shared only as an excerpt.
                let excerpt = preview.lastIndex(of: " ").map { preview[..<$0] } ?? preview.dropLast()
                return .taskInstruction(title: title, preview: excerpt.isEmpty ? nil : String(excerpt) + "…")
            }
            return .taskInstruction(title: title, preview: preview + "…")
        }
        return .taskInstruction(title: taskTitle(prefix), preview: nil)
    }

    private static func itemStep(_ item: Fields) -> AgentStep? {
        switch (try? item.decode(String.self, forKey: .type))?.lowercased() {
        case "filechange", "file_change": changeStep(item)
        case "websearch", "web_search": .searchingWeb
        case "commandexecution", "command_execution": commandStep(item)
        case "mcptoolcall", "mcp_tool_call", "collabtoolcall", "dynamictoolcall":
            toolStep(try? item.decode(String.self, forKey: .tool))
        case "enteredreviewmode", "entered_review_mode": .reviewingChanges
        case "plan": .updatingPlan
        default: nil
        }
    }

    private static func toolStep(_ name: String?) -> AgentStep {
        switch name?.components(separatedBy: "__").last {
        case "update_plan": .updatingPlan
        case "edit_page", "append_page", "update_page", "write_page", "replace_page_content", "update_document": .editingDocs
        case "read_page", "get_page", "read_file": .readingFiles
        default: .callingTool
        }
    }

    private struct ChangePath: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    private static func changeStep(_ payload: Fields) -> AgentStep {
        let changes = (try? payload.nestedContainer(keyedBy: ChangePath.self, forKey: .changes))?.allKeys ?? []
        return !changes.isEmpty && changes.allSatisfy { isDocumentPath($0.stringValue) } ? .editingDocs : .editingFiles
    }

    private static func isDocumentPath(_ path: String) -> Bool {
        ["md", "mdx", "markdown", "rst", "adoc"].contains((path as NSString).pathExtension.lowercased())
    }

    private static func patchStep(_ input: String) -> AgentStep {
        // A patch header is enough. Keep filenames and patch contents local.
        let prefixes = ["*** Update File: ", "*** Add File: ", "*** Delete File: ", "*** Move to: "]
        let paths = input.prefix(65_536).split(whereSeparator: \.isNewline).compactMap { line in
            prefixes.first(where: { line.hasPrefix($0) }).map { String(line.dropFirst($0.count)) }
        }
        return !paths.isEmpty && paths.allSatisfy {
            isDocumentPath($0.trimmingCharacters(in: .whitespaces))
        } ? .editingDocs : .editingFiles
    }

    private static func wrapperStep(_ input: String) -> AgentStep {
        let script = String(input.prefix(65_536))
        if script.range(of: #"\btools\.apply_patch\s*\("#, options: .regularExpression) != nil {
            return patchStep(script.replacingOccurrences(of: "\\n", with: "\n"))
        }
        if script.range(of: #"\btools\.exec_command\s*\("#, options: .regularExpression) != nil {
            // Wrapped calls may compute the command at runtime. Only read a literal command.
            let pattern = #"\bcmd\s*:\s*["'\x60][^"'\x60\r\n\\$]{1,4096}["'\x60]"#
            if let match = script.range(of: pattern, options: .regularExpression),
               let quote = script[match].firstIndex(where: { "\"'\u{60}".contains($0) }) {
                let command = script[script.index(after: quote)..<script.index(before: match.upperBound)]
                return commandStep(String(command))
            }
            return .runningCommand
        }
        if script.range(of: #"\btools\.web__run\s*\("#, options: .regularExpression) != nil { return .searchingWeb }
        return .callingTool
    }

    private struct CommandAction: Decodable {
        let type: String?
    }

    private struct ShellArguments: Decodable {
        let step: AgentStep

        init(from decoder: any Swift.Decoder) throws {
            step = commandStep(try decoder.container(keyedBy: Field.self))
        }
    }

    private static func commandStep(_ payload: Fields) -> AgentStep {
        let parsed = (try? payload.decode([CommandAction].self, forKey: .parsedCommand))
            ?? (try? payload.decode([CommandAction].self, forKey: .commandActions)) ?? []
        let types = parsed.compactMap(\.type)
        if !types.isEmpty, types.allSatisfy({ $0 == "read" }) { return .readingFiles }
        if !types.isEmpty, types.allSatisfy({ ["read", "search", "listFiles", "list_files"].contains($0) }) {
            return .searchingCode
        }
        let command = (try? payload.decode([String].self, forKey: .command))?.joined(separator: " ")
            ?? (try? payload.decode(String.self, forKey: .command)) ?? ""
        return commandStep(command)
    }

    private static func commandStep(_ command: String) -> AgentStep {
        let words = command.prefix(16_384).lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "'" || $0 == "\"" })
        let program = words.drop(while: {
            ["env", "command", "bash", "zsh", "sh", "/bin/bash", "/bin/zsh", "/bin/sh",
             "-c", "-lc", "-l", "uv", "npx", "pnpm", "run", "python", "python3", "-m"].contains($0)
        })
        guard let first = program.first else { return .runningCommand }
        let tool = first.split(separator: "/").last ?? first
        let argument = program.dropFirst().first
        if ["pytest", "rspec", "vitest", "jest"].contains(tool)
            || (["swift", "npm", "cargo", "go", "flutter"].contains(tool) && argument == "test")
            || (tool == "xcodebuild" && program.dropFirst().contains("test")) {
            return .runningTests
        }
        if ["rg", "grep", "find", "ls", "fd"].contains(tool) { return .searchingCode }
        if ["cat", "head", "tail", "less", "nl"].contains(tool),
           !words.contains(where: { $0.contains(">") || $0.contains("|") }) { return .readingFiles }
        if tool == "git", ["diff", "show", "log", "status"].contains(argument ?? "") { return .reviewingChanges }
        if (["swift", "npm", "cargo", "go", "flutter"].contains(tool) && argument == "build")
            || (tool == "xcodebuild" && program.dropFirst().contains("build")) { return .runningBuild }
        return .runningCommand
    }

    private static func finished(_ activity: AgentActivity) -> AgentActivity? {
        switch activity {
        case .editing: .edited
        case .searching: .searched
        case .testing: .tested
        default: nil
        }
    }

    private static func taskTitle(_ prompt: String) -> String? {
        for line in prompt.prefix(2_048).split(whereSeparator: \.isNewline).prefix(12) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("```") || text.hasPrefix("~~~") { break }
            guard !text.hasPrefix("#"), isSafeTitleText(text) else { continue }
            let statements = text.replacingOccurrences(of: #"另外|此外|不过|但是|\.(?=\s|$)"#, with: "，", options: .regularExpression)
            for statement in statements.split(whereSeparator: { "。！？!?；;，,".contains($0) }) {
                let candidate = statement.trimmingCharacters(in: .whitespaces)
                guard let action = candidate.range(
                    of: #"(?i)(?:修复|修正|修改|改成|改为|实现|新增|添加|加一个|加个|加上|加入|优化|调整|更新|重构|检查|排查|处理|显示|隐藏|移除|删除|支持|同步|接入|恢复|整理|补充|切换|启用|关闭|実装|追加|変更|改善|調整|対応|確認|表示|削除|同期|復元|作成|\b(?:fix|add|implement|update|change|remove|review|check|investigate|improve|show|hide|restore|rename|support|create|sync|enable|disable|refactor)\b)"#,
                    options: .regularExpression
                ) else { continue }
                let keepsLeadingObject = candidate.range(of: #"^(?:请)?[把将让给]|[ぁ-ゖァ-ヺ]"#, options: .regularExpression) != nil
                guard keepsLeadingObject || action.upperBound != candidate.endIndex,
                      let title = safeTaskTitle(keepsLeadingObject ? candidate : String(candidate[action.lowerBound...])),
                      title.count > 2, !["修改一下", "修复一下", "处理一下", "检查一下"].contains(title) else { continue }
                return title
            }
        }
        return nil
    }

    private static func safeTaskTitle(_ raw: String) -> String? {
        guard isSafeTitleText(raw) else { return nil }
        return displayText(raw.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)), maxBytes: 96)
    }

    private static func isSafeTitleText(_ raw: String) -> Bool {
        raw.range(
            of: #"(?i)(?:[/\\<>{}]|[\w.+-]+@[\w.-]+\.[a-z]{2,}|密钥|令牌|口令|密码|凭据|パスワード|秘密鍵|\b(?:api[ _-]*keys?|private[ _-]*keys?|passwords?|passwd|passphrases?|tokens?|secrets?|bearer|credentials?|authorization|pwd)\b|\b(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-)|\b[a-z0-9_+=-]{24,}\b)"#,
            options: .regularExpression
        ) == nil
    }

    static func displayText(_ raw: String, maxBytes: Int) -> String? {
        let parts = raw.split { $0.isWhitespace || $0.isNewline || $0.isASCII && $0.asciiValue == 0 }
        var output = ""
        var length = 0
        for character in parts.joined(separator: " ") {
            guard character.unicodeScalars.allSatisfy({
                !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format
            }) else { continue }
            let bytes = String(character).utf8.count
            guard length + bytes <= maxBytes else { break }
            output.append(character)
            length += bytes
        }
        return output.isEmpty ? nil : output
    }
}
