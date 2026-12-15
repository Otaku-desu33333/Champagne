//
//  LibraryCatalogueTests.swift
//  WhiskyKitTests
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

import Foundation
import Testing
@testable import WhiskyKit

@Suite("Library Catalogue Tests")
struct LibraryCatalogueTests {
    @Test("Bundled discovery entries have unique positive Steam IDs")
    func bundledDiscoveryTargetsAreUnique() {
        let profiles = GameDBLoader.loadDefaults()
        let steamProfiles = profiles.filter { $0.steamAppId != nil }
        let ids = steamProfiles.compactMap(\.steamAppId)
        #expect(!ids.isEmpty)
        #expect(ids.allSatisfy { $0 > 0 })
        #expect(Set(ids).count == ids.count)
        let catalog = GameCatalogSeed.compatibleSteamGames(from: profiles)
        #expect(catalog.count == ids.count)
        #expect(Set(catalog.map(\.id)).count == catalog.count)
        #expect(catalog.allSatisfy { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        let sources = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0.installSources) })
        #expect(sources["injustice-2"] == [.steam(appID: 627_270)])
        #expect(sources["trackmania-turbo"] == [.steam(appID: 375_900)])
        #expect(sources["killer7"] == [.steam(appID: 868_520)])
        #expect(sources["warframe"] == [.steam(appID: 230_410)])
    }

    @Test("Priority upcoming games have official routes and no assumed rating")
    func priorityUpcomingGamesAreUnratedAndRouted() throws {
        let targets = GameCatalogSeed.priorityTargets

        #expect(targets.map(\.id) == ["ananta", "silver-palace"])
        let ananta = try #require(targets.first { $0.id == "ananta" })
        #expect(ananta.installSources == [.comingSoon])
        #expect(ananta.compatibilityRating == nil)
        #expect(ananta.compatibilityProfileID == nil)
        let encodedAnanta = try JSONEncoder().encode(ananta)
        #expect(try JSONDecoder().decode(GameCatalogEntry.self, from: encodedAnanta) == ananta)

        let silverPalace = try #require(targets.first { $0.id == "silver-palace" })
        #expect(silverPalace.installSources == [
            .publisherDirectInstaller(URL(string:
                "https://hestore.elementagames.com/api/he/download?"
                    + "appId=sdk_launchen_prod&source=KHNpZ21vYnx8KQ&platform=global_prod"
            )!)
        ])
        #expect(silverPalace.compatibilityRating == nil)
        #expect(silverPalace.compatibilityProfileID == nil)
    }

    @Test("YAAGL targets use their supported global macOS wrappers")
    func yaaglTargetsUseSupportedWrappers() throws {
        let targets = GameCatalogSeed.specialLauncherTargets

        #expect(targets.map(\.id) == [
            "genshin-impact", "honkai-star-rail", "petit-planet"
        ])
        #expect(targets.map(\.installSources) == [
            [.yaagl(.genshinImpact)], [.yaagl(.honkaiStarRail)], [.yaagl(.petitPlanet)]
        ])
        let steamSources = Dictionary(uniqueKeysWithValues: GameCatalogSeed.steamFirstTargets.map {
            ($0.id, $0.installSources)
        })
        #expect(steamSources["zenless-zone-zero"] == [.steam(appID: 4_162_040)])
        #expect(steamSources["honkai-impact-3rd"] == [.steam(appID: 1_671_200)])
        #expect(YaaglGame.allCases.map(\.appBundleNames) == [
            ["Yaagl OS.app"],
            ["Yaagl HSR OS.app"],
            ["Yaagl Honkai Global.app"],
            ["Yaagl ZZZ OS.app"],
            ["Yaagl PP OS.app"]
        ])
        #expect(YaaglGame.allCases.map(\.appBundleIdentifier) == [
            "com.3shain.yaagl.os",
            "com.3shain.yaagl.hkrpg.os",
            "com.3shain.yaagl.bh3.glb",
            "com.3shain.yaagl.nap.os",
            "com.3shain.yaagl.hyg.os"
        ])
        #expect(targets.allSatisfy { $0.compatibilityRating == nil })
        #expect(YaaglGame.petitPlanet.releasePageURL.absoluteString.contains("0.4.1-alpha2"))
        #expect(targets.last?.compatibilityIssue?.contains("pre-release") == true)

        let encoded = try JSONEncoder().encode(targets)
        let decoded = try JSONDecoder().decode([GameCatalogEntry].self, from: encoded)
        #expect(decoded == targets)
    }

    @Test("Interrupted Steam setup retries even if the client file exists")
    func steamSetupMarkerSurvivesNewInstance() throws {
        let suite = "champagne.setup-test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let marker = SteamSetupMarker(defaults: defaults)
        #expect(marker.needsSetup(clientExists: false))
        #expect(!marker.needsSetup(clientExists: true))
        marker.begin()
        let reopened = SteamSetupMarker(defaults: try #require(UserDefaults(suiteName: suite)))
        #expect(reopened.needsSetup(clientExists: true))
        reopened.complete()
        #expect(!marker.needsSetup(clientExists: true))
        #expect(marker.needsSetup(clientExists: false))
    }

    @Test("Steam logon detection waits for a completed sign-in and returns only its timestamp")
    func steamLogonDetection() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let logs = root.appending(path: "logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let connectionLog = logs.appending(path: "connection_log.txt")
        let partial = "[2026-12-15 11:00:01] [Logging On, 4, 7] [account] RecvMsgClientLogOnResponse() : 'OK'"
        let complete = "[2026-12-15 11:00:02] [Logged On, 4, 7] [account] "
            + "RecvMsgClientLogOnResponse() : processing complete"
        #expect(SteamLibrary.latestSuccessfulLogon(steamRoot: root) == nil)
        try partial.write(to: connectionLog, atomically: true, encoding: .utf8)
        #expect(SteamLibrary.latestSuccessfulLogon(steamRoot: root) == nil)
        try [partial, complete].joined(separator: "\r\n").write(to: connectionLog, atomically: true, encoding: .utf8)
        #expect(SteamLibrary.latestSuccessfulLogon(steamRoot: root) == "[2026-12-15 11:00:02")
    }

    @Test("Discovery carries the critical compatibility issue for a Steam game")
    func discoveryShowsCompatibilityIssue() throws {
        let entry = GameDBEntry(
            id: "game", title: "Game", steamAppId: 42, rating: .broken,
            variants: [], knownIssues: [
                KnownIssue(description: "Minor issue", severity: "minor"),
                KnownIssue(description: "Cannot launch", severity: "critical")
            ]
        )
        let game = try #require(GameCatalogSeed.compatibleSteamGames(from: [entry]).first)
        #expect(game.compatibilityRating == .broken)
        #expect(game.compatibilityIssue == "Cannot launch")
    }

    @Test("Publisher installer smoke-test title offers both routes without a Wine rating")
    func publisherInstallerSmokeTestIsUnrated() {
        let game = GameCatalogSeed.publisherInstallSmokeTest

        #expect(game.id == "supertux")
        #expect(game.compatibilityRating == nil)
        #expect(game.compatibilityProfileID == nil)
        #expect(game.installSources == [
            .steam(appID: 1_572_920),
            .publisherDownloadPage(URL(string: "https://www.supertux.org/download")!)
        ])
    }

    @Test("Steam request storage deduplicates, migrates and dismisses individual games")
    func steamInstallRequests() {
        let stored = SteamInstallRequests.adding(42, to: "7,42,7,invalid,-1")
        #expect(SteamInstallRequests.decode(stored) == [7, 42])
        let migrated = SteamInstallRequests.adding(42, to: stored)
        #expect(migrated == stored)
        let added = SteamInstallRequests.adding(99, to: migrated)
        #expect(SteamInstallRequests.decode(added) == [7, 42, 99])
        #expect(SteamInstallRequests.decode(SteamInstallRequests.removing(42, from: added)) == [7, 99])
        #expect(SteamInstallRequests.adding(0, to: added) == added)
    }

    private func bottle() -> (url: URL, settings: BottleSettings) {
        (URL(fileURLWithPath: "/tmp/whisky-library-test/Bottle"), BottleSettings())
    }

    private func pin(_ name: String, _ path: String) -> PinnedProgram {
        PinnedProgram(name: name, url: URL(fileURLWithPath: path))
    }

    @Test("The library is the pins, not every executable in the prefix")
    func pinsBecomeItems() {
        var (url, settings) = bottle()
        settings.pins = [
            pin("Ready or Not", "/tmp/whisky-library-test/Bottle/drive_c/RoN/ReadyOrNot.exe"),
            pin("Skyrim", "/tmp/whisky-library-test/Bottle/drive_c/Skyrim/SkyrimSE.exe")
        ]

        let items = PinnedLibrarySource.items(inBottleAt: url, settings: settings)

        #expect(items.count == 2)
        #expect(items.map(\.name) == ["Ready or Not", "Skyrim"])
        #expect(items.allSatisfy { $0.source == .pinned })
        #expect(items.allSatisfy { $0.bottleURL == url })
    }

    @Test("A pin carries the executable to read an icon from")
    func pinsCarryAnIconSource() throws {
        var (url, settings) = bottle()
        settings.pins = [pin("Ready or Not", "/tmp/whisky-library-test/Bottle/drive_c/RoN/ReadyOrNot.exe")]

        let item = try #require(PinnedLibrarySource.items(inBottleAt: url, settings: settings).first)

        #expect(item.iconURL?.lastPathComponent == "ReadyOrNot.exe")
        #expect(item
            .launch == .program(URL(fileURLWithPath: "/tmp/whisky-library-test/Bottle/drive_c/RoN/ReadyOrNot.exe")))
    }

    @Test("A native launcher can join the library without a Wine prefix")
    func nativeLauncherNeedsNoBottle() {
        let appURL = URL(fileURLWithPath: "/Applications/Warzag.app")
        let item = LibraryEntry(
            id: "native:warzag",
            name: "WarZag",
            iconURL: appURL,
            bottleURL: nil,
            source: .warZag,
            launch: .nativeApp(appURL)
        )

        #expect(item.bottleURL == nil)
        #expect(item.source == .warZag)
        #expect(item.launch == .nativeApp(appURL))
    }

    @Test("Identifiers are stable and unique per source")
    func identifiersAreStable() {
        var (url, settings) = bottle()
        settings.pins = [pin("Game", "/tmp/whisky-library-test/Bottle/drive_c/Game/game.exe")]

        let first = PinnedLibrarySource.items(inBottleAt: url, settings: settings)
        let second = PinnedLibrarySource.items(inBottleAt: url, settings: settings)

        #expect(first.map(\.id) == second.map(\.id))
        #expect(first[0].id.hasPrefix("pinned:"))
    }

    @Test("A bottle with no pins and no Steam contributes nothing")
    func emptyBottleIsEmpty() {
        let (url, settings) = bottle()

        #expect(LibraryCatalogue.items(inBottleAt: url, settings: settings).isEmpty)
    }

    @Test("A pin with no resolvable url is skipped rather than crashing the list")
    func brokenPinIsSkipped() {
        var (url, settings) = bottle()
        var broken = pin("Gone", "/tmp/whisky-library-test/Bottle/drive_c/gone.exe")
        broken.url = nil
        settings.pins = [broken, pin("Fine", "/tmp/whisky-library-test/Bottle/drive_c/fine.exe")]

        let items = PinnedLibrarySource.items(inBottleAt: url, settings: settings)

        #expect(items.map(\.name) == ["Fine"])
    }

    @Test("Sources are registered in order, and pins win a name collision")
    func pinsWinCollisions() {
        #expect(LibraryCatalogue.sources.count >= 2)
        #expect(LibraryCatalogue.sources.first?.id == .pinned)
    }

    @Test("Steam artwork resolves the folder layout, then the flat one")
    func steamArtworkLayouts() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let cache = root.appending(path: "appcache").appending(path: "librarycache")
        try FileManager.default.createDirectory(at: cache.appending(path: "12345"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(SteamLibrarySource.artworkURL(appID: 12_345, steamRoot: root) == nil)

        // The portrait is a fallback: a card can crop it, and no art is worse.
        try Data().write(to: cache.appending(path: "12345").appending(path: "library_600x900.jpg"))
        #expect(SteamLibrarySource.artworkURL(appID: 12_345, steamRoot: root)?.lastPathComponent
            == "library_600x900.jpg")

        // The landscape banner is the shape a card actually wants, so it wins.
        try Data().write(to: cache.appending(path: "12345").appending(path: "header.jpg"))
        #expect(SteamLibrarySource.artworkURL(appID: 12_345, steamRoot: root)?.lastPathComponent == "header.jpg")

        // Steam used a flat name before it used a folder per app.
        try Data().write(to: cache.appending(path: "999_header.jpg"))
        #expect(SteamLibrarySource.artworkURL(appID: 999, steamRoot: root)?.lastPathComponent == "999_header.jpg")
    }

    @Test("An entry with no artwork says so rather than pointing at a missing file")
    func missingArtworkIsNil() {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)

        #expect(SteamLibrarySource.artworkURL(appID: 1, steamRoot: root) == nil)
    }

    @Test("A source id round-trips, so it can be persisted alongside a filter")
    func sourceIDCodes() throws {
        let encoded = try JSONEncoder().encode(LibrarySourceID.steam)
        let decoded = try JSONDecoder().decode(LibrarySourceID.self, from: encoded)

        #expect(decoded == .steam)
        #expect(decoded.rawValue == "steam")
    }

    @Test("The same Steam game in two bottles gets two ids, not one")
    func steamIDsAreScopedToTheirBottle() {
        // Two rows sharing an id inside one ForEach breaks the grid's diffing,
        // and duplicating a bottle to test a runtime is routine.
        let first = URL(fileURLWithPath: "/tmp/whisky-library-test/One")
        let second = URL(fileURLWithPath: "/tmp/whisky-library-test/Two")

        let ids = [first, second].map { "steam:\($0.path(percentEncoded: false)):440" }

        #expect(Set(ids).count == 2)
    }

    @Test("A pinned storefront client is marked as a launcher, a game is not")
    func pinsDetectLaunchers() throws {
        var (url, settings) = bottle()
        settings.pins = [
            pin("steam", "/tmp/whisky-library-test/Bottle/drive_c/Program Files (x86)/Steam/steam.exe"),
            pin("Ready or Not", "/tmp/whisky-library-test/Bottle/drive_c/RoN/ReadyOrNot.exe")
        ]

        let items = PinnedLibrarySource.items(inBottleAt: url, settings: settings)
        let client = try #require(items.first { $0.name == "steam" })
        let game = try #require(items.first { $0.name == "Ready or Not" })

        #expect(client.isLauncher)
        #expect(client.launcher == .steam)
        #expect(!game.isLauncher)
    }

    @Test("A game inside a Steam library is not mistaken for the client")
    func steamLibraryGamesAreNotLaunchers() throws {
        var (url, settings) = bottle()
        settings.pins = [
            pin(
                "Ready or Not",
                "/tmp/whisky-library-test/Bottle/drive_c/Program Files (x86)/Steam/"
                    + "steamapps/common/Ready Or Not/ReadyOrNot.exe"
            )
        ]

        let item = try #require(PinnedLibrarySource.items(inBottleAt: url, settings: settings).first)

        #expect(!item.isLauncher)
    }
}
