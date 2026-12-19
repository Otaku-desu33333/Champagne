//
//  SparkleView.swift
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

import Sparkle
import SwiftUI

@MainActor
private func confirmUpdate(_ updater: SPUUpdater) {
    let alert = NSAlert()
    alert.messageText = "Check for Champagne updates?"
    alert.informativeText = "Save your work and close any games, downloads, and other things you want to finish before installing an update. You can cancel now and update later."
    alert.addButton(withTitle: "Continue")
    alert.addButton(withTitle: "Cancel Update")
    if alert.runModal() == .alertFirstButtonReturn { updater.checkForUpdates() }
}

enum SparkleUpdateConfiguration {
    /// Sparkle is usable only when its HTTPS feed and EdDSA public key are set.
    /// A missing key means this build cannot verify updates and must not start
    /// scheduled checks or expose a nonfunctional update command.
    static var isConfigured: Bool {
        guard let feedString = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let feed = URL(string: feedString),
              feed.scheme?.lowercased() == "https",
              feed.host != nil,
              let keyString = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              let keyData = Data(base64Encoded: keyString.trimmingCharacters(in: .whitespacesAndNewlines)),
              keyData.count == 32
        else { return false }
        return true
    }
}

struct SparkleView: View {
    @ObservedObject private var checkForUpdatesViewModel: CheckForUpdatesViewModel
    @ObservedObject private var updaterDelegate = SparkleUpdaterDelegate.shared
    private let updater: SPUUpdater

    init(updater: SPUUpdater) {
        self.updater = updater
        self.checkForUpdatesViewModel = CheckForUpdatesViewModel(updater: updater)
    }

    var body: some View {
        // When a scheduled check has gently flagged an update, relabel the menu
        // item so the deferred update is easy to act on.
        Button(
            updaterDelegate.updateAvailable ? "check.updates.available" : "check.updates",
            action: { confirmUpdate(updater) }
        )
        .disabled(!checkForUpdatesViewModel.canCheckForUpdates)
    }
}

/// An update action shown at the bottom of the sidebar when an update is available.
struct SparkleSidebarButton: View {
    @ObservedObject private var checkForUpdatesViewModel: CheckForUpdatesViewModel
    @ObservedObject private var updaterDelegate = SparkleUpdaterDelegate.shared
    private let updater: SPUUpdater

    init(updater: SPUUpdater) {
        self.updater = updater
        self.checkForUpdatesViewModel = CheckForUpdatesViewModel(updater: updater)
    }

    var body: some View {
        if updaterDelegate.updateAvailable {
            Button(action: { confirmUpdate(updater) }) {
                HStack {
                    Label("Update Available", systemImage: "arrow.down.circle")
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .disabled(!checkForUpdatesViewModel.canCheckForUpdates)
            .buttonStyle(.bordered)
            .tint(ChampagneTheme.accent)
            .accessibilityIdentifier("sidebar.checkForUpdates")
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
        }
    }
}

/// This view model class publishes when new updates can be checked by the user.
/// Main-actor isolated like `SPUUpdater` itself (Sparkle 2.10).
@MainActor
final class CheckForUpdatesViewModel: ObservableObject {
    @Published var canCheckForUpdates = false

    init(updater: SPUUpdater) {
        updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
    }
}
