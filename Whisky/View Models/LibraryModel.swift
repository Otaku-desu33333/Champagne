//
//  LibraryModel.swift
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
import Combine
import Foundation
import WhiskyKit

/// How the library grid is ordered.
enum LibrarySort: String, CaseIterable, Identifiable {
    case recent
    case name
    case bottle

    var id: String { rawValue }

    var label: LocalizedStringResource {
        switch self {
        case .recent: "library.sort.recent"
        case .name: "library.sort.name"
        case .bottle: "library.sort.bottle"
        }
    }
}

/// A library entry plus what the grid needs to draw it. `bottleName` and
/// `lastPlayed` are presentation, which is why they live here rather than in
/// ``LibraryEntry``.
struct LibraryRow: Identifiable, Equatable {
    let item: LibraryEntry
    let bottleName: String?
    let lastPlayed: Date?

    var id: String { item.id }
}

/// Builds the library and owns what is currently starting or running.
///
/// A view model rather than view state because the running half comes from a
/// ``SteamClientOrchestrator`` per bottle, and those are long-lived objects with
/// their own pollers: the library previously made one per launch and threw it
/// away, so everything it published (the launch phase, the running App IDs, the
/// launch error) went nowhere.
@MainActor
final class LibraryModel: ObservableObject {
    @Published private(set) var rows: [LibraryRow] = []
    @Published var launchError: String?
    @Published var toast: ToastData?

    /// App IDs with a launch in flight, per bottle.
    @Published private var steamLaunching: [URL: Set<Int>] = [:]
    /// App IDs whose own processes are in the bottle's process list.
    @Published private var steamRunning: [URL: Set<Int>] = [:]
    /// Programs whose launch call has not returned yet.
    @Published private var programLaunching: Set<URL> = []

    var sort: LibrarySort = .recent {
        didSet {
            guard sort != oldValue else { return }
            rows = sorted(rows)
        }
    }

    private var orchestrators: [URL: SteamClientOrchestrator] = [:]
    private var trackedSteamGameIDs: [URL: Set<Int>] = [:]
    private var cancellables: Set<AnyCancellable> = []

    // MARK: - State

    /// What a card should be showing.
    ///
    /// Running is checked before launching because a Steam launch stays in its
    /// grace period for up to two minutes while shaders precompile, which can
    /// outlast the game actually appearing.
    func state(for entry: LibraryEntry) -> LibraryEntryState {
        switch entry.launch {
        case let .program(url):
            return programLaunching.contains(url) ? .launching : .idle
        case .nativeApp:
            return .idle
        case let .steam(appID):
            guard let bottleURL = entry.bottleURL else { return .idle }
            if steamRunning[bottleURL]?.contains(appID) == true {
                return .running
            } else if steamLaunching[bottleURL]?.contains(appID) == true {
                return .launching
            } else {
                return .idle
            }
        }
    }

    // MARK: - Building

    /// Rebuilds every row in one pass.
    ///
    /// Rebuilt whole rather than per card: enumerating Steam walks
    /// `libraryfolders.vdf` and every run log lookup is a plist read, so doing
    /// it inside a card turns scrolling into disk traffic.
    func reload(bottles: [Bottle]) async {
        var built: [LibraryRow] = []
        let showBottleName = bottles.count > 1
        let routed = GameRouting().lastLaunches()

        for bottle in bottles {
            let url = bottle.url
            // Pins come straight from settings, which is a main-actor read.
            // Steam is the part that walks the filesystem, so only that goes
            // off the main actor, and it needs nothing but the bottle URL.
            let pinned = PinnedLibrarySource.items(inBottleAt: url, settings: bottle.settings)
            let (steam, programLastPlayed) = await Task.detached(priority: .utility) {
                let steamEntries = SteamLibrarySource.entries(inBottleAt: url)
                    .filter { item in
                        guard case let .steam(appID) = item.launch else { return true }
                        return appID != 1_091_500 // Cyberpunk 2077 has a native Mac release.
                    }
                var lastPlayed: [String: Date] = [:]
                for item in pinned {
                    guard case let .program(programURL) = item.launch,
                          let date = RunLogStore.load(
                              for: programURL.lastPathComponent, in: url
                          ).entries.map(\.startTime).max()
                    else { continue }
                    lastPlayed[item.id] = date
                }
                return (steamEntries, lastPlayed)
            }.value

            for item in LibraryCatalogue.merge([pinned, steam]) {
                built.append(
                    LibraryRow(
                        item: item,
                        bottleName: showBottleName ? bottle.settings.name : nil,
                        lastPlayed: lastPlayed(
                            for: item, routed: routed, programLastPlayed: programLastPlayed
                        )
                    )
                )
            }

            trackSteam(in: bottle)
        }

        if let warZagEntry = WarZagIntegration.libraryEntry {
            built.append(LibraryRow(item: warZagEntry, bottleName: nil, lastPlayed: nil))
        }
        built.append(contentsOf: YaaglIntegration.libraryEntries.map {
            LibraryRow(item: $0, bottleName: nil, lastPlayed: nil)
        })

        // A newer reload may have replaced this task while the filesystem scan
        // was running. Don't let an older snapshot overwrite the newer one.
        guard !Task.isCancelled else { return }
        let updatedRows = sorted(built)
        if rows != updatedRows { rows = updatedRows }
    }

    /// When an entry was last started in Whisky.
    private func lastPlayed(
        for item: LibraryEntry, routed: [Int: Date], programLastPlayed: [String: Date]
    ) -> Date? {
        switch item.launch {
        case .program:
            return programLastPlayed[item.id]
        case let .steam(appID):
            return routed[appID]
        case .nativeApp:
            return nil
        }
    }

    /// Launchers last whatever the sort is. A storefront client is how you reach
    /// a game, not one of them, and it would otherwise take the top of the grid
    /// on recency because every game launch runs it.
    private func sorted(_ rows: [LibraryRow]) -> [LibraryRow] {
        rows.sorted { first, second in
            if first.item.isLauncher != second.item.isLauncher {
                return second.item.isLauncher
            }
            return switch sort {
            case .recent: byRecency(first, second)
            case .name: byName(first, second)
            case .bottle: byBottle(first, second)
            }
        }
    }

    private func byRecency(_ first: LibraryRow, _ second: LibraryRow) -> Bool {
        switch (first.lastPlayed, second.lastPlayed) {
        case let (lhs?, rhs?): lhs > rhs
        case (_?, nil): true
        case (nil, _?): false
        case (nil, nil): byName(first, second)
        }
    }

    private func byName(_ first: LibraryRow, _ second: LibraryRow) -> Bool {
        first.item.name.localizedStandardCompare(second.item.name) == .orderedAscending
    }

    private func byBottle(_ first: LibraryRow, _ second: LibraryRow) -> Bool {
        let lhs = first.bottleName ?? ""
        let rhs = second.bottleName ?? ""
        guard lhs == rhs else { return lhs.localizedStandardCompare(rhs) == .orderedAscending }
        return byName(first, second)
    }
}

// MARK: - Launching

extension LibraryModel {
    func launch(_ row: LibraryRow, bottles: [Bottle]) {
        if case let .nativeApp(appURL) = row.item.launch {
            if !NSWorkspace.shared.open(appURL) {
                launchError = "Champagne couldn't open \(row.item.name). "
                    + "Check that it is still installed in Applications."
            }
            return
        }
        guard let bottleURL = row.item.bottleURL,
              let bottle = bottles.first(where: { $0.url == bottleURL }) else { return }

        switch row.item.launch {
        case let .program(url):
            launchProgram(at: url, in: bottle)
        case let .steam(appID):
            let games = SteamLibrary.enumerate(bottleURL: bottle.url)
            guard let game = games.first(where: { $0.appId == appID }) else {
                launchError = String(localized: "library.launch.steamGameMissing")
                return
            }
            // A program launch applies the clipboard policy inside the launch;
            // a Steam game is handed to the client, so it is applied here.
            if case let .autoCleared(contentType, sizeBytes) = bottle.performClipboardCheck() {
                toast = .clipboardCleared(contentType: contentType, sizeBytes: sizeBytes)
            }
            orchestrator(for: bottle).launch(game)
        case .nativeApp:
            break
        }
    }

    /// Stops a running Steam game. Programs have no per-entry stop: the launch
    /// path returns long before the program exits, so there is nothing tracked
    /// to stop. The bottle's own stop is what reaches those.
    func stop(_ row: LibraryRow, bottles: [Bottle]) {
        guard case let .steam(appID) = row.item.launch,
              let bottleURL = row.item.bottleURL,
              let bottle = bottles.first(where: { $0.url == bottleURL })
        else { return }

        let games = SteamLibrary.enumerate(bottleURL: bottle.url)
        guard let game = games.first(where: { $0.appId == appID }) else { return }
        Task { await orchestrator(for: bottle).stop(game) }
    }

    private func launchProgram(at url: URL, in bottle: Bottle) {
        // Always as a Program, so the launch picks up that program's overrides
        // and gets launcher detection and the clipboard policy like every other
        // Play. The bottle's own list is used where it has the program; built
        // from the URL otherwise, as the Dock and menu bar do for a pin before
        // any scan.
        let program = bottle.programs.first(where: { $0.url == url }) ?? Program(url: url, bottle: bottle)

        programLaunching.insert(url)
        Telemetry.capture(.firstProgramLaunchAttempted)
        let useTerminal = NSEvent.modifierFlags.contains(.shift)
        Task {
            let result = await program.launchWithUserMode(useTerminal: useTerminal) { [weak self] type, size in
                self?.toast = .clipboardCleared(contentType: type, sizeBytes: size)
            }
            programLaunching.remove(url)
            toast = result.toastData
        }
    }

    /// The orchestrator for a bottle, made once and kept.
    ///
    /// Its `phases` and `runningAppIds` are what the cards read, so it has to
    /// outlive the launch that created it.
    private func orchestrator(for bottle: Bottle) -> SteamClientOrchestrator {
        if let existing = orchestrators[bottle.url] {
            return existing
        }

        let made = SteamClientOrchestrator(bottle: bottle, driver: AppSteamClientDriver(bottle: bottle))
        let url = bottle.url
        made.$phases
            .sink { [weak self] phases in
                self?.steamLaunching[url] = Set(phases.keys)
            }
            .store(in: &cancellables)
        made.$runningAppIds
            .sink { [weak self] running in
                self?.steamRunning[url] = running
            }
            .store(in: &cancellables)
        made.$launchError
            .compactMap { $0 }
            .sink { [weak self] error in
                self?.launchError = error
            }
            .store(in: &cancellables)

        orchestrators[bottle.url] = made
        return made
    }

    /// Starts (or restarts) running-state polling for a bottle's Steam games.
    private func trackSteam(in bottle: Bottle) {
        let games = SteamLibrary.enumerate(bottleURL: bottle.url)
        guard !games.isEmpty else {
            trackedSteamGameIDs.removeValue(forKey: bottle.url)
            return
        }
        let appIDs = Set(games.map(\.appId))
        guard trackedSteamGameIDs[bottle.url] != appIDs else { return }
        trackedSteamGameIDs[bottle.url] = appIDs
        orchestrator(for: bottle).startTracking(games: games)
    }

    /// Stops every poller. Called when the library leaves the screen.
    func stopTracking() {
        for orchestrator in orchestrators.values {
            orchestrator.stop()
        }
        trackedSteamGameIDs.removeAll()
    }
}

/// The user keeps WarZag's separate ARM64 runtime but can launch it from the
/// same game library as titles installed in Champagne.
enum WarZagIntegration {
    static let releasePageURL = URL(string: "https://github.com/MAlMazrou/warzag/releases/latest")!

    static var installedAppURL: URL? {
        let applicationDirectories = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask)
            + FileManager.default.urls(for: .applicationDirectory, in: .userDomainMask)
        let candidates = applicationDirectories.flatMap { directory in
            ["Warzag.app", "WarZag.app"].map { directory.appending(path: $0, directoryHint: .isDirectory) }
        }
        return candidates.first { url in
            FileManager.default.fileExists(atPath: url.path()) && Bundle(url: url)?.bundleIdentifier != nil
        }
    }

    static var libraryEntry: LibraryEntry? {
        guard let appURL = installedAppURL else { return nil }
        return LibraryEntry(
            id: "native:warzag",
            name: "WarZag",
            iconURL: appURL,
            bottleURL: nil,
            source: .warZag,
            launch: .nativeApp(appURL)
        )
    }
}

/// YAAGL publishes one macOS app wrapper per supported HoYoverse game. It
/// keeps its own Wine/runtime data, so Champagne only discovers and opens the
/// app; it does not modify YAAGL's prefix or game files.
enum YaaglIntegration {
    static let releasePageURL = URL(
        string: "https://github.com/yaagl/yet-another-anime-game-launcher/releases/latest"
    )!

    static func installedAppURL(for game: YaaglGame) -> URL? {
        let applicationDirectories = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask)
            + FileManager.default.urls(for: .applicationDirectory, in: .userDomainMask)
        let candidates = applicationDirectories.flatMap { directory in
            game.appBundleNames.map { directory.appending(path: $0, directoryHint: .isDirectory) }
        }
        return candidates.first { url in
            FileManager.default.fileExists(atPath: url.path()) && Bundle(url: url)?.bundleIdentifier != nil
        }
    }

    static var installedAppURLs: [YaaglGame: URL] {
        Dictionary(uniqueKeysWithValues: YaaglGame.allCases.compactMap { game in
            installedAppURL(for: game).map { (game, $0) }
        })
    }

    static var libraryEntries: [LibraryEntry] {
        let installedApps = installedAppURLs
        return YaaglGame.allCases.compactMap { game in
            guard let appURL = installedApps[game] else { return nil }
            return LibraryEntry(
                id: "native:yaagl:\(game.rawValue)",
                name: game.title,
                iconURL: appURL,
                bottleURL: nil,
                source: .yaagl,
                launch: .nativeApp(appURL)
            )
        }
    }
}
