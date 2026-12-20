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
import CoreServices
import CryptoKit
import Foundation
import WhiskyKit

/// How the library grid is ordered.
enum LibrarySort: String, CaseIterable, Identifiable {
    case recent
    case playtime
    case name
    case bottle

    var id: String { rawValue }

    var label: LocalizedStringResource {
        switch self {
        case .recent: "library.sort.recent"
        case .playtime: "library.sort.playtime"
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
    @Published private var detroitLaunching = false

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
            if LibraryPlaytime.shared.isRunning(entry) { return .running }
            return programLaunching.contains(url) ? .launching : .idle
        case let .nativeApp(url):
            return NSWorkspace.shared.runningApplications.contains {
                $0.bundleURL?.standardizedFileURL == url.standardizedFileURL
            } ? .running : .idle
        case let .steam(appID):
            guard let bottleURL = entry.bottleURL else { return .idle }
            if steamRunning[bottleURL]?.contains(appID) == true {
                return .running
            } else if appID == SteamLauncher.detroitAppID && detroitLaunching {
                return .launching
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
            var pinned = PinnedLibrarySource.items(inBottleAt: url, settings: bottle.settings)
            if WhiskyApp.usesAppOnlyExperience {
                pinned.removeAll { SilverPalaceIntegration.isLegacyUninstaller($0, in: url) }
                if let publisher = SilverPalaceIntegration.libraryEntry(in: url) {
                    pinned.removeAll { $0.id == publisher.id }
                    pinned.append(publisher)
                }
            }
            let (steam, programLastPlayed) = await Task.detached(priority: .utility) { [pinned] in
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
            case .playtime: byPlaytime(first, second)
            case .name: byName(first, second)
            case .bottle: byBottle(first, second)
            }
        }
    }

    /// Most played games first, with alphabetical order for ties.
    private func byPlaytime(_ first: LibraryRow, _ second: LibraryRow) -> Bool {
        let firstPlaytime = LibraryPlaytime.shared.seconds(for: first.item)
        let secondPlaytime = LibraryPlaytime.shared.seconds(for: second.item)
        guard firstPlaytime != secondPlaytime else { return byName(first, second) }
        return firstPlaytime > secondPlaytime
    }

    /// Reapplies the current sort after tracked playtime changes.
    func refreshSortOrder() {
        guard sort == .playtime else { return }
        let updatedRows = sorted(rows)
        if rows != updatedRows { rows = updatedRows }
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
            if appID == SteamLauncher.detroitAppID {
                launchDetroit(game, in: bottle)
            } else {
                Task {
                    let detroitRunning = await Self.detroitWineServerIsRunning()
                    guard !detroitLaunching, !detroitRunning else {
                        launchError = "Close Detroit and its Steam session before starting another Steam game."
                        return
                    }
                    orchestrator(for: bottle).launch(game)
                }
            }
        case .nativeApp:
            break
        }
    }

    /// Detroit requires the separately installed MoltenVK build used for its
    /// successful test. Steam must start with that runtime: a running Steam
    /// client would otherwise launch the game using its existing graphics layer.
    private func launchDetroit(_ game: SteamGame, in bottle: Bottle) {
        guard !detroitLaunching else { return }
        detroitLaunching = true
        Task {
            defer { detroitLaunching = false }
            guard let runtime = WineRuntimeStore.runtime(identifier: SteamLauncher.detroitRuntimeID) else {
                // Other installations may not have the optional runtime.
                orchestrator(for: bottle).launch(game)
                return
            }
            guard let steamRoot = SteamLibrary.detectInstall(bottleURL: bottle.url) else {
                launchError = String(localized: "steam.client.missing")
                return
            }
            guard steamLaunching[bottle.url]?.isEmpty != false,
                  !(await Wine.isWineserverRunning(for: bottle)),
                  steamLaunching[bottle.url]?.isEmpty != false else {
                launchError = "Close any running Steam games and quit Windows Steam before starting Detroit."
                return
            }

            let wine = runtime.libraryFolder.appending(path: "Wine/bin/wine64")
            let steam = steamRoot.appending(path: "steam.exe")
            var environment = Wine.constructWineEnvironment(for: bottle)
            environment["HOME"] = NSHomeDirectory()
            environment["PATH"] = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            // The successful test used the prefix's existing per-program DLL
            // entries rather than a global override inherited by every child.
            environment.removeValue(forKey: "WINEDLLOVERRIDES")
            environment["WINEDEBUG"] = "-all"
            environment["ROSETTA_ADVERTISE_AVX"] = "1"
            environment["CEF_DISABLE_SANDBOX"] = "1"
            environment["STEAM_DISABLE_CEF_SANDBOX"] = "1"
            environment["MVK_CONFIG_LOG_LEVEL"] = "2"
            environment["MVK_CONFIG_SHADER_COMPRESSION_ALGORITHM"] = "3"
            environment["MVK_CONFIG_SHOULD_MAXIMIZE_CONCURRENT_COMPILATION"] = "1"

            let process = Process()
            process.executableURL = wine
            process.arguments = [steam.path(percentEncoded: false), "-applaunch", String(game.appId)]
            process.currentDirectoryURL = wine.deletingLastPathComponent()
            process.environment = environment
            do {
                let logs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
                    .appending(path: "Logs/com.ryanng.champagne", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
                let logURL = logs.appending(path: "detroit-experimental-\(UUID().uuidString).log")
                guard FileManager.default.createFile(atPath: logURL.path(percentEncoded: false), contents: nil) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let log = try FileHandle(forWritingTo: logURL)
                process.standardOutput = log
                process.standardError = log
                try process.run()
            } catch {
                launchError = "Couldn’t start Detroit with its experimental runtime: \(error.localizedDescription)"
                return
            }
            for _ in 0..<60 {
                if steamRunning[bottle.url]?.contains(game.appId) == true { return }
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }
            }
            launchError = "Detroit has not started yet. Check Windows Steam for a sign-in or other prompt."
        }
    }

    /// Conservatively block other Steam launches while the Detroit runtime has
    /// a Wine server, so they cannot accidentally inherit its graphics library.
    private static func detroitWineServerIsRunning() async -> Bool {
        await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(filePath: "/bin/ps")
            process.arguments = ["-axo", "comm="]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return true }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { return true }
            return SteamLauncher.hasDetroitWineServer(in: text)
        }.value
    }

    /// Ask the selected game's processes to exit without stopping the bottle.
    func stop(_ row: LibraryRow, bottles: [Bottle]) {
        if case let .nativeApp(url) = row.item.launch {
            for app in NSWorkspace.shared.runningApplications
            where app.bundleURL?.standardizedFileURL == url.standardizedFileURL {
                app.terminate()
            }
            return
        }
        guard let bottleURL = row.item.bottleURL,
              let bottle = bottles.first(where: { $0.url == bottleURL }) else { return }
        switch row.item.launch {
        case let .steam(appID):
            guard let game = SteamLibrary.enumerate(bottleURL: bottle.url).first(where: { $0.appId == appID }) else { return }
            Task { await orchestrator(for: bottle).stop(game) }
        case let .program(url):
            // Only stop programs the playtime monitor could identify uniquely.
            guard LibraryPlaytime.shared.isRunning(row.item) else { return }
            let isSilverPalace = SilverPalaceIntegration.isLauncher(url, in: bottle.url)
            let name = isSilverPalace
                ? "silverpalaceclient-win64-shipping.exe" : url.lastPathComponent.lowercased()
            if isSilverPalace { SilverPalaceFocusPause.shared.stopAndResume() }
            Task {
                guard let processes = try? await Wine.listProcesses(for: bottle) else { return }
                for process in processes where process.imageName.lowercased() == name {
                    await Wine.gracefulKillProcess(winePID: process.winePID, bottle: bottle)
                }
            }
        case .nativeApp:
            break
        }
    }

    private func launchProgram(at url: URL, in bottle: Bottle) {
        // Always as a Program, so the launch picks up that program's overrides
        // and gets launcher detection and the clipboard policy like every other
        // Play. The bottle's own list is used where it has the program; built
        // from the URL otherwise, as the Dock and menu bar do for a pin before
        // any scan.
        let program = bottle.programs.first(where: { $0.url == url }) ?? Program(url: url, bottle: bottle)

        if WhiskyApp.usesAppOnlyExperience, SilverPalaceIntegration.isLauncher(url, in: bottle.url) {
            SilverPalaceFocusPause.shared.startMonitoring()
        }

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

/// Measures time from observed game processes, including games launched from a
/// publisher launcher or from Steam itself. It outlives the Library view.
@MainActor
final class LibraryPlaytime: ObservableObject {
    static let shared = LibraryPlaytime()

    private static let storageKey = "champagne.libraryPlaytimeSeconds"
    @Published private var totals: [String: TimeInterval] =
        UserDefaults.standard.dictionary(forKey: LibraryPlaytime.storageKey) as? [String: TimeInterval] ?? [:]
    @Published private(set) var revision = 0
    @Published private(set) var activeGames: Set<String> = []
    private var monitor: Task<Void, Never>?
    private var steamExecutables: [URL: Set<String>] = [:]

    func start(bottles: @escaping @MainActor () -> [Bottle]) {
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            let clock = ContinuousClock()
            var previousTime = clock.now
            var previousGames: Set<String> = []
            while !Task.isCancelled {
                guard let self else { return }
                let activeGames = await self.runningGames(in: bottles())
                if self.activeGames != activeGames { self.activeGames = activeGames; self.revision &+= 1 }
                let now = clock.now
                let elapsed = previousTime.duration(to: now)
                // Long delays (sleep, a stuck process listing) do not prove
                // the same game was running for the entire missing interval.
                if elapsed <= .seconds(30) {
                    self.add(elapsed, to: previousGames.intersection(activeGames))
                }
                previousGames = activeGames
                previousTime = now
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    func seconds(for item: LibraryEntry) -> TimeInterval {
        totals[Self.key(for: item)] ?? 0
    }

    func isRunning(_ item: LibraryEntry) -> Bool { activeGames.contains(Self.key(for: item)) }

    private static func key(for item: LibraryEntry) -> String {
        if case let .steam(appID) = item.launch { return "steam:\(appID)" }
        if let url = item.bottleURL, SilverPalaceIntegration.libraryEntry(in: url)?.id == item.id {
            return "publisher:silver-palace"
        }
        return item.id
    }

    private func add(_ elapsed: Duration, to games: Set<String>) {
        guard !games.isEmpty else { return }
        let components = elapsed.components
        let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
        guard seconds > 0 else { return }
        var updated = totals
        for game in games { updated[game, default: 0] += seconds }
        totals = updated
        revision &+= 1
        UserDefaults.standard.set(totals, forKey: Self.storageKey)
    }

    private func runningGames(in bottles: [Bottle]) async -> Set<String> {
        var active: Set<String> = []
        for bottle in bottles where bottle.isAvailable {
            guard let processes = try? await Wine.listProcesses(for: bottle), !processes.isEmpty else { continue }
            let images = Set(processes.map { $0.imageName.lowercased() })
            let url = bottle.url
            var owners: [String: Set<String>] = [:]
            let silverPalace = SilverPalaceIntegration.libraryEntry(in: url)
            for game in SteamLibrary.enumerate(bottleURL: url) {
                let names = steamExecutables[game.installURL] ?? SteamLibrary.executableNames(under: game.installURL)
                if !names.isEmpty { steamExecutables[game.installURL] = names }
                for executable in names.intersection(images) {
                    owners[executable, default: []].insert("steam:\(game.appId)")
                }
            }
            let steamImages = Set(owners.keys)
            for item in PinnedLibrarySource.items(inBottleAt: url, settings: bottle.settings)
            where !item.isLauncher && item.id != silverPalace?.id {
                if case let .program(program) = item.launch {
                    let image = program.lastPathComponent.lowercased()
                    if !steamImages.contains(image) {
                        owners[image, default: []].insert(Self.key(for: item))
                    }
                }
            }
            if silverPalace != nil, images.contains("silverpalaceclient-win64-shipping.exe") {
                active.insert("publisher:silver-palace")
            }
            // Some titles share executable names. Without a unique match, a
            // process list cannot establish which game should get that time.
            active.formUnion(images.flatMap { image -> [String] in
                guard let matches = owners[image], matches.count == 1 else { return [] }
                return Array(matches)
            })
        }
        return active
    }
}

/// Silver Palace installs a launcher and an uninstaller in the same directory.
/// The publisher bootstrap owns updates and resolves the current launcher version.
enum SilverPalaceIntegration {
    static let title = "Silver Palace"

    private static func launcherDirectory(in bottleURL: URL) -> URL {
        bottleURL.appending(path: "drive_c/Program Files/SilverPalaceLauncherGlobal", directoryHint: .isDirectory)
    }

    static func libraryEntry(in bottleURL: URL) -> LibraryEntry? {
        let bootstrap = launcherDirectory(in: bottleURL).appending(path: "Launcher.exe", directoryHint: .notDirectory)
        guard let values = try? bootstrap.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink == false else { return nil }
        return LibraryEntry(
            id: "pinned:\(bootstrap.path(percentEncoded: false))",
            name: title,
            iconURL: bootstrap,
            bottleURL: bottleURL,
            source: .pinned,
            launch: .program(bootstrap)
        )
    }

    static func isLauncher(_ url: URL, in bottleURL: URL) -> Bool {
        let expected = launcherDirectory(in: bottleURL).appending(path: "Launcher.exe")
        return url.standardizedFileURL == expected.standardizedFileURL
    }

    static func isLegacyUninstaller(_ entry: LibraryEntry, in bottleURL: URL) -> Bool {
        guard case let .program(programURL) = entry.launch else { return false }
        let knownUninstaller = launcherDirectory(in: bottleURL).appending(path: "Uninstaller.exe")
        return programURL.standardizedFileURL.path() == knownUninstaller.standardizedFileURL.path()
    }
}

/// Champagne acquires WarZag's official app package and keeps it in a managed
/// launcher folder. WarZag still owns its separate game runtime and UI.
enum WarZagIntegration {
    private static let releaseAPIURL = URL(string: "https://api.github.com/repos/MAlMazrou/warzag/releases/latest")!
    private static let assetName = "Warzag.dmg"

    static var managedApplicationsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Applications/Champagne Launchers/WarZag", directoryHint: .isDirectory)
    }

    static var installedAppURL: URL? {
        let applicationDirectories = [managedApplicationsDirectory]
            + FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask)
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

    static func install() async throws -> URL {
        let workDirectory = FileManager.default.temporaryDirectory
            .appending(path: "Champagne-WarZag-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDirectory) }

        var request = URLRequest(url: releaseAPIURL)
        request.setValue("Champagne", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (releaseData, releaseResponse) = try await URLSession.shared.data(for: request)
        guard let releaseHTTP = releaseResponse as? HTTPURLResponse,
              releaseHTTP.statusCode == 200,
              releaseHTTP.url?.host == "api.github.com" else {
            throw installError("Champagne couldn’t read WarZag’s official release details.")
        }

        let release = try JSONDecoder().decode(WarZagRelease.self, from: releaseData)
        guard !release.prerelease,
              let asset = release.assets.first(where: { $0.name == assetName }),
              let checksum = asset.digest,
              checksum.lowercased().hasPrefix("sha256:") else {
            throw installError("WarZag’s latest stable release doesn’t include its expected app image and checksum.")
        }
        guard let assetURL = URL(string: asset.browserDownloadURL),
              assetURL.scheme == "https",
              assetURL.host == "github.com",
              assetURL.path == "/MAlMazrou/warzag/releases/download/\(release.tagName)/\(assetName)" else {
            throw installError("WarZag’s official release returned an unexpected app address.")
        }

        let (temporaryURL, assetResponse) = try await URLSession.shared.download(from: assetURL)
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        guard let assetHTTP = assetResponse as? HTTPURLResponse,
              assetHTTP.statusCode == 200,
              let finalURL = assetHTTP.url,
              finalURL.scheme == "https",
              let host = finalURL.host,
              host == "githubusercontent.com" || host.hasSuffix(".githubusercontent.com") else {
            throw installError("WarZag’s app image didn’t finish from an official GitHub download address.")
        }

        let downloadedSize = try FileManager.default.attributesOfItem(atPath: temporaryURL.path)[.size] as? NSNumber
        guard downloadedSize?.int64Value == asset.size else {
            throw installError("WarZag’s app image was incomplete. Try again.")
        }
        let downloadedDigest = SHA256.hash(data: try Data(contentsOf: temporaryURL))
            .map { String(format: "%02x", $0) }.joined()
        guard downloadedDigest == String(checksum.dropFirst("sha256:".count)).lowercased() else {
            throw installError("WarZag’s app image failed its SHA-256 check.")
        }

        let imageURL = workDirectory.appending(path: assetName)
        try FileManager.default.moveItem(at: temporaryURL, to: imageURL)
        let mountPoint = workDirectory.appending(path: "mounted", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        let mount = Process()
        mount.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        mount.arguments = ["attach", "-quiet", "-readonly", "-nobrowse", "-mountpoint", mountPoint.path, imageURL.path]
        try mount.run()
        mount.waitUntilExit()
        guard mount.terminationStatus == 0 else {
            throw installError("Champagne couldn’t open WarZag’s official app image.")
        }
        defer {
            let detach = Process()
            detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            detach.arguments = ["detach", "-quiet", mountPoint.path]
            do {
                try detach.run()
                detach.waitUntilExit()
            } catch {}
        }

        guard let appSourceURL = appBundle(in: mountPoint) else {
            throw installError("WarZag’s app image didn’t contain the expected Warzag app.")
        }
        try FileManager.default.createDirectory(at: managedApplicationsDirectory, withIntermediateDirectories: true)
        let appURL = managedApplicationsDirectory.appending(path: "Warzag.app", directoryHint: .isDirectory)
        guard !FileManager.default.fileExists(atPath: appURL.path) else {
            throw installError("WarZag already exists in Champagne’s managed launcher folder.")
        }
        do {
            try FileManager.default.copyItem(at: appSourceURL, to: appURL)
        } catch {
            try? FileManager.default.removeItem(at: appURL)
            throw error
        }
        guard let bundle = Bundle(url: appURL),
              bundle.bundleIdentifier?.isEmpty == false,
              let executableURL = bundle.executableURL,
              FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            try? FileManager.default.removeItem(at: appURL)
            throw installError("The installed WarZag app failed its bundle check.")
        }
        do {
            try markQuarantined(appURL, downloadedFrom: assetURL)
        } catch {
            try? FileManager.default.removeItem(at: appURL)
            throw installError("Champagne couldn’t preserve macOS’s first-launch security check for WarZag.")
        }
        return appURL
    }

    private static func appBundle(in directory: URL) -> URL? {
        let children = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )?.compactMap { $0 as? URL } ?? []
        return ([directory] + children).first { url in
            guard url.pathExtension == "app", url.lastPathComponent.lowercased() == "warzag.app",
                  let bundle = Bundle(url: url), bundle.bundleIdentifier?.isEmpty == false,
                  let executableURL = bundle.executableURL else { return false }
            return FileManager.default.isExecutableFile(atPath: executableURL.path)
        }
    }

    private static func installError(_ message: String) -> NSError {
        NSError(domain: "ChampagneWarZagInstall", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func markQuarantined(_ appURL: URL, downloadedFrom sourceURL: URL) throws {
        var appURL = appURL
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineAgentNameKey as String: Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
                ?? "Champagne",
            kLSQuarantineAgentBundleIdentifierKey as String: Bundle.main.bundleIdentifier ?? "Champagne",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
            kLSQuarantineDataURLKey as String: sourceURL.absoluteString,
            kLSQuarantineOriginURLKey as String: "https://github.com/MAlMazrou/warzag/releases/latest"
        ]
        try appURL.setResourceValues(values)
        guard try appURL.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties != nil else {
            throw installError("The app image didn’t retain macOS quarantine metadata.")
        }
    }

    private struct WarZagRelease: Decodable {
        let tagName: String
        let prerelease: Bool
        let assets: [WarZagReleaseAsset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case prerelease
            case assets
        }
    }

    private struct WarZagReleaseAsset: Decodable {
        let name: String
        let browserDownloadURL: String
        let digest: String?
        let size: Int64

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case digest
            case size
        }
    }
}

/// YAAGL publishes one macOS app wrapper per supported game. Champagne owns
/// acquisition and app placement; YAAGL keeps its own Wine/runtime and game data.
enum YaaglIntegration {
    static var managedApplicationsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Applications/Champagne Launchers/YAAGL", directoryHint: .isDirectory)
    }

    static func installedAppURL(for game: YaaglGame) -> URL? {
        let applicationDirectories = [managedApplicationsDirectory]
            + FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask)
            + FileManager.default.urls(for: .applicationDirectory, in: .userDomainMask)
        let candidates = applicationDirectories.flatMap { directory in
            game.appBundleNames.map { directory.appending(path: $0, directoryHint: .isDirectory) }
        }
        return candidates.first { url in
            FileManager.default.fileExists(atPath: url.path())
                && Bundle(url: url)?.bundleIdentifier == game.appBundleIdentifier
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

    static func install(_ game: YaaglGame) async throws -> URL {
        let releasePath = game.releaseTag == "latest" ? "latest" : "tags/\(game.releaseTag)"
        let releaseURL = URL(string:
            "https://api.github.com/repos/yaagl/yet-another-anime-game-launcher/releases/\(releasePath)"
        )!
        var request = URLRequest(url: releaseURL)
        request.setValue("Champagne", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (releaseData, releaseResponse) = try await URLSession.shared.data(for: request)
        guard let releaseHTTP = releaseResponse as? HTTPURLResponse,
              releaseHTTP.statusCode == 200,
              releaseHTTP.url?.host == "api.github.com" else {
            throw yaaglDownloadError("Champagne couldn’t read YAAGL’s official release details.")
        }

        let release = try JSONDecoder().decode(YaaglRelease.self, from: releaseData)
        let expectsPrerelease = game.releaseTag.contains("alpha")
        guard (game.releaseTag == "latest" || release.tagName == game.releaseTag),
              release.prerelease == expectsPrerelease else {
            throw yaaglDownloadError("YAAGL’s release details didn’t match the expected version.")
        }
        guard let asset = release.assets.first(where: { $0.name == game.releaseAssetName }),
              let checksum = asset.digest, checksum.lowercased().hasPrefix("sha256:") else {
            throw yaaglDownloadError(
                "YAAGL’s official release doesn’t include the expected app package and checksum."
            )
        }
        guard let assetURL = URL(string: asset.browserDownloadURL),
              assetURL.scheme == "https",
              assetURL.host == "github.com",
              assetURL.path.contains("/releases/download/\(release.tagName)/\(game.releaseAssetName)") else {
            throw yaaglDownloadError("YAAGL’s official release returned an unexpected app address.")
        }

        let workDirectory = FileManager.default.temporaryDirectory
            .appending(path: "Champagne-YAAGL-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDirectory) }

        let (temporaryURL, assetResponse) = try await URLSession.shared.download(from: assetURL)
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        guard let assetHTTP = assetResponse as? HTTPURLResponse,
              assetHTTP.statusCode == 200,
              let finalURL = assetHTTP.url,
              finalURL.scheme == "https",
              let host = finalURL.host,
              host == "githubusercontent.com" || host.hasSuffix(".githubusercontent.com") else {
            throw yaaglDownloadError("YAAGL’s app package didn’t finish from an official GitHub download address.")
        }

        let downloadedSize = try FileManager.default.attributesOfItem(atPath: temporaryURL.path)[.size] as? NSNumber
        guard downloadedSize?.int64Value == asset.size else {
            throw yaaglDownloadError("YAAGL’s app package was incomplete. Try again.")
        }
        let downloadedDigest = SHA256.hash(data: try Data(contentsOf: temporaryURL))
            .map { String(format: "%02x", $0) }.joined()
        guard downloadedDigest == String(checksum.dropFirst("sha256:".count)).lowercased() else {
            throw yaaglDownloadError("YAAGL’s app package failed its SHA-256 check.")
        }

        let archiveURL = workDirectory.appending(path: asset.name)
        try FileManager.default.moveItem(at: temporaryURL, to: archiveURL)
        let appSourceURL: URL
        if asset.name.hasSuffix(".app.tar.gz") {
            let extractionDirectory = workDirectory.appending(path: "extracted", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: extractionDirectory, withIntermediateDirectories: true)
            try Tar.untar(tarBall: archiveURL, toURL: extractionDirectory)
            guard let bundle = appBundle(in: extractionDirectory, matching: game.appBundleIdentifier) else {
                throw yaaglDownloadError("The YAAGL archive didn’t contain the expected \(game.title) app.")
            }
            appSourceURL = bundle
        } else {
            let mountPoint = workDirectory.appending(path: "mounted", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
            let mount = Process()
            mount.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            mount.arguments = [
                "attach", "-quiet", "-readonly", "-nobrowse", "-mountpoint", mountPoint.path, archiveURL.path
            ]
            try mount.run()
            mount.waitUntilExit()
            guard mount.terminationStatus == 0 else {
                throw yaaglDownloadError("Champagne couldn’t open YAAGL’s app image.")
            }
            defer {
                let detach = Process()
                detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                detach.arguments = ["detach", "-quiet", mountPoint.path]
                do {
                    try detach.run()
                    detach.waitUntilExit()
                } catch {}
            }
            guard let bundle = appBundle(in: mountPoint, matching: game.appBundleIdentifier) else {
                throw yaaglDownloadError("YAAGL’s app image didn’t contain the expected \(game.title) app.")
            }
            appSourceURL = bundle
            return try copyInstalledApp(appSourceURL, for: game)
        }
        return try copyInstalledApp(appSourceURL, for: game)
    }

    private static func appBundle(in directory: URL, matching bundleIdentifier: String) -> URL? {
        let children = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )?.compactMap { $0 as? URL } ?? []
        return ([directory] + children).first { url in
            url.pathExtension == "app" && Bundle(url: url)?.bundleIdentifier == bundleIdentifier
        }
    }

    private static func copyInstalledApp(_ sourceURL: URL, for game: YaaglGame) throws -> URL {
        let appName = game.appBundleNames[0]
        try FileManager.default.createDirectory(at: managedApplicationsDirectory, withIntermediateDirectories: true)
        let destinationURL = managedApplicationsDirectory.appending(path: appName, directoryHint: .isDirectory)
        guard !FileManager.default.fileExists(atPath: destinationURL.path) else {
            throw yaaglDownloadError("A YAAGL app already exists in Champagne’s managed launcher folder.")
        }
        do {
            try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
        } catch {
            try? FileManager.default.removeItem(at: destinationURL)
            throw error
        }
        guard Bundle(url: destinationURL)?.bundleIdentifier == game.appBundleIdentifier else {
            try? FileManager.default.removeItem(at: destinationURL)
            throw yaaglDownloadError("The installed YAAGL app failed its bundle identity check.")
        }
        return destinationURL
    }

    private static func yaaglDownloadError(_ message: String) -> NSError {
        NSError(domain: "ChampagneYAAGLInstall", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private struct YaaglRelease: Decodable {
        let tagName: String
        let prerelease: Bool
        let assets: [YaaglReleaseAsset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case prerelease
            case assets
        }
    }

    private struct YaaglReleaseAsset: Decodable {
        let name: String
        let browserDownloadURL: String
        let digest: String?
        let size: Int64

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case digest
            case size
        }
    }
}
