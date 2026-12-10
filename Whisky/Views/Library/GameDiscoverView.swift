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
    @State private var searchText = ""
    @State private var installing = false
    @AppStorage("champagne.pendingSteamAppID") private var legacyPendingAppID = 0
    @AppStorage("champagne.pendingSteamAppIDs") private var pendingIDsText = ""
    @AppStorage("champagne.steamAccountName") private var steamAccountName = ""
    @State private var installProgress: [Int: SteamLibrary.InstallProgress] = [:]
    @State private var installedSteamIDs: Set<Int> = []
    @StateObject private var steamCMDSession = SteamCMDDownloadSession.shared
    @State private var accountPrompt: SteamAccountPrompt?
    @State private var authenticationPrompt: SteamCMDAuthenticationPrompt?
    @State private var publisherPrompt: PublisherInstallerPrompt?

    private var pendingAppIDs: [Int] {
        SteamInstallRequests.decode(pendingIDsText)
    }

    private func rememberPending(_ appID: Int) {
        pendingIDsText = SteamInstallRequests.adding(appID, to: pendingIDsText)
    }

    private static let catalog: [GameCatalogEntry] = {
        let priorityGames = GameCatalogSeed.priorityTargets
        let priorityIDs = Set(priorityGames.map(\.id))
        var games = GameCatalogSeed.compatibleSteamGames(from: GameDBLoader.loadDefaults())
            .filter { !priorityIDs.contains($0.id) }
            .map { game in
                guard game.id == "warframe" else { return game }
                return GameCatalogEntry(
                    id: game.id,
                    title: game.title,
                    subtitle: game.subtitle,
                    aliases: game.aliases,
                    compatibilityRating: game.compatibilityRating,
                    compatibilityIssue: game.compatibilityIssue,
                    compatibilityProfileID: game.compatibilityProfileID,
                    installSources: [.warZag] + game.installSources
                )
            }
        games.append(GameCatalogSeed.publisherInstallSmokeTest)
        let supplementalGames = games.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
        return priorityGames + supplementalGames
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
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header

                if visibleGames.isEmpty {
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
                        ForEach(visibleGames) { game in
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
            while !Task.isCancelled {
                let urls = bottleVM.bottles.filter(\.isAvailable).map(\.url)
                let installed = await Task.detached {
                    Set(urls.flatMap { SteamLibrary.enumerate(bottleURL: $0).map(\.appId) })
                }.value
                guard !Task.isCancelled else { return }
                installedSteamIDs = installed
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
            }
        }
        .onAppear {
            if legacyPendingAppID > 0 {
                rememberPending(legacyPendingAppID)
                legacyPendingAppID = 0
            }
            if steamCMDSession.didComplete {
                bottleVM.steamSetupStatus = "Downloaded in Champagne. Steam may ask you to sign in the first time you play."
            }
        }
        .task(id: pendingIDsText) {
            let ids = pendingAppIDs
            installProgress = [:]
            while !ids.isEmpty && !Task.isCancelled {
                if let url = bottleVM.managedSteamBottleURL {
                    let progress = await Task.detached {
                        Dictionary(uniqueKeysWithValues: ids.compactMap { id in
                            SteamLibrary.installProgress(appID: id, bottleURL: url).map { (id, $0) }
                        })
                    }.value
                    guard !Task.isCancelled, pendingAppIDs == ids else { return }
                    installProgress = progress
                    if ids.allSatisfy({ progress[$0]?.installed == true }) && bottleVM.steamSetupToken == nil {
                        bottleVM.steamSetupStatus = nil
                    }
                } else {
                    installProgress = [:]
                }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
        .alert("Steam setup", isPresented: Binding(
            get: { bottleVM.steamSetupError != nil || steamCMDSession.errorMessage != nil },
            set: {
                if !$0 {
                    bottleVM.steamSetupError = nil
                    steamCMDSession.dismissError()
                }
            }
        )) {
            Button("OK", role: .cancel) {
                bottleVM.steamSetupError = nil
                steamCMDSession.dismissError()
            }
        } message: {
            Text(bottleVM.steamSetupError ?? steamCMDSession.errorMessage ?? "")
        }
        .onChange(of: steamCMDSession.authenticationPrompt) { _, prompt in
            authenticationPrompt = prompt
        }
        .onChange(of: steamCMDSession.didComplete) { _, didComplete in
            guard didComplete else { return }
            bottleVM.steamSetupStatus = "Downloaded in Champagne. Steam may ask you to sign in the first time you play."
        }
        .onChange(of: steamCMDSession.errorMessage) { _, message in
            if message != nil { bottleVM.steamSetupStatus = nil }
        }
        .sheet(item: $accountPrompt) { prompt in
            SteamAccountNameSheet(initialValue: steamAccountName) { accountName in
                steamAccountName = accountName
                accountPrompt = nil
                Task { await installSteamGame(prompt.appID, title: prompt.title, accountName: accountName) }
            }
        }
        .sheet(item: $authenticationPrompt) { prompt in
            SteamCMDAuthenticationSheet(
                prompt: prompt,
                submit: { response in
                    do {
                        try steamCMDSession.submitAuthenticationResponse(response)
                        authenticationPrompt = nil
                    } catch {
                        bottleVM.steamSetupError = error.localizedDescription
                    }
                },
                cancel: {
                    steamCMDSession.cancel()
                    authenticationPrompt = nil
                }
            )
        }
        .sheet(item: $publisherPrompt) { prompt in
            PublisherInstallBrowser(gameTitle: prompt.title, pageURL: prompt.pageURL) { installerURL in
                try await installPublisherInstaller(installerURL, title: prompt.title)
            }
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
            let directStatus = steamCMDSession.didComplete
                ? "Downloaded in Champagne. Steam may ask you to sign in the first time you play."
                : steamCMDSession.status
            if let status = directStatus ?? bottleVM.steamSetupStatus {
                HStack {
                    if bottleVM.steamSetupToken != nil || steamCMDSession.isRunning {
                        ProgressView().controlSize(.small)
                    }
                    Text(status).foregroundStyle(.secondary)
                    if steamCMDSession.canCancel {
                        Button("Cancel download") { steamCMDSession.cancel() }
                            .buttonStyle(.link)
                    }
                }
            }
            if !steamAccountName.isEmpty {
                Button("Use another Steam account") { steamAccountName = "" }
                    .buttonStyle(.link)
                    .disabled(bottleVM.steamSetupToken != nil || steamCMDSession.isRunning)
            }
            ForEach(pendingAppIDs, id: \.self) { appID in
                let title = Self.catalog.first { game in
                    game.installSources.contains(.steam(appID: appID))
                }?.title ?? String(appID)
                if steamCMDSession.appID == appID, steamCMDSession.isRunning,
                   let progress = steamCMDSession.progress, progress.totalBytes > 0 {
                    VStack(alignment: .leading) {
                        Text("\(title): Downloading in Champagne")
                        ProgressView(value: Double(progress.downloadedBytes), total: Double(progress.totalBytes))
                        Text("\(ByteCountFormatter.string(fromByteCount: Int64(clamping: progress.downloadedBytes), countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: Int64(clamping: progress.totalBytes), countStyle: .file))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if steamCMDSession.appID == appID, steamCMDSession.isRunning {
                    Text("\(title): Preparing a direct Steam download in Champagne…")
                        .foregroundStyle(.secondary)
                } else if let progress = installProgress[appID],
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
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(title): ready to download through Champagne after Steam checks the account.")
                        Text("If Steam cannot confirm access, Champagne will stop before adding the game to your library.")
                    }
                    .foregroundStyle(.secondary)
                }
                if steamCMDSession.appID != appID || !steamCMDSession.isRunning {
                    Button("Dismiss status") {
                        pendingIDsText = SteamInstallRequests.removing(appID, from: pendingIDsText)
                    }
                    .buttonStyle(.link)
                    .help("This hides the status without removing downloaded game files.")
                }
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
                    if steamAccountName.isEmpty {
                        accountPrompt = SteamAccountPrompt(appID: appID, title: title)
                    } else {
                        Task { await installSteamGame(appID, title: title, accountName: steamAccountName) }
                    }
                } label: {
                    Label("discover.installViaSteam", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(bottleVM.steamSetupToken != nil || steamCMDSession.isRunning)
            }
        case let .publisherDownloadPage(url):
            Button {
                publisherPrompt = PublisherInstallerPrompt(title: title, pageURL: url)
            } label: {
                Label("discover.installFromPublisher", systemImage: "arrow.down.circle")
            }
            .buttonStyle(.borderedProminent)
            .disabled(installing || bottleVM.steamSetupToken != nil || steamCMDSession.isRunning)
        case .warZag:
            Button {
                if let appURL = WarZagIntegration.installedAppURL {
                    if !NSWorkspace.shared.open(appURL) {
                        openURL(WarZagIntegration.releasePageURL)
                    }
                } else {
                    openURL(WarZagIntegration.releasePageURL)
                }
            } label: {
                Label(
                    WarZagIntegration.installedAppURL == nil
                        ? "discover.warZag.action.get" : "discover.warZag.action.open",
                    systemImage: WarZagIntegration.installedAppURL == nil ? "arrow.down.app" : "play.fill"
                )
            }
            .buttonStyle(.bordered)
        }
    }

    @MainActor
    private func installSteamGame(_ appID: Int, title: String, accountName: String) async {
        guard !installing, bottleVM.steamSetupToken == nil, !steamCMDSession.isRunning else { return }
        let token = UUID()
        installing = true
        bottleVM.latestSteamRequest = token
        bottleVM.steamSetupToken = token
        defer {
            if bottleVM.steamSetupToken == token {
                installing = false
                bottleVM.steamSetupToken = nil
            }
        }
        do {
            let bottle = try await managedGameBottle()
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
            guard SteamLibrary.detectInstall(bottleURL: bottle.url) != nil else {
                throw NSError(domain: "ChampagneSteamSetup", code: 4, userInfo: [
                    NSLocalizedDescriptionKey: "Steam could not be found. Please try setup again."
                ])
            }
            rememberPending(appID)
            bottleVM.steamSetupStatus = "Starting the direct Champagne download…"
            try await steamCMDSession.start(
                appID: appID, title: title, accountName: accountName, bottleURL: bottle.url
            )
        } catch {
            // A later request may already be in progress after this launch
            // started. Do not overwrite its status with an older result.
            if bottleVM.latestSteamRequest == token {
                steamCMDSession.clearFailedStart()
                bottleVM.steamSetupStatus = nil
                bottleVM.steamSetupError = error.localizedDescription
            }
        }
    }

    /// Reuses Champagne's managed game environment across all supported stores.
    @MainActor
    private func managedGameBottle(
        preparingStatus: String? = "Preparing your game environment…"
    ) async throws -> Bottle {
        var savedURL = bottleVM.managedSteamBottleURL
        if let saved = savedURL, bottleVM.bottlesList.canDiscardUncreatedReservation(saved) {
            // A restart may have happened before creation made the directory.
            // Only clear a reservation that has neither files nor a registry entry.
            bottleVM.forgetManagedSteamBottle()
            savedURL = nil
        }

        var bottle = savedURL.flatMap { saved in
            bottleVM.bottles.first { $0.url.standardizedFileURL == saved.standardizedFileURL && $0.isAvailable }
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

    @MainActor
    private func installPublisherInstaller(_ installerURL: URL, title: String) async throws -> String {
        guard !installing, bottleVM.steamSetupToken == nil, !steamCMDSession.isRunning else {
            throw NSError(domain: "ChampagnePublisherInstall", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Another game installation is already in progress. Wait for it to finish, then try again."
            ])
        }
        installing = true
        defer { installing = false }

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

        let bottle = try await managedGameBottle(preparingStatus: nil)
        await bottle.updateInstalledPrograms()
        let existingProgramURLs = Set(bottle.programs.map(\.url))
        let result: Wine.ProgramRunResult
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
        let newStartMenuPrograms = bottle.getStartMenuPrograms().filter { !existingProgramURLs.contains($0.url) }
        let newPrograms = bottle.programs.filter { !existingProgramURLs.contains($0.url) }
        let titleMatches = newPrograms.filter {
            $0.url.deletingPathExtension().lastPathComponent.localizedCaseInsensitiveContains(title)
        }
        let programsToPin = newStartMenuPrograms.isEmpty ? titleMatches : newStartMenuPrograms
        for program in programsToPin where !program.pinned {
            program.pinned = true
        }
        bottleVM.loadBottles()

        if programsToPin.isEmpty {
            return "The installer finished, but it did not create a new Start Menu shortcut or an obvious game executable. Champagne could not add \(title) to your library automatically."
        }
        let names = programsToPin.map { $0.name.replacingOccurrences(of: ".exe", with: "") }
        return "Installed \(title) and added \(names.joined(separator: ", ")) to your library."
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

private struct PublisherInstallerPrompt: Identifiable {
    let title: String
    let pageURL: URL
    var id: String { title + pageURL.absoluteString }
}

private struct SteamAccountPrompt: Identifiable {
    let appID: Int
    let title: String
    var id: Int { appID }
}

private struct SteamAccountNameSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var accountName: String
    let onContinue: (String) -> Void

    init(initialValue: String, onContinue: @escaping (String) -> Void) {
        _accountName = State(initialValue: initialValue)
        self.onContinue = onContinue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Sign in to Steam")
                .font(.title2.bold())
            Text("Sign in to Steam so Champagne can check access and download the Windows game files. Your password and verification code are requested securely if Steam needs them.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Steam account name", text: $accountName)
                .textFieldStyle(.roundedBorder)
                .onSubmit(continueIfValid)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Continue", action: continueIfValid)
                    .buttonStyle(.borderedProminent)
                    .disabled(accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    private func continueIfValid() {
        let value = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        onContinue(value)
    }
}

private struct SteamCMDAuthenticationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var response = ""
    let prompt: SteamCMDAuthenticationPrompt
    let submit: (String) -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(prompt == .password ? "Steam password" : "Steam verification code")
                .font(.title2.bold())
            Text(prompt == .password
                 ? "Champagne sends your password to Steam to complete sign-in and does not save it."
                 : "Enter the email or authenticator code Steam requested. Champagne does not save the code.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Group {
                if prompt == .password {
                    SecureField("Password", text: $response)
                } else {
                    TextField("Verification code", text: $response)
                }
            }
            .textFieldStyle(.roundedBorder)
            .onSubmit(submitResponse)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    cancel()
                    dismiss()
                }
                Button("Continue", action: submitResponse)
                    .buttonStyle(.borderedProminent)
                    .disabled(response.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 460)
        .interactiveDismissDisabled()
    }

    private func submitResponse() {
        guard !response.isEmpty else { return }
        submit(response)
        response = ""
        dismiss()
    }
}
