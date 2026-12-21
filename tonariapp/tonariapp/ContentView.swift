//
//  ContentView.swift
//  tonariapp
//
//

import Combine
import Foundation
import SwiftUI
import UIKit

struct ContentView: View {
    let model: ConnectionModel
    @Binding var language: AppLanguage
    @AppStorage("tonari.showsCodexUsage") private var showsCodexUsage = true
    @State private var showsDevices = false
    @State private var rotationUnavailable = false
    @EnvironmentObject private var orientation: RoomOrientation
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appStrings) private var strings

    private var showsBoardDialog: Bool { model.openedTask != nil || model.showsDailyReport }
    private var presentsActivity: Bool { scenePhase == .active && !showsDevices && !showsBoardDialog }

    var body: some View {
        GeometryReader { window in
            let layout = RoomLayout(size: window.size, safeArea: window.safeAreaInsets)
            RoomScene(
                layout: layout, agent: model.agent, character: model.character, crossing: model.crossing,
                weather: model.weather.report,
                isPaused: !presentsActivity, connectionTitle: strings.text(model.statusKey),
                openTask: model.openTaskDetail, dailySummary: model.dailyReport.summary,
                openDailyReport: model.openDailyReport
            )
            .frame(width: window.size.width, height: window.size.height)
            .overlay(alignment: .bottomLeading) {
                if showsCodexUsage, let usage = model.agent.snapshot?.codexUsage {
                    CodexUsageLantern(usage: usage, isLive: model.agent.isLive)
                        .padding(.leading, 10)
                        .padding(.bottom, 8)
                }
            }
            .overlay(alignment: .bottomTrailing) { controls(isLandscape: layout.isLandscape) }
            .accessibilityHidden(showsBoardDialog)
            .overlay {
                if model.showsDailyReport {
                    DailyReportDialog(
                        report: model.dailyReport, isLive: model.agent.isLive,
                        access: model.agent.snapshot?.dailyAccess,
                        loadMore: model.loadMoreDailyTasks, dismiss: model.closeDailyReport
                    )
                } else if let selected = model.openedTask {
                    let tasks = model.agent.snapshot?.blackboardTasks ?? []
                    let boardTask = model.agent.snapshot?.blackboardTask(id: selected.id)
                    let detail = model.taskDetail.flatMap { detail -> TaskDetail? in
                        if let boardTask, boardTask.failure != detail.task.failure { return nil }
                        return detail
                    }
                    let fallback = model.agent.isLive
                        ? BlackboardTask(
                            id: selected.id, phaseCode: selected.phaseCode, title: nil,
                            project: nil, activity: nil, startedAt: nil, isSubagent: selected.isSubagent,
                            failureCode: selected.failureCode
                        )
                        : selected
                    let task = detail?.task ?? boardTask ?? fallback
                    let parent = tasks.first { $0.id == task.parentID }
                    TaskDetailDialog(
                        task: task, detail: detail, parentTitle: parent?.displayTitle(using: strings),
                        isLive: model.agent.isLive, isOnBoard: boardTask != nil, dismiss: model.closeTaskDetail
                    )
                }
            }
            .onChange(of: layout.isLandscape) { _, _ in rotationUnavailable = false }
        }
        .statusBarHidden(!showsDevices)
        .persistentSystemOverlays(showsDevices ? .visible : .hidden)
        .sheet(isPresented: $showsDevices, onDismiss: model.didCloseDevicePicker) {
            DevicePicker(model: model, showsCodexUsage: $showsCodexUsage, language: $language)
        }
        .onChange(of: presentsActivity && !model.crossing.onMac, initial: true) { _, visible in
            model.character.setVisible(visible)
        }
        .task { model.character.restoreProfile() }
        .onReceive(Publishers.Merge(
            NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification),
            NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
        ).receive(on: RunLoop.main)) { _ in
            model.refreshDailyCalendar()
            model.weather.timeChanged()
        }
        .task(id: rotationUnavailable) {
            guard rotationUnavailable else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            rotationUnavailable = false
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active:
                model.setForeground(true)
                if showsDevices, model.pairedDevice == nil, model.phase == .offline { model.scan() }
            case .background:
                model.setForeground(false)
            default:
                break
            }
        }
    }

    private func controls(isLandscape: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            if rotationUnavailable {
                Text(strings.text("room.rotationUnavailable"))
                    .font(.caption)
                    .foregroundStyle(RoomDrawing.cream)
                    .padding(8)
                    .background(RoomDrawing.ink, in: RoundedRectangle(cornerRadius: 7))
            }

            HStack(spacing: 3) {
                Button {
                    showsDevices = true
                    if model.pairedDevice == nil, model.phase == .offline { model.scan() }
                } label: {
                    controlIcon("gearshape")
                }
                .accessibilityLabel(Text(strings.text("settings.title")))
                .accessibilityHint(Text(strings.text(model.statusKey)))

                Button {
                    orientation.switchLayout(fromLandscape: isLandscape) { rotationUnavailable = true }
                } label: {
                    controlIcon("rotate.right")
                }
                .accessibilityLabel(Text(strings.text(isLandscape ? "room.rotatePortrait" : "room.rotateLandscape")))
            }
            .buttonStyle(.plain)
        }
        .padding(.trailing, 10)
        .padding(.bottom, 8)
    }

    private func controlIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(RoomDrawing.cream.opacity(0.90))
            .frame(width: 29, height: 29)
            .background(.black.opacity(0.27), in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}
