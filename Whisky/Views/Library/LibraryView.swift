//
//  LibraryView.swift
//  Whisky
//
//  This file is part of Whisky.
//
//  Whisky is free software: you can redistribute it and/or modify it under the terms
//  of the GNU General Public License as published by the Free Software Foundation,
//  either version 3 of the License, or (at your option) any later version.
//
//  Whisky is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
//  without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
//  See the GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along with Whisky.
//  If not, see https://www.gnu.org/licenses/.
//

import AppKit
import SwiftUI
import WhiskyKit

/// Everything worth launching, across every bottle, most recently played first.
///
/// This is the home screen because it is the thing people open Whisky to do. A
/// bottle is a Wine prefix, which is an implementation detail of running a
/// Windows program on a Mac, and it only earns space on screen once there is
/// more than one of them.
///
/// Managed Wine entries and installed native launchers share the same grid.
struct LibraryView: View {
    @EnvironmentObject var bottleVM: BottleVM
    @Binding var selectedBottle: URL?
    /// Toggled by the toolbar's refresh button. Folded into the reload trigger
    /// because the bottle list is unchanged by a refresh, so watching only that
    /// left the button spinning without rebuilding anything.
    @Binding var refresh: Bool
    var showDiscover: () -> Void

    @AppStorage("librarySort") private var sort: LibrarySort = .recent

    @StateObject private var model = LibraryModel()
    @State private var search: String = ""
    @AppStorage("champagne.pendingSteamAppIDs") private var pendingSteamAppIDsText = ""
    @AppStorage("champagne.pendingSteamAppID") private var legacyPendingSteamAppID = 0

    private var bottles: [Bottle] { bottleVM.bottles.filter(\.isAvailable) }

    private var sortOptions: [LibrarySort] {
        LibrarySort.allCases.filter { !WhiskyApp.usesAppOnlyExperience || $0 != .bottle }
    }

    private var visible: [LibraryRow] {
        guard !search.isEmpty else { return model.rows }
        return model.rows.filter { $0.item.name.localizedCaseInsensitiveContains(search) }
    }

    /// Every input that changes what the grid should contain. Pins live in
    /// bottle settings, so a program pinned in the bottle screen shows up here
    /// without a relaunch.
    private var reloadTrigger: String {
        let pins = bottles.flatMap { $0.settings.pins.map(\.name) }
        return (bottles.map(\.url.path) + pins + ["\(refresh)"]).joined(separator: "\u{1F}")
    }

    var body: some View {
        VStack(spacing: 0) {
            if let activity = bottleVM.gameInstallActivity {
                installActivityCard(activity)
            }
            Group {
                if model.rows.isEmpty {
                    emptyState
                } else {
                    grid
                }
            }
        }
        .navigationTitle("library.title")
        .searchable(text: $search, prompt: Text("library.search"))
        .toolbar { sortMenu }
        .toast($model.toast)
        .task(id: reloadTrigger) {
            while !Task.isCancelled {
                await model.reload(bottles: bottles)
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch {
                    break
                }
            }
        }
        .task(id: bottleVM.gameInstallActivity?.id) {
            await watchSteamInstallation()
        }
        .onChange(of: sort, initial: true) {
            let effectiveSort = WhiskyApp.usesAppOnlyExperience && sort == .bottle ? .recent : sort
            model.sort = effectiveSort
            if sort != effectiveSort { sort = effectiveSort }
        }
        .onDisappear {
            model.stopTracking()
        }
        .alert(
            "library.launch.failed",
            isPresented: Binding(
                get: { model.launchError != nil },
                set: { if !$0 { model.launchError = nil } }
            )
        ) {
            Button("button.ok") { model.launchError = nil }
        } message: {
            Text(model.launchError ?? "")
        }
    }

    private var sortMenu: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Picker("library.sort", selection: $sort) {
                    ForEach(sortOptions) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("library.sort", systemImage: "arrow.up.arrow.down")
            }
            .accessibilityIdentifier("library.sort")
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(
                // 180 rather than 220 so two columns fit at the window's own
                // minimum width, where the sidebar leaves about 330pt: one
                // column of landscape cards is a list with wasted space.
                columns: [GridItem(.adaptive(minimum: 180, maximum: 320), spacing: 14)],
                spacing: 14
            ) {
                ForEach(visible) { row in
                    LibraryCard(
                        item: row.item,
                        bottleName: WhiskyApp.usesAppOnlyExperience ? nil : row.bottleName,
                        lastPlayed: row.lastPlayed,
                        state: model.state(for: row.item),
                        launch: { model.launch(row, bottles: bottles) }
                    )
                    .contextMenu { menu(for: row) }
                }
            }
            .padding(18)
        }
    }

    private func installActivityCard(_ activity: GameInstallActivity) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: installActivitySymbol(for: activity.phase))
                    .font(.title3)
                    .foregroundStyle(installActivityColor(for: activity.phase))
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 4) {
                    Text(activity.title)
                        .font(.headline)
                    Text(activity.message)
                        .font(.subheadline)
                        .foregroundStyle(activity.phase == .failed ? .red : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                if activity.phase == .failed {
                    Button("Dismiss") { bottleVM.gameInstallActivity = nil }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Dismiss installation status")
                }
            }

            if activity.phase != .failed {
                if let progress = activity.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                    Text("\(Int(progress * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ChampagneTheme.cardSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(ChampagneTheme.separator, lineWidth: 1)
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .accessibilityElement(children: .contain)
    }

    private func installActivitySymbol(for phase: GameInstallActivity.Phase) -> String {
        switch phase {
        case .complete: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .downloading, .preparing, .installing, .waitingForSteam: "arrow.down.circle.fill"
        }
    }

    private func installActivityColor(for phase: GameInstallActivity.Phase) -> Color {
        switch phase {
        case .complete: .green
        case .failed: .red
        case .downloading, .preparing, .installing, .waitingForSteam: ChampagneTheme.accent
        }
    }

    @MainActor
    private func watchSteamInstallation() async {
        guard let activity = bottleVM.gameInstallActivity, let appID = activity.steamAppID else { return }

        while !Task.isCancelled {
            guard let currentActivity = bottleVM.gameInstallActivity,
                  currentActivity.id == activity.id else { return }
            guard currentActivity.phase == .waitingForSteam || currentActivity.phase == .downloading else {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                continue
            }

            if let bottleURL = bottleVM.managedSteamBottleURL {
                let progress = await Task.detached(priority: .utility) {
                    SteamLibrary.installProgress(appID: appID, bottleURL: bottleURL)
                }.value
                guard !Task.isCancelled, bottleVM.gameInstallActivity?.id == activity.id else { return }

                if progress?.installed == true {
                    pendingSteamAppIDsText = SteamInstallRequests.removing(appID, from: pendingSteamAppIDsText)
                    if legacyPendingSteamAppID == appID { legacyPendingSteamAppID = 0 }
                    bottleVM.gameInstallActivity = GameInstallActivity(
                        id: activity.id,
                        title: activity.title,
                        message: "Installed \(activity.title).",
                        phase: .complete,
                        progress: 1,
                        steamAppID: appID
                    )
                    await model.reload(bottles: bottles)
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    if bottleVM.gameInstallActivity?.id == activity.id {
                        bottleVM.gameInstallActivity = nil
                    }
                    return
                }

                if let downloaded = progress?.downloadedBytes,
                   let total = progress?.totalBytes, total > 0 {
                    let updatedActivity = GameInstallActivity(
                        id: currentActivity.id,
                        title: currentActivity.title,
                        message: "Downloading \(currentActivity.title) in Steam…",
                        phase: .downloading,
                        progress: min(1, Double(downloaded) / Double(total)),
                        steamAppID: appID
                    )
                    if bottleVM.gameInstallActivity != updatedActivity {
                        bottleVM.gameInstallActivity = updatedActivity
                    }
                } else if currentActivity.phase != .downloading {
                    let updatedActivity = GameInstallActivity(
                        id: currentActivity.id,
                        title: currentActivity.title,
                        message: "Steam is open. Sign in and follow its install prompt for \(currentActivity.title).",
                        phase: .waitingForSteam,
                        progress: nil,
                        steamAppID: appID
                    )
                    if bottleVM.gameInstallActivity != updatedActivity {
                        bottleVM.gameInstallActivity = updatedActivity
                    }
                }
            }

            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }

    @ViewBuilder
    private func menu(for row: LibraryRow) -> some View {
        Button("button.run") { model.launch(row, bottles: bottles) }
        if model.state(for: row.item) == .running {
            Button("library.card.stop") { model.stop(row, bottles: bottles) }
        }
        if case let .program(url) = row.item.launch, let bottleURL = row.item.bottleURL {
            Divider()
            Button("button.showInFinder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            Button("library.card.unpin", role: .destructive) { unpin(url, in: bottleURL) }
        }
        if !WhiskyApp.usesAppOnlyExperience, let bottleURL = row.item.bottleURL {
            Divider()
            // Per-program settings live inside the bottle's own navigation stack,
            // which the library cannot push onto, so this is as close as the menu
            // gets without a deep link into it.
            Button("library.card.configure") {
                selectedBottle = bottleURL
            }
        }
    }

    private func unpin(_ url: URL, in bottleURL: URL) {
        guard let bottle = bottles.first(where: { $0.url == bottleURL }) else { return }
        bottle.settings.pins.removeAll { $0.url == url }
        if let program = bottle.programs.first(where: { $0.url == url }) {
            program.pinned = false
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("library.empty.title", systemImage: "square.grid.2x2")
        } description: {
            Text("Find a game in Discover and install it to see it here.")
        } actions: {
            Button("Browse games", action: showDiscover)
                .buttonStyle(.borderedProminent)
        }
    }
}
