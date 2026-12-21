import Foundation
import SwiftUI

nonisolated enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case simplifiedChinese = "zh-Hans"
    case english = "en"
    case japanese = "ja"

    var id: Self { self }

    var nativeName: String? {
        switch self {
        case .system: nil
        case .simplifiedChinese: "简体中文"
        case .english: "English"
        case .japanese: "日本語"
        }
    }

    static let supportedIdentifiers = ["en", "zh-Hans", "ja"]
}

nonisolated struct AppStrings: Sendable {
    let language: AppLanguage
    let locale: Locale
    private let bundle: Bundle

    init(selection: AppLanguage, preferredLanguages: [String] = Locale.preferredLanguages) {
        if selection == .system {
            let preferred = Bundle.preferredLocalizations(
                from: AppLanguage.supportedIdentifiers, forPreferences: preferredLanguages
            ).first ?? "en"
            language = AppLanguage(rawValue: preferred) ?? .english
            bundle = Self.languageBundle(preferred) ?? .main
            locale = .autoupdatingCurrent
        } else {
            language = selection
            bundle = Self.languageBundle(selection.rawValue) ?? .main
            locale = Locale(identifier: selection.rawValue)
        }
    }

    func text(_ key: String, _ arguments: String...) -> String {
        let localized = bundle.localizedString(forKey: key, value: nil, table: "Localizable")
        let format = localized == key
            ? Self.englishBundle.localizedString(forKey: key, value: nil, table: "Localizable")
            : localized
        guard !arguments.isEmpty else { return format }
        return String(format: format, locale: locale, arguments: arguments.map { $0 as CVarArg })
    }

    func number(_ value: Int) -> String {
        value.formatted(.number.locale(locale))
    }

    func activity(_ value: String?) -> String? {
        guard let value else { return nil }
        return Self.activityKeys[value].map { text($0) } ?? value
    }

    private static func languageBundle(_ identifier: String) -> Bundle? {
        guard let url = Bundle.main.url(forResource: identifier, withExtension: "lproj") else { return nil }
        return Bundle(url: url)
    }

    private static let englishBundle = languageBundle("en") ?? Bundle.main

    // The Companion sends fixed activity summaries. Task and project names come from the user's data.
    private static let activityKeys = [
        "已收到消息，准备处理": "task.phase.received",
        "Codex 正在处理任务": "activity.working",
        "Codex 报告正在分析": "agent.thinking",
        "正在调用工具": "task.phase.tool",
        "正在编辑文件": "activity.editing",
        "已执行文件编辑": "activity.edited",
        "正在检索": "agent.searching",
        "已执行检索": "activity.searched",
        "正在执行测试命令": "activity.testing",
        "已执行测试命令": "activity.tested",
        "正在审查": "task.phase.review",
        "等待本机用户操作": "activity.awaitingMac",
        "任务已取消": "activity.cancelled",
        "本轮任务已完成": "agent.completed",
        "Codex 报告任务异常": "agent.error"
    ]
}

private nonisolated struct AppStringsKey: EnvironmentKey {
    static let defaultValue = AppStrings(selection: .system)
}

extension EnvironmentValues {
    var appStrings: AppStrings {
        get { self[AppStringsKey.self] }
        set { self[AppStringsKey.self] = newValue }
    }
}
