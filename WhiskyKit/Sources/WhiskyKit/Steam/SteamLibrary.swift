//
//  SteamLibrary.swift
//  WhiskyKit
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

/// A fully installed Steam game discovered inside a Wine bottle.
public struct SteamGame: Identifiable, Equatable, Sendable {
    public var id: Int { appId }
    /// The Steam App ID.
    public let appId: Int
    /// The display name from the manifest.
    public let name: String
    /// The resolved absolute URL of the game's install directory.
    public let installURL: URL
    /// The full parsed manifest.
    public let manifest: SteamAppManifest
}

/// Discovers a Windows Steam installation inside a Wine bottle and
/// enumerates its installed games across all configured library folders.
public enum SteamLibrary {
    /// Steam can discard a launch-time install command while it waits for
    /// sign-in. Compare the latest successful logon before and after opening
    /// the client so the pending command can be resent once after sign-in.
    public static func latestSuccessfulLogon(steamRoot: URL) -> String? {
        let log = steamRoot.appending(path: "logs/connection_log.txt")
        guard let file = try? FileHandle(forReadingFrom: log) else { return nil }
        defer { try? file.close() }
        let bytes = 64 * 1024
        do {
            let end = try file.seekToEnd()
            try file.seek(toOffset: end - min(end, UInt64(bytes)))
            guard let tail = try file.read(upToCount: bytes) else { return nil }
            return String(decoding: tail, as: UTF8.self)
                .split(whereSeparator: \.isNewline)
                .last {
                    $0.contains("[Logged On,")
                        && $0.contains("RecvMsgClientLogOnResponse() : processing complete")
                }
                // Keep the timestamp without exposing the account or log text.
                .map { String($0.prefix(while: { $0 != "]" })) }
        } catch {
            return nil
        }
    }

    /// A snapshot of Steam's own install record. Missing or unreadable records
    /// return nil; they do not prove that Steam rejected an install request.
    public struct InstallProgress: Equatable, Sendable {
        public let installed: Bool
        public let downloadedBytes: UInt64?
        public let totalBytes: UInt64?
    }

    public static func installProgress(appID: Int, bottleURL: URL) -> InstallProgress? {
        guard appID > 0, let steamRoot = detectInstall(bottleURL: bottleURL) else { return nil }
        var pending: InstallProgress?
        for root in libraryRoots(steamRoot: steamRoot, bottleURL: bottleURL) {
            let steamApps = root.appending(path: "steamapps")
            let file = steamApps.appending(path: "appmanifest_\(appID).acf")
            guard let text = try? String(contentsOf: file, encoding: .utf8),
                  let parsed = try? VDFParser.parse(text),
                  let state = parsed["appstate"]?.objectValue,
                  state["appid"]?.intValue == appID,
                  let manifest = SteamAppManifest(text: text)
            else { continue }
            let directory = steamApps.appending(path: "common").appending(path: manifest.installDir)
            var isDirectory: ObjCBool = false
            let installed = manifest.isFullyInstalled && isSafePathComponent(manifest.installDir)
                && FileManager.default.fileExists(atPath: directory.path(percentEncoded: false), isDirectory: &isDirectory)
                && isDirectory.boolValue
            let downloaded = state["bytesdownloaded"]?.stringValue.flatMap(UInt64.init)
            let total = state["bytestodownload"]?.stringValue.flatMap(UInt64.init)
            let progress = InstallProgress(installed: installed, downloadedBytes: downloaded, totalBytes: total)
            if installed { return progress }
            if pending == nil { pending = progress }
        }
        return pending
    }

    /// Candidate Steam install locations under `drive_c`.
    private static let installCandidates = [
        "Program Files (x86)/Steam",
        "Program Files/Steam"
    ]

    /// App IDs Steam installs as shared runtime payloads rather than games.
    /// They appear as ordinary manifests but have nothing to launch.
    static let nonGameAppIds: Set<Int> = [
        228_980, // Steamworks Common Redistributables
        1_070_560, // Steam Linux Runtime 1.0 (soldier)
        1_391_110, // Steam Linux Runtime 2.0 (soldier)
        1_628_350 // Steam Linux Runtime 3.0 (sniper)
    ]

    /// Locates the Steam installation inside a bottle.
    ///
    /// - Parameter bottleURL: The root URL of the Wine bottle.
    /// - Returns: The Steam root directory (the one containing `steam.exe`),
    ///   or `nil` if no install is found.
    public static func detectInstall(bottleURL: URL) -> URL? {
        for candidate in installCandidates {
            let root = bottleURL.appending(path: "drive_c").appending(path: candidate)
            let steamExe = root.appending(path: "steam.exe")
            if FileManager.default.fileExists(atPath: steamExe.path(percentEncoded: false)) {
                return root
            }
        }
        return nil
    }

    /// Enumerates fully installed games across every Steam library in the bottle.
    ///
    /// Reads `libraryfolders.vdf` for configured library locations (mapping
    /// Windows paths through the prefix), scans each library's
    /// `steamapps/appmanifest_*.acf`, keeps fully installed games whose
    /// install directory actually exists, and de-duplicates by App ID.
    ///
    /// - Parameter bottleURL: The root URL of the Wine bottle.
    /// - Returns: Installed games sorted by name, empty if Steam isn't installed.
    public static func enumerate(bottleURL: URL) -> [SteamGame] {
        guard let steamRoot = detectInstall(bottleURL: bottleURL) else { return [] }

        let roots = libraryRoots(steamRoot: steamRoot, bottleURL: bottleURL)
        let revision = revision(of: roots)
        if let cached = cache.games(forBottleAt: bottleURL, revision: revision) {
            return cached
        }

        var byAppId: [Int: SteamGame] = [:]
        for library in roots {
            for game in games(inLibrary: library) where byAppId[game.appId] == nil {
                byAppId[game.appId] = game
            }
        }

        let sorted = byAppId.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        cache.store(sorted, forBottleAt: bottleURL, revision: revision)
        return sorted
    }

    /// A stamp that changes whenever a library's contents could have.
    ///
    /// Include manifest metadata: Steam can complete a download by rewriting an
    /// existing manifest without changing the parent directory's timestamp.
    private static func revision(of libraries: [URL]) -> [String] {
        libraries.map { library in
            let steamapps = library.appending(path: "steamapps")
            let modified = try? steamapps.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate
            let commonModified = try? steamapps.appending(path: "common")
                .resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let files = (try? FileManager.default.contentsOfDirectory(
                at: steamapps, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
            )) ?? []
            let manifests = files.filter {
                $0.lastPathComponent.hasPrefix("appmanifest_") && $0.pathExtension == "acf"
            }.sorted { $0.lastPathComponent < $1.lastPathComponent }.map { url in
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                return "\(url.lastPathComponent):\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0):\(values?.fileSize ?? 0)"
            }
            return "\(steamapps.path(percentEncoded: false))@\(modified?.timeIntervalSince1970 ?? 0):\(commonModified?.timeIntervalSince1970 ?? 0)|\(manifests.joined(separator: "|"))"
        }
    }

    private static let cache = EnumerationCache()

    /// Remembers the last enumeration per bottle, valid while its libraries
    /// have not been written to.
    private final class EnumerationCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [URL: (revision: [String], games: [SteamGame])] = [:]

        func games(forBottleAt url: URL, revision: [String]) -> [SteamGame]? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = entries[url], entry.revision == revision else { return nil }
            return entry.games
        }

        func store(_ games: [SteamGame], forBottleAt url: URL, revision: [String]) {
            lock.lock()
            defer { lock.unlock() }
            entries[url] = (revision, games)
        }
    }

    /// The Steam root plus every existing library folder referenced by
    /// `libraryfolders.vdf` (checked in its current `config/` home and its
    /// legacy `steamapps/` location).
    static func libraryRoots(steamRoot: URL, bottleURL: URL) -> [URL] {
        var roots = [steamRoot]
        var seen: Set<String> = [steamRoot.standardizedFileURL.path]

        let vdfCandidates = [
            steamRoot.appending(path: "config").appending(path: "libraryfolders.vdf"),
            steamRoot.appending(path: "steamapps").appending(path: "libraryfolders.vdf")
        ]

        for vdfURL in vdfCandidates {
            guard let text = try? String(contentsOf: vdfURL, encoding: .utf8),
                  let root = try? VDFParser.parse(text),
                  let folders = root["libraryfolders"]?.objectValue
            else { continue }

            for value in folders.values {
                guard let windowsPath = value.objectValue?["path"]?.stringValue,
                      let mapped = mapWindowsPath(windowsPath, bottleURL: bottleURL)
                else { continue }

                let standardized = mapped.standardizedFileURL.path
                var isDirectory: ObjCBool = false
                if !seen.contains(standardized),
                   FileManager.default.fileExists(
                       atPath: mapped.path(percentEncoded: false),
                       isDirectory: &isDirectory
                   ),
                   isDirectory.boolValue {
                    seen.insert(standardized)
                    roots.append(mapped)
                }
            }
        }

        return roots
    }

    /// Whether `component` is a plain name safe to join onto a trusted root.
    ///
    /// Manifest and VDF contents are not trusted input (spoofed
    /// `appmanifest_*.acf` files are common in the repack ecosystem) and
    /// `URL.appending(path:)` does not collapse `..`, so an unchecked component
    /// escapes the library and reaches the games list, the running-state
    /// matcher, and the executable set handed to taskkill.
    static func isSafePathComponent(_ component: String) -> Bool {
        guard !component.isEmpty, component != ".", component != ".." else { return false }
        return !component.contains("/") && !component.contains("\\") && !component.contains("\0")
    }

    /// Maps a Windows path from a VDF file (`D:\\SteamLibrary`) to its
    /// location inside the prefix: `drive_c` for the C drive, the
    /// `dosdevices/<letter>:` symlink for everything else.
    ///
    /// Returns `nil` when any component would escape the prefix.
    static func mapWindowsPath(_ windowsPath: String, bottleURL: URL) -> URL? {
        let normalized = windowsPath.replacingOccurrences(of: "\\", with: "/")
        guard normalized.count >= 2 else { return nil }

        let driveLetter = normalized.prefix(1).lowercased()
        guard normalized[normalized.index(normalized.startIndex, offsetBy: 1)] == ":",
              driveLetter.first?.isLetter == true
        else { return nil }

        let rest = String(normalized.dropFirst(2)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let components = rest.split(separator: "/").map(String.init)
        guard components.allSatisfy(isSafePathComponent) else { return nil }

        let base: URL = if driveLetter == "c" {
            bottleURL.appending(path: "drive_c")
        } else {
            bottleURL.appending(path: "dosdevices").appending(path: "\(driveLetter):")
        }

        return components.reduce(base) { $0.appending(path: $1) }
    }

    /// Fully installed games in one library root whose install directory exists.
    private static func games(inLibrary library: URL) -> [SteamGame] {
        let steamApps = library.appending(path: "steamapps")
        guard let contents = try? FileManager.default.contentsOfDirectory(
            atPath: steamApps.path(percentEncoded: false)
        )
        else { return [] }

        var found: [SteamGame] = []
        for filename in contents where filename.hasPrefix("appmanifest_") && filename.hasSuffix(".acf") {
            guard let manifest = SteamAppManifest(contentsOf: steamApps.appending(path: filename)),
                  manifest.isFullyInstalled,
                  isSafePathComponent(manifest.installDir),
                  !nonGameAppIds.contains(manifest.appId)
            else { continue }

            let installURL = steamApps.appending(path: "common").appending(path: manifest.installDir)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(
                atPath: installURL.path(percentEncoded: false), isDirectory: &isDirectory
            ), isDirectory.boolValue
            else { continue }

            found.append(SteamGame(
                appId: manifest.appId,
                name: manifest.name,
                installURL: installURL,
                manifest: manifest
            ))
        }
        return found
    }

    /// Executables at the install root and one directory deep.
    public static func executableURLs(under installURL: URL) -> [URL] {
        let fileManager = FileManager.default
        var executables: [URL] = []
        var subdirectories: [URL] = []

        let top = (try? fileManager.contentsOfDirectory(
            at: installURL, includingPropertiesForKeys: [.isDirectoryKey]
        )) ?? []
        for item in top {
            if item.pathExtension.lowercased() == "exe" {
                executables.append(item)
            } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                subdirectories.append(item)
            }
        }
        for directory in subdirectories {
            let items = (try? fileManager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil
            )) ?? []
            executables.append(contentsOf: items.filter { $0.pathExtension.lowercased() == "exe" })
        }
        return executables
    }

    /// Lowercased executable names at the install root and one directory
    /// deep. Used to match a game's processes in the bottle's task list.
    public static func executableNames(under installURL: URL) -> Set<String> {
        Set(executableURLs(under: installURL).map { $0.lastPathComponent.lowercased() })
    }

    /// Picks the overrides a library launch should carry from the game's
    /// executables' persisted settings: the shallowest one that has any, ties
    /// broken by name so the pick does not move between scans.
    ///
    /// Steam games surface as ordinary Programs, so a user can tune one in the
    /// Programs tab, and those settings have to survive the Play button.
    public static func preferredOverrides(among candidates: [ProgramOverrideCandidate]) -> ProgramOverrides? {
        candidates
            .filter { !$0.overrides.isEmpty }
            .min { lhs, rhs in
                let left = lhs.url.pathComponents.count
                let right = rhs.url.pathComponents.count
                guard left == right else { return left < right }
                return lhs.url.lastPathComponent
                    .localizedCaseInsensitiveCompare(rhs.url.lastPathComponent) == .orderedAscending
            }?
            .overrides
    }
}

/// One executable's persisted overrides, for ``SteamLibrary/preferredOverrides(among:)``.
public struct ProgramOverrideCandidate: Equatable, Sendable {
    public let url: URL
    public let overrides: ProgramOverrides

    public init(url: URL, overrides: ProgramOverrides) {
        self.url = url
        self.overrides = overrides
    }
}
