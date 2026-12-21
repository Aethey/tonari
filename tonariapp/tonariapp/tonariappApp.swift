//
//  tonariappApp.swift
//  tonariapp
//
//

import Foundation
import SwiftUI
import UIKit

@main
struct TonariApp: App {
    @UIApplicationDelegateAdaptor(RoomSceneConfiguration.self) private var sceneConfiguration
    @State private var connection = ConnectionModel()
    @AppStorage("tonari.language") private var language = AppLanguage.system
    @State private var systemLanguages = Locale.preferredLanguages
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            let strings = AppStrings(selection: language, preferredLanguages: systemLanguages)
            ContentView(model: connection, language: $language)
                .environment(\.appStrings, strings)
                .environment(\.locale, strings.locale)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            UIApplication.shared.isIdleTimerDisabled = phase == .active
            if phase == .active { systemLanguages = Locale.preferredLanguages }
        }
    }
}
