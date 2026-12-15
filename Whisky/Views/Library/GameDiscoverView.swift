//
//  GameDiscoverView.swift
//  Whisky
//
//  This file is part of Whisky.
//
//  Whisky is free software: you can redistribute it and/or modify it under the terms
//  of the GNU General Public License as published by the Free Software Foundation,
//  either version 3 of the License, or (at your option) any later version.
//
//  Whisky is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
//  without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
//  PURPOSE. See the GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along with Whisky.
//  If not, see https://www.gnu.org/licenses/.
//

import AppKit
import SwiftUI
import WhiskyKit

/// Curated game discovery, led by Champagne's current priority test targets.
/// Each install route owns its own sign-in and access checks; WarZag is a
/// separate native route for Warframe.
struct GameDiscoverView: View {
    @Environment(\.openURL) private var openURL
    @EnvironmentObject private var bottleVM: BottleVM
    var showLibrary: () -> Void
    var presentPublisherInstaller: (PublisherInstallerPrompt) -> Void
    @State private var searchText = ""
    @State private var installing = false
    @State private var publisherInstallStatus: String?
    @State private var publisherInstallFailed = false
    @AppStorage("champagne.pendingSteamAppID") private var legacyPendingAppID = 0
    @AppStorage("champagne.pendingSteamAppIDs") private var pendingIDsText = ""
    @State private var installProgress: [Int: SteamLibrary.InstallProgress] = [:]
    @State private var installedSteamIDs: Set<Int> = []
    @State private var installedYaaglApps = YaaglIntegration.installedAppURLs

    private var pendingAppIDs: [Int] {
        SteamInstallRequests.decode(pendingIDsText)
    }

    private var hasActiveGameInstall: Bool {
        guard let phase = bottleVM.gameInstallActivity?.phase else { return false }
        return phase != .complete && phase != .failed
    }

    private func rememberPending(_ appID: Int) {
        pendingIDsText = SteamInstallRequests.adding(appID, to: pendingIDsText)
    }

    private static let catalog: [GameCatalogEntry] = {
        let specialLauncherGames = GameCatalogSeed.specialLauncherTargets
        let priorityGames = GameCatalogSeed.priorityTargets
        let featuredGames = specialLauncherGames + priorityGames
        let priorityIDs = Set(featuredGames.map(\.id))
        let excludedIDs = priorityIDs.union(GameCatalogSeed.steamFirstTargets.map(\.id)).union(["cyberpunk-2077"])
        var games = GameCatalogSeed.compatibleSteamGames(from: GameDBLoader.loadDefaults())
            .filter { !excludedIDs.contains($0.id) }
        games.append(GameCatalogSeed.publisherInstallSmokeTest)
        games.append(contentsOf: GameCatalogSeed.steamFirstTargets)
        let supplementalGames = games.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
        return featuredGames + supplementalGames
    }()

    private var visibleGames: [GameCatalogEntry] {
        guard !searchText.isEmpty else { return Self.catalog }
        return Self.catalog.filter { game in
            game.title.localizedCaseInsensitiveContains(searchText)
                || (game.subtitle?.localizedCaseInsensitiveContains(searchText) ?? false)
                || game.aliases.contains { $0.localizedCaseInsensitiveContains(searchText) }
        }
    }

    var body: some View {
        let games = visibleGames
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header

                if games.isEmpty {
                    ContentUnavailableView(
                        "discover.empty.title",
                        systemImage: "magnifyingglass",
                        description: Text("discover.empty.description")
                    )
                    .frame(maxWidth: .infinity, minHeight: 260)
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 230, maximum: 360), spacing: 16)],
                        spacing: 16
                    ) {
                        ForEach(games) { game in
                            gameCard(game)
                        }
                    }
                }
            }
            .padding(24)
        }
        .navigationTitle("discover.title")
        .searchable(text: $searchText, prompt: Text("discover.search"))
        .accessibilityIdentifier("gameDiscoverView")
        .task(id: bottleVM.bottles.filter(\.isAvailable).map(\.url)) {
            let urls = bottleVM.bottles.filter(\.isAvailable).map(\.url)
            while !Task.isCancelled {
                let installed = await Task.detached(priority: .utility) {
                    Set(urls.flatMap { SteamLibrary.enumerate(bottleURL: $0).map(\.appId) })
                }.value
                guard !Task.isCancelled else { return }
                if installedSteamIDs != installed { installedSteamIDs = installed }
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
        .onAppear {
            if legacyPendingAppID > 0 {
                rememberPending(legacyPendingAppID)
                legacyPendingAppID = 0
            }
        }
        .task(id: pendingIDsText) {
            let ids = pendingAppIDs
            installProgress = [:]
            while !ids.isEmpty && !Task.isCancelled {
                if let url = bottleVM.steamInstallBottleURL {
                    let progress = await Task.detached(priority: .utility) {
                        Dictionary(uniqueKeysWithValues: ids.compactMap { id in
                            SteamLibrary.installProgress(appID: id, bottleURL: url).map { (id, $0) }
                        })
                    }.value
                    guard !Task.isCancelled, pendingAppIDs == ids else { return }
                    if installProgress != progress { installProgress = progress }
                    if ids.allSatisfy({ progress[$0]?.installed == true }) && bottleVM.steamSetupToken == nil {
                        bottleVM.steamSetupStatus = nil
                    }
                } else {
                    if !installProgress.isEmpty { installProgress = [:] }
                }
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
            }
        }
        .alert("Steam setup", isPresented: Binding(
            get: { bottleVM.steamSetupError != nil },
            set: {
                if !$0 { bottleVM.steamSetupError = nil }
            }
        )) {
            Button("OK", role: .cancel) {
                bottleVM.steamSetupError = nil
            }
        } message: {
            Text(bottleVM.steamSetupError ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            let installed = YaaglIntegration.installedAppURLs
            if installedYaaglApps != installed { installedYaaglApps = installed }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("discover.hero.title")
                .font(.largeTitle.bold())
            Text("discover.hero.subtitle")
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let status = bottleVM.steamSetupStatus {
                HStack {
                    if bottleVM.steamSetupToken != nil {
                        ProgressView().controlSize(.small)
                    }
                    Text(status).foregroundStyle(.secondary)
                }
            }
            if let publisherInstallStatus {
                HStack(alignment: .top, spacing: 8) {
                    if installing {
                        ProgressView().controlSize(.small)
                    } else if publisherInstallFailed {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                    Text(publisherInstallStatus)
                        .foregroundStyle(publisherInstallFailed ? .red : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(pendingAppIDs, id: \.self) { appID in
                let title = Self.catalog.first { game in
                    game.installSources.contains(.steam(appID: appID))
                }?.title ?? String(appID)
                if let progress = installProgress[appID],
                   let downloaded = progress.downloadedBytes,
                   let total = progress.totalBytes, total > 0, downloaded < total {
                    VStack(alignment: .leading) {
                        Text("\(title): Steam download")
                        ProgressView(value: Double(downloaded), total: Double(total))
                        Text("\(ByteCountFormatter.string(fromByteCount: Int64(clamping: downloaded), countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: Int64(clamping: total), countStyle: .file))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if let progress = installProgress[appID], progress.installed {
                    Text("\(title) is installed. Find it in your library.")
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(title): Waiting for Steam to start the download.")
                        .foregroundStyle(.secondary)
                }
                Button("Dismiss status") {
                    pendingIDsText = SteamInstallRequests.removing(appID, from: pendingIDsText)
                }
                .buttonStyle(.link)
                .help("This hides the status without removing downloaded game files.")
            }
        }
        .frame(maxWidth: 760, alignment: .leading)
        .padding(.vertical, 6)
    }

    private func gameCard(_ game: GameCatalogEntry) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                gameArtwork(for: game)

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 8) {
                    if let rating = game.compatibilityRating {
                        Label(rating.displayName, systemImage: rating.systemImage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Label("discover.notTested", systemImage: "questionmark.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    GameNotesButton(notes: notes(for: game))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(game.title)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if let subtitle = game.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)

            if game.installSources.count > 1 {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(game.installSources.enumerated()), id: \.offset) { item in
                        installButton(for: item.element, title: game.title)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ForEach(Array(game.installSources.enumerated()), id: \.offset) { item in
                        installButton(for: item.element, title: game.title)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 190, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(ChampagneTheme.cardSurface)
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [.white.opacity(0.035), .clear],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(ChampagneTheme.separator, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
    }

    private func gameArtwork(for game: GameCatalogEntry) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Group {
            if let url = steamArtworkURL(for: game) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    gameArtworkFallback(for: game)
                }
            } else {
                gameArtworkFallback(for: game)
            }
        }
        .frame(width: 54, height: 54)
        .clipShape(shape)
        .overlay { shape.strokeBorder(ChampagneTheme.accent.opacity(0.3), lineWidth: 1) }
        .accessibilityHidden(true)
    }

    private func steamArtworkURL(for game: GameCatalogEntry) -> URL? {
        guard let appID = game.installSources.compactMap({ source -> Int? in
            guard case let .steam(appID) = source else { return nil }
            return appID
        }).first else { return nil }
        if game.id == "ananta" {
            // Steam uses a content-hashed path for ANANTA's current header art.
            return URL(string: "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/4814120/72a93e44443ca5a6178cad227d4889de6d84c160/header.jpg?t=1796826326")
        }
        return URL(string: "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/\(appID)/header.jpg")
    }

    private func gameArtworkFallback(for game: GameCatalogEntry) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(ChampagneTheme.accent.opacity(0.16))
            Image(systemName: fallbackSymbol(for: game))
                .font(.title2)
                .foregroundStyle(ChampagneTheme.accent)
        }
    }

    private func fallbackSymbol(for game: GameCatalogEntry) -> String {
        switch game.id {
        case "ananta": "building.2.fill"
        case "silver-palace": "sparkles"
        case "genshin-impact": "sparkles"
        case "honkai-star-rail": "star.fill"
        case "honkai-impact-3rd": "sparkles"
        case "zenless-zone-zero": "bolt.fill"
        case "petit-planet": "globe.americas.fill"
        case "supertux": "snowflake"
        default: "gamecontroller.fill"
        }
    }

    private func notes(for game: GameCatalogEntry) -> String {
        var notes: [String] = []
        if let issue = game.compatibilityIssue?.trimmingCharacters(in: .whitespacesAndNewlines), !issue.isEmpty {
            notes.append(issue)
        }
        if game.installSources.contains(.warZag) {
            notes.append(String(localized: "discover.warZag.note"))
        }
        return notes.isEmpty ? String(localized: "discover.noNotes") : notes.joined(separator: "\n\n")
    }

    @ViewBuilder
    private func installButton(for source: GameInstallSource, title: String) -> some View {
        switch source {
        case let .steam(appID):
            if installedSteamIDs.contains(appID) || installProgress[appID]?.installed == true {
                Button(action: showLibrary) {
                    Label("Open library", systemImage: "square.grid.2x2")
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    Task { await installSteamGame(appID, title: title) }
                } label: {
                    Label("discover.installViaSteam", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(bottleVM.steamSetupToken != nil || hasActiveGameInstall)
            }
        case let .publisherDownloadPage(url):
            Button {
                let activityID = UUID()
                updateLibraryInstall(
                    id: activityID,
                    title: title,
                    message: "Choose the official installer in the publisher window…",
                    phase: .waitingForDownload
                )
                presentPublisherInstaller(PublisherInstallerPrompt(
                    title: title,
                    pageURL: url,
                    activityID: activityID,
                    startInstall: { installerURL in
                        startPublisherInstaller(installerURL, title: title, activityID: activityID)
                    }
                ))
                showLibrary()
            } label: {
                Label("discover.installFromPublisher", systemImage: "arrow.down.circle")
            }
            .buttonStyle(.borderedProminent)
            .disabled(installing || bottleVM.steamSetupToken != nil || hasActiveGameInstall)
        case let .publisherDirectInstaller(url):
            Button {
                startDirectPublisherInstallerDownload(url, title: title)
            } label: {
                Label("discover.installFromPublisher", systemImage: "arrow.down.circle")
            }
            .buttonStyle(.borderedProminent)
            .disabled(installing || bottleVM.steamSetupToken != nil || hasActiveGameInstall)
        case .comingSoon:
            Button {} label: {
                Label("discover.comingSoon", systemImage: "clock")
            }
            .buttonStyle(.bordered)
            .disabled(true)
        case let .yaagl(game):
            if let appURL = installedYaaglApps[game] {
                Button {
                    if !NSWorkspace.shared.open(appURL) {
                        publisherInstallFailed = true
                        publisherInstallStatus = "Champagne couldn’t open YAAGL for \(game.title)."
                    }
                } label: {
                    Label("Open in YAAGL", systemImage: "play.fill")
                }
                .buttonStyle(.bordered)
            } else {
                Button {
                    startYaaglInstallation(game)
                } label: {
                    Label("Install YAAGL", systemImage: "arrow.down.app")
                }
                .buttonStyle(.borderedProminent)
                .disabled(installing || bottleVM.steamSetupToken != nil || hasActiveGameInstall)
            }
        case .warZag:
            Button {
                if let appURL = WarZagIntegration.installedAppURL {
                    if !NSWorkspace.shared.open(appURL) {
                        publisherInstallFailed = true
                        publisherInstallStatus = "WarZag is installed, but macOS didn’t open it. Check System Settings → Privacy & Security for its first-launch approval."
                    }
                } else {
                    startWarZagInstallation(title: title)
                }
            } label: {
                Label(
                    WarZagIntegration.installedAppURL == nil
                        ? "discover.warZag.action.get" : "discover.warZag.action.open",
                    systemImage: WarZagIntegration.installedAppURL == nil ? "arrow.down.app" : "play.fill"
                )
            }
            .buttonStyle(.borderedProminent)
            .disabled(installing || bottleVM.steamSetupToken != nil || hasActiveGameInstall)
        }
    }

    @MainActor
    private func updateLibraryInstall(
        id: UUID,
        title: String,
        message: String,
        phase: GameInstallActivity.Phase,
        progress: Double? = nil,
        steamAppID: Int? = nil,
        libraryEntry: LibraryEntry? = nil
    ) {
        bottleVM.gameInstallActivity = GameInstallActivity(
            id: id,
            title: title,
            message: message,
            phase: phase,
            progress: progress,
            steamAppID: steamAppID,
            libraryEntry: libraryEntry
        )
    }

    @MainActor
    private func completeLibraryInstall(id: UUID, title: String, entry: LibraryEntry) {
        updateLibraryInstall(
            id: id,
            title: title,
            message: "Ready to play.",
            phase: .complete,
            progress: 1,
            libraryEntry: entry
        )
    }

    @MainActor
    private func installSteamGame(_ appID: Int, title: String) async {
        guard !installing, bottleVM.steamSetupToken == nil, !hasActiveGameInstall else { return }
        let token = UUID()
        let activityID = UUID()
        installing = true
        bottleVM.latestSteamRequest = token
        bottleVM.steamSetupToken = token
        updateLibraryInstall(
            id: activityID,
            title: title,
            message: "Preparing to install \(title)…",
            phase: .preparing,
            steamAppID: appID
        )
        showLibrary()
        defer {
            if bottleVM.steamSetupToken == token {
                installing = false
                bottleVM.steamSetupToken = nil
            }
        }
        do {
            let bottle = try await managedSteamBottle()
            // This environment is dedicated to Steam. Apply the same launcher
            // profile used by the existing Steam orchestrator before either
            // the installer or the client starts.
            if bottle.settings.launcherMode == .auto && bottle.settings.detectedLauncher != .steam {
                LauncherFixes.apply(to: bottle, launcher: .steam)
            }
            let setupMarker = SteamSetupMarker()
            if setupMarker.needsSetup(clientExists: SteamLibrary.detectInstall(bottleURL: bottle.url) != nil) {
                // Persist before starting: the installer can create steam.exe
                // before it finishes, so its presence alone is not completion.
                setupMarker.begin()
                bottleVM.steamSetupStatus = "Downloading Steam…"
                updateLibraryInstall(
                    id: activityID,
                    title: title,
                    message: "Downloading Steam to prepare the game environment…",
                    phase: .preparing,
                    steamAppID: appID
                )
                let url = URL(string: "https://cdn.fastly.steamstatic.com/client/installer/SteamSetup.exe")!
                let (download, response) = try await URLSession.shared.download(from: url)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      http.url?.scheme?.lowercased() == "https",
                      http.url?.host?.lowercased() == "cdn.fastly.steamstatic.com" else {
                    throw NSError(domain: "ChampagneSteamSetup", code: 2, userInfo: [
                        NSLocalizedDescriptionKey: "Steam could not be downloaded. Check your connection and try again."
                    ])
                }
                let handle = try FileHandle(forReadingFrom: download)
                let signature = try handle.read(upToCount: 2)
                try handle.close()
                guard signature == Data([0x4d, 0x5a]) else {
                    throw NSError(domain: "ChampagneSteamSetup", code: 3, userInfo: [
                        NSLocalizedDescriptionKey: "The Steam download was not a Windows installer. Please try again."
                    ])
                }
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: directory) }
                let installer = directory.appendingPathComponent("SteamSetup.exe")
                try FileManager.default.moveItem(at: download, to: installer)
                bottleVM.steamSetupStatus = "Setting up Steam…"
                updateLibraryInstall(
                    id: activityID,
                    title: title,
                    message: "Installing Steam in Champagne’s game environment…",
                    phase: .installing,
                    steamAppID: appID
                )
                // SteamSetup is an NSIS installer. Its silent switch keeps
                // environment preparation inside the Install action instead
                // of opening a separate wizard for the user to complete.
                let result = try await Wine.runProgram(
                    at: installer, args: ["/S"], bottle: bottle, waitForExit: true
                )
                guard result.exitCode == 0, SteamLibrary.detectInstall(bottleURL: bottle.url) != nil else {
                    throw NSError(domain: "ChampagneSteamSetup", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "Steam setup did not complete. Please try again."
                    ])
                }
                setupMarker.complete()
            }
            guard let steamRoot = SteamLibrary.detectInstall(bottleURL: bottle.url) else {
                throw NSError(domain: "ChampagneSteamSetup", code: 4, userInfo: [
                    NSLocalizedDescriptionKey: "Steam could not be found. Please try setup again."
                ])
            }
            rememberPending(appID)
            let waitingMessage = "Waiting for Steam to start the download. Sign in or review its prompt if asked."
            bottleVM.steamSetupStatus = waitingMessage
            updateLibraryInstall(
                id: activityID,
                title: title,
                message: waitingMessage,
                phase: .waitingForSteam,
                steamAppID: appID
            )
            let steamExe = steamRoot.appending(path: "steam.exe")
            let priorLogon = SteamLibrary.latestSuccessfulLogon(steamRoot: steamRoot)
            let arguments = ["+app_install", String(appID)]
            _ = try await Wine.runProgram(
                at: steamExe, args: arguments, bottle: bottle
            )
            // A client that is already signed in can handle the request
            // immediately. Replay it after a fresh login if Steam did not
            // queue it, without asking the user to find the game in Steam.
            let deadline = ContinuousClock.now + .seconds(300)
            let bottleURL = bottle.url
            var sentAfterLogon = false
            while ContinuousClock.now < deadline {
                guard bottleVM.gameInstallActivity?.id == activityID else { return }
                let (progress, logon) = await Task.detached(priority: .utility) {
                    let progress = SteamLibrary.installProgress(appID: appID, bottleURL: bottleURL)
                    let logon = SteamLibrary.latestSuccessfulLogon(steamRoot: steamRoot)
                    return (progress, logon)
                }.value
                guard bottleVM.gameInstallActivity?.id == activityID else { return }
                if progress?.installed == true || (progress?.totalBytes ?? 0) > 0 {
                    bottleVM.steamSetupStatus = nil
                    return
                }
                if !sentAfterLogon, let logon, logon != priorLogon {
                    _ = try await Wine.runProgram(at: steamExe, args: arguments, bottle: bottle)
                    sentAfterLogon = true
                }
                try await Task.sleep(for: .seconds(2))
            }
            guard bottleVM.gameInstallActivity?.id == activityID else { return }
            bottleVM.steamSetupStatus = nil
            updateLibraryInstall(
                id: activityID,
                title: title,
                message: "Steam hasn’t started the download. Check for a prompt in Steam or retry from Discover.",
                phase: .failed,
                steamAppID: appID
            )
        } catch {
            // A later request may already be in progress after this launch
            // started. Do not overwrite its status with an older result.
            if bottleVM.latestSteamRequest == token {
                bottleVM.steamSetupStatus = nil
                bottleVM.steamSetupError = error.localizedDescription
                pendingIDsText = SteamInstallRequests.removing(appID, from: pendingIDsText)
                updateLibraryInstall(
                    id: activityID,
                    title: title,
                    message: "Couldn’t start the Steam install: \(error.localizedDescription)",
                    phase: .failed,
                    steamAppID: appID
                )
            }
        }
    }

    @MainActor
    private func managedSteamBottle() async throws -> Bottle {
        if bottleVM.bottles.isEmpty {
            bottleVM.loadBottles()
        }
        if let reserved = bottleVM.dedicatedSteamBottleURL,
           bottleVM.bottlesList.canDiscardUncreatedReservation(reserved) {
            bottleVM.rememberDedicatedSteamBottle(nil)
        }
        if let saved = bottleVM.steamInstallBottleURL {
            let savedPath = Self.canonicalBottlePath(saved)
            if let bottle = bottleVM.bottles.first(where: {
                $0.isAvailable && Self.canonicalBottlePath($0.url) == savedPath
            }) {
                return bottle
            }
            throw NSError(domain: "ChampagneSteamSetup", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "Your Steam environment could not be found. Restore or re-import it to continue."
            ])
        }
        let registered = bottleVM.bottles.filter { $0.isAvailable && $0.settings.name == "Champagne Steam" }
        if registered.count == 1, let bottle = registered.first {
            bottleVM.rememberDedicatedSteamBottle(bottle.url)
            return bottle
        }
        guard registered.isEmpty, let bottle = await bottleVM.createManagedBottle(
            bottleName: "Champagne Steam", winVersion: .win10,
            bottleURL: BottleData.defaultBottleDir, dedicatedToSteam: true
        ) else {
            throw NSError(domain: "ChampagneSteamSetup", code: 6, userInfo: [
                NSLocalizedDescriptionKey: "Champagne could not select a Steam environment."
            ])
        }
        return bottle
    }

    /// Reuses Champagne's managed publisher environment.
    @MainActor
    private func managedGameBottle(
        preparingStatus: String? = "Preparing your game environment…"
    ) async throws -> Bottle {
        if bottleVM.bottles.isEmpty {
            bottleVM.loadBottles()
        }

        var savedURL = bottleVM.managedSteamBottleURL
        if let saved = savedURL, bottleVM.bottlesList.canDiscardUncreatedReservation(saved) {
            // A restart may have happened before creation made the directory.
            // Only clear a reservation that has neither files nor a registry entry.
            bottleVM.forgetManagedSteamBottle()
            savedURL = nil
        }

        var bottle = savedURL.flatMap { saved in
            let savedPath = Self.canonicalBottlePath(saved)
            return bottleVM.bottles.first {
                Self.canonicalBottlePath($0.url) == savedPath && $0.isAvailable
            }
        }

        // Recover the single managed prefix if an older build persisted its URL
        // in a different form. Never guess when multiple Champagne Games bottles
        // are registered.
        if bottle == nil {
            let managedBottles = bottleVM.bottles.filter {
                $0.settings.name == "Champagne Games" && $0.isAvailable
            }
            if managedBottles.count == 1, let recoveredBottle = managedBottles.first {
                bottle = recoveredBottle
                bottleVM.rememberManagedSteamBottle(recoveredBottle.url)
            }
        }

        if savedURL != nil && bottle == nil {
            throw NSError(domain: "ChampagneGameInstall", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Your Champagne game environment could not be found. Restore or re-import it before installing another game."
            ])
        }
        if bottle == nil {
            bottleVM.steamSetupStatus = preparingStatus
            bottle = await bottleVM.createManagedBottle(
                bottleName: "Champagne Games", winVersion: .win10, bottleURL: BottleData.defaultBottleDir
            )
        }
        guard let bottle else {
            throw NSError(domain: "ChampagneGameInstall", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Champagne could not prepare its game environment. Please try again."
            ])
        }
        return bottle
    }

    private static func canonicalBottlePath(_ url: URL) -> String {
        let expandedPath = (url.path(percentEncoded: false) as NSString).expandingTildeInPath
        var path = URL(fileURLWithPath: expandedPath)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    @MainActor
    private func startPublisherInstaller(_ installerURL: URL, title: String, activityID: UUID) {
        guard !installing, bottleVM.steamSetupToken == nil,
              !hasActiveGameInstall || bottleVM.gameInstallActivity?.id == activityID else {
            publisherInstallFailed = true
            publisherInstallStatus = "Another game installation is already in progress. "
                + "Wait for it to finish, then try again."
            try? FileManager.default.removeItem(at: installerURL)
            return
        }
        installing = true
        publisherInstallFailed = false
        publisherInstallStatus = "Preparing \(title)… Follow the installer window to finish."
        updateLibraryInstall(
            id: activityID,
            title: title,
            message: "Preparing Champagne’s game environment…",
            phase: .preparing
        )
        showLibrary()

        Task {
            defer { installing = false }
            do {
                let entry = try await installPublisherInstaller(
                    installerURL, title: title, activityID: activityID
                )
                publisherInstallStatus = "Installed \(title)."
                completeLibraryInstall(id: activityID, title: title, entry: entry)
            } catch {
                publisherInstallFailed = true
                publisherInstallStatus = "Couldn’t install \(title): \(error.localizedDescription)"
                updateLibraryInstall(
                    id: activityID,
                    title: title,
                    message: publisherInstallStatus ?? "Couldn’t install \(title).",
                    phase: .failed
                )
            }
            try? FileManager.default.removeItem(at: installerURL)
        }
    }

    @MainActor
    private func startDirectPublisherInstallerDownload(_ downloadURL: URL, title: String) {
        guard !installing, bottleVM.steamSetupToken == nil, !hasActiveGameInstall else {
            publisherInstallFailed = true
            publisherInstallStatus = "Another game installation is already in progress. "
                + "Wait for it to finish, then try again."
            return
        }
        let activityID = UUID()
        installing = true
        publisherInstallFailed = false
        publisherInstallStatus = "Downloading the official \(title) launcher…"
        updateLibraryInstall(
            id: activityID,
            title: title,
            message: "Downloading the official \(title) installer…",
            phase: .downloading
        )
        showLibrary()

        Task {
            defer { installing = false }
            var installerURL: URL?
            let activityModel = bottleVM
            do {
                let downloadedInstaller = try await downloadDirectPublisherInstaller(
                    downloadURL,
                    title: title,
                    progress: { downloaded, total in
                        guard total > 0 else { return }
                        let fraction = min(1, Double(downloaded) / Double(total))
                        Task { @MainActor in
                            guard activityModel.gameInstallActivity?.id == activityID else { return }
                            let percent = Int(fraction * 100)
                            guard activityModel.gameInstallActivity?.progress.map({ Int($0 * 100) }) != percent else {
                                return
                            }
                            activityModel.gameInstallActivity = GameInstallActivity(
                                id: activityID,
                                title: title,
                                message: "Downloading the official \(title) installer…",
                                phase: .downloading,
                                progress: fraction,
                                steamAppID: nil
                            )
                        }
                    }
                )
                installerURL = downloadedInstaller
                publisherInstallStatus = "Preparing \(title)… Follow the installer window to finish."
                let entry = try await installPublisherInstaller(
                    downloadedInstaller, title: title, activityID: activityID
                )
                publisherInstallStatus = "Installed \(title)."
                completeLibraryInstall(id: activityID, title: title, entry: entry)
            } catch {
                publisherInstallFailed = true
                publisherInstallStatus = "Couldn’t install \(title): \(error.localizedDescription)"
                updateLibraryInstall(
                    id: activityID,
                    title: title,
                    message: publisherInstallStatus ?? "Couldn’t install \(title).",
                    phase: .failed
                )
            }
            if let installerURL {
                try? FileManager.default.removeItem(at: installerURL.deletingLastPathComponent())
            }
        }
    }

    @MainActor
    private func startYaaglInstallation(_ game: YaaglGame) {
        guard !installing, bottleVM.steamSetupToken == nil, !hasActiveGameInstall else { return }
        let activityID = UUID()
        installing = true
        publisherInstallFailed = false
        publisherInstallStatus = "Downloading YAAGL for \(game.title)…"
        updateLibraryInstall(
            id: activityID,
            title: game.title,
            message: "Downloading YAAGL…",
            phase: .downloading
        )
        showLibrary()

        Task {
            defer { installing = false }
            do {
                let appURL = try await YaaglIntegration.install(game)
                installedYaaglApps = YaaglIntegration.installedAppURLs
                publisherInstallStatus = "Installed YAAGL for \(game.title). Opening its sign-in and download window…"
                let entry = LibraryEntry(
                    id: "native:yaagl:\(game.rawValue)",
                    name: game.title,
                    iconURL: appURL,
                    bottleURL: nil,
                    source: .yaagl,
                    launch: .nativeApp(appURL)
                )
                guard NSWorkspace.shared.open(appURL) else {
                    publisherInstallFailed = true
                    publisherInstallStatus = "YAAGL is installed, but macOS couldn’t open it."
                    updateLibraryInstall(
                        id: activityID,
                        title: game.title,
                        message: publisherInstallStatus ?? "YAAGL is installed, but macOS couldn’t open it.",
                        phase: .failed,
                        libraryEntry: entry
                    )
                    return
                }
                completeLibraryInstall(id: activityID, title: game.title, entry: entry)
            } catch {
                publisherInstallFailed = true
                publisherInstallStatus = "Couldn’t install YAAGL for \(game.title): \(error.localizedDescription)"
                updateLibraryInstall(
                    id: activityID,
                    title: game.title,
                    message: publisherInstallStatus ?? "Couldn’t install YAAGL for \(game.title).",
                    phase: .failed
                )
            }
        }
    }

    @MainActor
    private func startWarZagInstallation(title: String) {
        guard !installing, bottleVM.steamSetupToken == nil, !hasActiveGameInstall else { return }
        let activityID = UUID()
        installing = true
        publisherInstallFailed = false
        publisherInstallStatus = "Downloading WarZag’s verified official app…"
        updateLibraryInstall(
            id: activityID,
            title: title,
            message: "Downloading WarZag’s verified official app…",
            phase: .downloading
        )
        showLibrary()

        Task {
            defer { installing = false }
            do {
                let appURL = try await WarZagIntegration.install()
                publisherInstallStatus = "WarZag is installed. Opening it; macOS may require a one-time approval in System Settings → Privacy & Security."
                let entry = LibraryEntry(
                    id: "native:warzag",
                    name: title,
                    iconURL: appURL,
                    bottleURL: nil,
                    source: .warZag,
                    launch: .nativeApp(appURL)
                )
                guard NSWorkspace.shared.open(appURL) else {
                    publisherInstallFailed = true
                    publisherInstallStatus = "WarZag is installed, but macOS couldn’t open it. Check System Settings → Privacy & Security for its first-launch approval."
                    updateLibraryInstall(
                        id: activityID,
                        title: title,
                        message: publisherInstallStatus ?? "WarZag is installed, but macOS couldn’t open it.",
                        phase: .failed,
                        libraryEntry: entry
                    )
                    return
                }
                completeLibraryInstall(id: activityID, title: title, entry: entry)
            } catch {
                publisherInstallFailed = true
                publisherInstallStatus = "Couldn’t install WarZag: \(error.localizedDescription)"
                updateLibraryInstall(
                    id: activityID,
                    title: title,
                    message: publisherInstallStatus ?? "Couldn’t install WarZag.",
                    phase: .failed
                )
            }
        }
    }

    private func downloadDirectPublisherInstaller(
        _ url: URL,
        title: String,
        progress: @escaping @MainActor @Sendable (Int64, Int64) -> Void
    ) async throws -> URL {
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "hestore.elementagames.com",
              url.path == "/api/he/download" else {
            throw NSError(domain: "ChampagnePublisherDownload", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Champagne rejected an unexpected publisher download address."
            ])
        }

        let delegate = PublisherInstallerDownloadDelegate(progress: progress)
        let (temporaryURL, response) = try await URLSession.shared.download(
            for: URLRequest(url: url), delegate: delegate
        )
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        guard let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let finalURL = http.url,
              finalURL.scheme?.lowercased() == "https",
              let host = finalURL.host?.lowercased(),
              host == "elementagames.com" || host.hasSuffix(".elementagames.com") else {
            throw NSError(domain: "ChampagnePublisherDownload", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "The publisher download did not finish on an official HTTPS address."
            ])
        }

        let suggestedName = response.suggestedFilename.flatMap { $0.isEmpty ? nil : $0 }
            ?? finalURL.lastPathComponent
        let fileName = URL(fileURLWithPath: suggestedName).lastPathComponent
        let fileSize = try FileManager.default.attributesOfItem(atPath: temporaryURL.path)[.size] as? NSNumber
        guard fileName.lowercased().hasSuffix(".exe"),
              fileName.localizedCaseInsensitiveContains(title.replacingOccurrences(of: " ", with: "")),
              let fileSize,
              fileSize.int64Value >= 1_000_000,
              fileSize.int64Value <= 1_073_741_824 else {
            throw NSError(domain: "ChampagnePublisherDownload", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "The official publisher response was not the expected \(title) installer."
            ])
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChampagnePublisherInstallers", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let installerURL = directory.appendingPathComponent(fileName)
        try FileManager.default.moveItem(at: temporaryURL, to: installerURL)
        return installerURL
    }

    @MainActor
    private func installPublisherInstaller(
        _ installerURL: URL, title: String, activityID: UUID
    ) async throws -> LibraryEntry {
        let fileExtension = installerURL.pathExtension.lowercased()
        let handle = try FileHandle(forReadingFrom: installerURL)
        let signature = try handle.read(upToCount: 8) ?? Data()
        try handle.close()
        let isValidInstaller: Bool
        switch fileExtension {
        case "exe":
            isValidInstaller = signature.starts(with: [0x4d, 0x5a])
        case "msi":
            isValidInstaller = signature.starts(with: [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1])
        default:
            isValidInstaller = false
        }
        guard isValidInstaller else {
            throw NSError(domain: "ChampagnePublisherInstall", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "The downloaded file does not look like a Windows .exe or .msi installer."
            ])
        }

        updateLibraryInstall(
            id: activityID,
            title: title,
            message: "Preparing Champagne’s game environment…",
            phase: .preparing
        )
        let bottle = try await managedGameBottle(preparingStatus: nil)
        await bottle.updateInstalledPrograms()
        let existingProgramURLs = Set(bottle.programs.map(\.url))
        let result: Wine.ProgramRunResult
        updateLibraryInstall(
            id: activityID,
            title: title,
            message: "Running the \(title) installer…",
            phase: .installing
        )
        if fileExtension == "msi" {
            let windowsInstallerPath = "Z:" + installerURL.standardizedFileURL.path(percentEncoded: false)
                .replacingOccurrences(of: "/", with: "\\")
            let msiexecURL = bottle.url.appending(path: "drive_c/windows/system32/msiexec.exe")
            result = try await Wine.runProgram(
                at: msiexecURL, args: ["/i", windowsInstallerPath], bottle: bottle, waitForExit: true
            )
        } else {
            result = try await Wine.runProgram(at: installerURL, args: [], bottle: bottle, waitForExit: true)
        }
        guard result.exitCode == 0 else {
            throw NSError(domain: "ChampagnePublisherInstall", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "The \(title) installer exited before completing. You can retry from the publisher page."
            ])
        }

        await bottle.updateInstalledPrograms()
        if title == SilverPalaceIntegration.title,
           let publisher = SilverPalaceIntegration.libraryEntry(in: bottle.url) {
            bottleVM.loadBottles()
            return publisher
        }
        let areNewLaunchPrograms: (Program) -> Bool = { program in
            let executable = program.url.deletingPathExtension().lastPathComponent.lowercased()
            let isUninstaller = executable.hasPrefix("uninstall")
                || executable.range(of: #"^unins[0-9]+$"#, options: .regularExpression) != nil
            return !isUninstaller && !existingProgramURLs.contains(program.url)
        }
        let newStartMenuPrograms = bottle.getStartMenuPrograms().filter(areNewLaunchPrograms)
        let newPrograms = bottle.programs.filter(areNewLaunchPrograms)
        let titleMatches = newPrograms.filter {
            $0.url.deletingPathExtension().lastPathComponent.localizedCaseInsensitiveContains(title)
        }
        let programsToPin = newStartMenuPrograms.isEmpty ? titleMatches : newStartMenuPrograms
        guard !programsToPin.isEmpty else {
            throw NSError(domain: "ChampagnePublisherInstall", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "The installer finished, but Champagne couldn’t find a game shortcut or executable to add to your library."
            ])
        }
        for program in programsToPin where !program.pinned {
            program.pinned = true
        }
        bottleVM.loadBottles()

        let launchProgram = programsToPin.first {
            $0.url.deletingPathExtension().lastPathComponent.localizedCaseInsensitiveContains(title)
        } ?? programsToPin[0]
        return LibraryEntry(
            id: "pinned:\(launchProgram.url.path(percentEncoded: false))",
            name: title,
            iconURL: launchProgram.url,
            bottleURL: bottle.url,
            source: .pinned,
            launch: .program(launchProgram.url)
        )
    }
}

private final class PublisherInstallerDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @MainActor @Sendable (Int64, Int64) -> Void

    init(progress: @escaping @MainActor @Sendable (Int64, Int64) -> Void) {
        self.progress = progress
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {}

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let progress = self.progress
        let downloaded = totalBytesWritten
        let total = totalBytesExpectedToWrite
        Task { @MainActor in progress(downloaded, total) }
    }
}

private struct GameNotesButton: View {
    let notes: String
    @State private var isShowingNotes = false

    var body: some View {
        Button {
            isShowingNotes = true
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(notes)
        .accessibilityLabel(Text("discover.notes"))
        .accessibilityHint(Text("discover.notes.hint"))
        .popover(isPresented: $isShowingNotes, arrowEdge: .top) {
            Text(notes)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: 280, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
        }
    }
}
