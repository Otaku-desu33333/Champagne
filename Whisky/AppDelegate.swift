//
//  AppDelegate.swift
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
import CoreGraphics
import Darwin
import Foundation
import os
import SwiftUI
import WhiskyKit

private let logger = Logger(subsystem: Bundle.champagneBundleIdentifier, category: "AppDelegate")

/// Pauses only Silver Palace's game process after its window has been active once.
///
/// Stopping the game process also freezes its audio and network activity, so an
/// online session can disconnect while another window is focused.
@MainActor
final class SilverPalaceFocusPause {
    static let shared = SilverPalaceFocusPause()
    static let preferenceKey = "pauseSilverPalaceWhenUnfocused"

    private static let pausedProcessIDsKey = "silverPalaceFocusPausedProcessIDs"
    private static let gameExecutable = "silverpalaceclient-win64-shipping.exe"

    private struct Snapshot: Sendable {
        let gameProcessIDs: [Int32]
        let frontmostProcessID: Int32?
        let topWindowProcessID: Int32?
        let processScanSucceeded: Bool
    }

    private var monitorTask: Task<Void, Never>?
    private var hasSeenGameFocused = false
    private var pausedProcessIDs: Set<Int32> = []

    private init() {}

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: preferenceKey) as? Bool ?? true
    }

    func startMonitoring() {
        guard monitorTask == nil else { return }
        hasSeenGameFocused = false
        monitorTask = Task { [weak self] in
            while !Task.isCancelled, let self {
                let processTable = await Task.detached(priority: .utility) {
                    Self.readProcessTable()
                }.value
                let snapshot = Self.readSnapshot(processTable: processTable)
                self.update(using: snapshot)
                try? await Task.sleep(for: .seconds(1))
            }
            self?.monitorTask = nil
        }
    }

    /// Resume any process Champagne left stopped if it was force-quit or crashed.
    func resumeStaleProcesses() {
        let snapshot = Self.readSnapshot(processTable: Self.readProcessTable())
        guard snapshot.processScanSucceeded else { return }
        let savedIDs = UserDefaults.standard.array(forKey: Self.pausedProcessIDsKey) as? [Int] ?? []
        let validIDs = Set(savedIDs.map(Int32.init).filter { snapshot.gameProcessIDs.contains($0) })
        resume(validIDs)
        UserDefaults.standard.removeObject(forKey: Self.pausedProcessIDsKey)
    }

    /// Always release our stopped process before Champagne exits or kills a bottle.
    func stopAndResume() {
        monitorTask?.cancel()
        let snapshot = Self.readSnapshot(processTable: Self.readProcessTable())
        guard snapshot.processScanSucceeded else { return }
        resumePausedProcesses(using: Set(snapshot.gameProcessIDs))
        hasSeenGameFocused = false
    }

    private func update(using snapshot: Snapshot) {
        guard snapshot.processScanSucceeded else { return }
        let gameIDs = Set(snapshot.gameProcessIDs)
        pausedProcessIDs.formIntersection(gameIDs)

        guard Self.isEnabled else {
            resumePausedProcesses(using: gameIDs)
            hasSeenGameFocused = false
            return
        }

        guard !gameIDs.isEmpty else {
            resumePausedProcesses(using: [])
            hasSeenGameFocused = false
            return
        }

        let focused = gameIDs.contains(snapshot.frontmostProcessID ?? -1)
            || gameIDs.contains(snapshot.topWindowProcessID ?? -1)
        if focused {
            hasSeenGameFocused = true
            resumePausedProcesses(using: gameIDs)
        } else if hasSeenGameFocused {
            pause(gameIDs)
        }
    }

    private func pause(_ processIDs: Set<Int32>) {
        for processID in processIDs where !pausedProcessIDs.contains(processID) {
            guard Darwin.kill(processID, SIGSTOP) == 0 else { continue }
            pausedProcessIDs.insert(processID)
        }
        persistPausedProcessIDs()
    }

    private func resumePausedProcesses(using validProcessIDs: Set<Int32>) {
        resume(pausedProcessIDs.intersection(validProcessIDs))
        pausedProcessIDs.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.pausedProcessIDsKey)
    }

    private func resume(_ processIDs: Set<Int32>) {
        for processID in processIDs {
            _ = Darwin.kill(processID, SIGCONT)
        }
    }

    private func persistPausedProcessIDs() {
        UserDefaults.standard.set(pausedProcessIDs.map(Int.init), forKey: Self.pausedProcessIDsKey)
    }

    private static func readSnapshot(processTable: ProcessTable) -> Snapshot {
        let gameIDs = processTable.processes.compactMap { processID, command in
            command.localizedCaseInsensitiveContains(gameExecutable) ? processID : nil
        }

        let frontmostProcessID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let topWindowProcessID = windows.first { window in
            (window[kCGWindowLayer as String] as? Int ?? -1) == 0
                && (window[kCGWindowAlpha as String] as? Double ?? 0) > 0.01
        }?[kCGWindowOwnerPID as String] as? Int32

        return Snapshot(
            gameProcessIDs: gameIDs,
            frontmostProcessID: frontmostProcessID,
            topWindowProcessID: topWindowProcessID,
            processScanSucceeded: processTable.succeeded
        )
    }

    private struct ProcessTable: Sendable {
        let processes: [(Int32, String)]
        let succeeded: Bool
    }

    private nonisolated static func readProcessTable() -> ProcessTable {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "pid=,command="]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8) else {
                return ProcessTable(processes: [], succeeded: false)
            }

            let parsed: [(Int32, String)] = text.split(whereSeparator: \.isNewline).compactMap { rawLine -> (Int32, String)? in
                let line = rawLine.drop(while: \.isWhitespace)
                guard let separator = line.firstIndex(where: \.isWhitespace),
                      let processID = Int32(line[..<separator]) else { return nil }
                return (processID, String(line[separator...]).trimmingCharacters(in: .whitespaces))
            }
            return ProcessTable(processes: parsed, succeeded: true)
        } catch {
            logger.error("Could not inspect Silver Palace process focus: \(error.localizedDescription)")
            return ProcessTable(processes: [], succeeded: false)
        }
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    @AppStorage("hasShownMoveToApplicationsAlert") private var hasShownMoveToApplicationsAlert = false

    func application(_ application: NSApplication, open urls: [URL]) {
        // Test if automatic window tabbing is enabled
        // as it is disabled when ContentView appears
        if NSWindow.allowsAutomaticWindowTabbing, let url = urls.first {
            // Reopen the file after Whisky has been opened
            // so that the `onOpenURL` handler is actually called
            NSWorkspace.shared.open(url)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        SilverPalaceFocusPause.shared.resumeStaleProcesses()

        if !hasShownMoveToApplicationsAlert, !AppDelegate.insideAppsFolder {
            DispatchQueue.main.asyncAfter(deadline: .now()) {
                NSApp.activate(ignoringOtherApps: true)
                self.showAlertOnFirstLaunch()
                self.hasShownMoveToApplicationsAlert = true
            }
        }

        // Background cleanup of orphaned temp files from previous sessions
        Task.detached {
            await TempFileTracker.shared.cleanupOldFiles(olderThan: 24 * 60 * 60)
        }

        // Startup orphan process detection
        // Probe each known bottle's wineserver to detect processes from previous sessions
        Task {
            // Wait for bottles to load (BottleVM needs time to initialize)
            try? await Task.sleep(for: .seconds(2))
            await self.sweepOrphanProcesses()
        }
    }

    /// The "Terminate Wine processes when Whisky closes" setting.
    ///
    /// Read as an optional: the Settings toggle is an `@AppStorage` that
    /// defaults to on without ever writing the key, and `bool(forKey:)`
    /// reports an absent key as off, which silently disabled kill-on-quit
    /// for anyone who never touched the toggle.
    static var killOnTerminate: Bool {
        UserDefaults.standard.object(forKey: "killOnTerminate") as? Bool ?? true
    }

    func applicationWillTerminate(_ notification: Notification) {
        SilverPalaceFocusPause.shared.stopAndResume()

        let globalKill = Self.killOnTerminate

        // Per-bottle kill-on-quit with policy overrides
        for bottle in BottleVM.shared.bottles {
            let bottlePolicy = bottle.settings.killOnQuit
            let shouldKill: Bool = switch bottlePolicy {
            case .inherit:
                globalKill
            case .alwaysKill:
                true
            case .neverKill:
                false
            }

            if shouldKill {
                // Synchronous: the app exits when this delegate returns.
                Wine.killBottleAndWait(bottle: bottle)
                ProcessRegistry.shared.clearRegistry(for: bottle.url)
                logger.info(
                    "Killing bottle '\(bottle.settings.name)' on quit (policy: \(String(describing: bottlePolicy)))"
                )
            }
        }

        // Synchronous best-effort temp file cleanup (cannot await in applicationWillTerminate)
        let trackedFiles = TempFileTracker.shared.getAllTrackedFiles()
        for (fileURL, _) in trackedFiles {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // When the user opts into the menu-bar extra, keep Whisky running after
        // the window closes so it stays reachable from the menu bar (and Wine
        // processes keep running). Otherwise quit on last window close, as usual.
        !UserDefaults.standard.bool(forKey: "showMenuBarExtra")
    }

    // MARK: - Dock Menu

    /// The pin behind a Dock menu item.
    private final class DockPin: NSObject {
        let bottleURL: URL
        let pinURL: URL

        init(bottleURL: URL, pinURL: URL) {
            self.bottleURL = bottleURL
            self.pinURL = pinURL
        }
    }

    /// Right-clicking Whisky in the Dock lists the pinned games, launchable
    /// without the main window.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let entries = QuickLaunch.availablePins()
        guard !entries.isEmpty else { return nil }

        let menu = NSMenu()
        let bottleCount = Set(entries.map(\.bottle.url)).count
        for entry in entries.prefix(10) {
            guard let pinURL = entry.pin.url else { continue }
            let title = bottleCount > 1
                ? "\(entry.pin.name) (\(entry.bottle.settings.name))"
                : entry.pin.name
            let item = NSMenuItem(
                title: title, action: #selector(launchDockPin(_:)), keyEquivalent: ""
            )
            item.target = self
            item.representedObject = DockPin(bottleURL: entry.bottle.url, pinURL: pinURL)
            menu.addItem(item)
        }
        return menu
    }

    @MainActor @objc private func launchDockPin(_ sender: NSMenuItem) {
        guard let ref = sender.representedObject as? DockPin,
              let bottle = BottleVM.shared.bottles.first(where: { $0.url == ref.bottleURL }),
              let pin = bottle.settings.pins.first(where: { $0.url == ref.pinURL })
        else { return }
        QuickLaunch.launch(pin: pin, in: bottle)
    }

    private static var appUrl: URL? {
        Bundle.main.resourceURL?.deletingLastPathComponent().deletingLastPathComponent()
    }

    private static let expectedUrl = URL(fileURLWithPath: "/Applications/Champagne.app")

    private static var insideAppsFolder: Bool {
        if let url = appUrl {
            return url.path.contains("Xcode") || url.path.contains(expectedUrl.path)
        }
        return false
    }

    @MainActor
    private func sweepOrphanProcesses() async {
        var cleanedCount = 0

        for bottle in BottleVM.shared.bottles {
            let isRunning = await Wine.isWineserverRunning(for: bottle)
            guard isRunning else { continue }

            let bottleName = bottle.settings.name
            let policy = bottle.settings.killOnQuit
            let globalKill = Self.killOnTerminate
            let shouldAutoClean: Bool = switch policy {
            case .inherit: globalKill
            case .alwaysKill: true
            case .neverKill: false
            }

            if shouldAutoClean {
                // Auto-clean orphans per kill-on-quit policy
                Wine.killBottle(bottle: bottle)
                cleanedCount += 1
                logger.info(
                    "Auto-cleaned orphan processes in bottle '\(bottleName)' (kill-on-quit policy active)"
                )
            } else {
                // Flag only -- do NOT auto-clean
                logger.info(
                    "Detected orphan Wine processes in bottle '\(bottleName)' (flagged, not auto-cleaned)"
                )
            }
        }

        // Post notification for cleaned orphans (toast display in ContentView)
        if cleanedCount > 0 {
            NotificationCenter.default.post(
                name: .zombieProcessesCleaned,
                object: nil,
                userInfo: ["count": cleanedCount]
            )
        }
    }

    @MainActor
    private func showAlertOnFirstLaunch() {
        let alert = NSAlert()
        alert.messageText = String(localized: "showAlertOnFirstLaunch.messageText")
        alert.informativeText = String(localized: "showAlertOnFirstLaunch.informativeText")
        alert.addButton(withTitle: String(localized: "showAlertOnFirstLaunch.button.moveToApplications"))
        alert.addButton(withTitle: String(localized: "showAlertOnFirstLaunch.button.dontMove"))

        let response = alert.runModal()

        if response == .alertFirstButtonReturn {
            let appURL = Bundle.main.bundleURL

            do {
                _ = try FileManager.default.replaceItemAt(AppDelegate.expectedUrl, withItemAt: appURL)
                NSWorkspace.shared.open(AppDelegate.expectedUrl)
            } catch {
                logger.error("Failed to move the app: \(error.localizedDescription)")
            }
        }
    }
}

extension Notification.Name {
    /// Posted when orphaned Wine processes are cleaned up at launch.
    /// Contains userInfo key "count" (Int) with the number of processes killed.
    static let zombieProcessesCleaned = Notification.Name("zombieProcessesCleaned")
}
