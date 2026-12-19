//
//  LibraryCard.swift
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

/// Where an entry is in a launch.
enum LibraryEntryState: Equatable {
    /// Not started, or started and already exited.
    case idle
    /// Whisky has been asked to start it and Wine has not put a window up yet.
    case launching
    /// It has a process of its own in ``ProcessRegistry``.
    case running
}

/// One library entry with its icon, title, and launch status.
///
/// Landscape rather than the portrait box art other launchers use, because they
/// download 600x900 posters and we have a 32 to 256px icon out of the
/// executable. Stretching an icon into a poster looks broken; a wide card is the
/// shape an icon and a name actually want, and it leaves the icon at its native
/// size where it stays crisp.
struct LibraryCard: View {
    let item: LibraryEntry
    /// Only shown when there is more than one bottle, since with a single bottle
    /// the prefix is plumbing and naming it on every card is noise.
    let bottleName: String?
    let lastPlayed: Date?
    let playtime: TimeInterval
    let state: LibraryEntryState
    let launch: () -> Void
    let close: () -> Void

    @State private var icon: Image?
    @State private var isHovering = false
    @FocusState private var isFocused: Bool

    static let height: CGFloat = 132

    /// A launcher is named by what it is. A pin takes its name from the
    /// executable, which is how the Steam client ends up on screen as "steam".
    private var title: String { item.launcher?.displayName ?? item.name }

    var body: some View {
        Button(action: { if state == .idle { launch() } }) {
            card
        }
        .buttonStyle(.plain)
        .focusable()
        .focused($isFocused)
        // The system ring is a rectangle around the button's frame, so on a
        // rounded card it draws a second, squarer outline outside the one below
        // that follows the card's own shape.
        .focusEffectDisabled()
        .onKeyPress(.return) {
            if state == .idle { launch() }
            return .handled
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.16)) { isHovering = hovering }
        }
        .task(id: item.id) {
            await loadIcon()
        }
        .accessibilityLabel(title)
        .accessibilityValue(Text(subtitle))
        .accessibilityHint(Text("library.card.hint"))
        .overlay(alignment: .topTrailing) {
            if state == .running {
                Button(action: close) {
                    Label("Close", systemImage: "stop.fill")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .cardGlass(Capsule(), interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close \(title)")
                .padding(14)
            }
        }
    }

    /// Hover is a mouse-only signal, so anything shown only on hover does not
    /// exist for somebody on the keyboard.
    private var isActive: Bool { isHovering || isFocused }

    private var card: some View {
        ZStack(alignment: .topLeading) {
            ChampagneTheme.cardSurface

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    iconView
                    Spacer()
                    statusView
                }
                Spacer(minLength: 8)
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                    // Tail, not middle: a game's name is recognisable from its
                    // start, and "The Elder Scro...Special Edition" reads worse
                    // than losing the edition suffix.
                    .truncationMode(.tail)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(14)
        }
        .frame(height: Self.height)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isActive ? ChampagneTheme.accent.opacity(0.62) : .white.opacity(0.08),
                    lineWidth: isActive ? 1.5 : 1
                )
        }
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(ChampagneTheme.accent, lineWidth: 2)
            }
        }
        .shadow(color: .black.opacity(isActive ? 0.28 : 0.16), radius: isActive ? 10 : 5, y: 3)
        .scaleEffect(isActive ? 1.015 : 1)
    }

    /// The top-right corner: what it is doing, or the offer to start it.
    @ViewBuilder
    private var statusView: some View {
        switch state {
        case .launching:
            ProgressView()
                .controlSize(.small)
                .frame(width: 30, height: 30)
                .cardGlass(.circle)
                .help("library.card.launching")
        case .running:
            EmptyView()
        case .idle:
            Label("Play", systemImage: "play.fill")
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .cardGlass(Capsule(), interactive: isActive)
        }
    }

    @ViewBuilder
    private var iconView: some View {
        if let icon {
            icon
                .resizable()
                .scaledToFit()
                .frame(width: 44, height: 44)
                .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
        } else {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.white.opacity(0.12))
                .frame(width: 44, height: 44)
        }
    }

    /// Source first when it is not a pin, because "Steam" tells you why an entry
    /// is here at all, and a pin needs no explanation.
    private var subtitle: String {
        var parts: [String] = []
        if item.isLauncher {
            parts.append(String(localized: "library.card.launcher"))
        }
        if item.source == .steam {
            parts.append(String(localized: "library.source.steam"))
        }
        if item.source == .warZag {
            parts.append(String(localized: "library.card.launcher"))
        } else if item.source == .yaagl {
            parts.append("YAAGL")
        } else {
            if playtime >= 60 {
                let duration = Duration.seconds(playtime).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
                parts.append(String(localized: "\(duration) played"))
            } else if let lastPlayed {
                parts.append(lastPlayed.formatted(.relative(presentation: .named)))
            } else {
                parts.append(String(localized: "library.card.neverRun"))
            }
        }
        if let bottleName {
            parts.append(bottleName)
        }
        return parts.joined(separator: " · ")
    }

    /// Load the game icon, falling back to cached Steam artwork.
    private func loadIcon() async {
        if case let .nativeApp(appURL) = item.launch {
            icon = Image(nsImage: NSWorkspace.shared.icon(forFile: appURL.path()))
            return
        }
        if let iconURL = item.iconURL {
            if iconURL.pathExtension.lowercased() == "exe" {
                let sampled = await IconCache.shared.sampledIcon(for: iconURL)
                icon = Image(nsImage: sampled.image)
            } else if let sampled = await IconCache.shared.sampledArtwork(for: iconURL) {
                icon = Image(nsImage: sampled.image)
            }
        } else if let artworkURL = item.artworkURL,
                  let sampled = await IconCache.shared.sampledArtwork(for: artworkURL) {
            icon = Image(nsImage: sampled.image)
        }
    }
}

private extension View {
    /// Liquid Glass where the system has it, a plain material where it does not.
    /// The affordance matters more than the material, so the older path is a
    /// real control rather than nothing.
    @ViewBuilder
    func cardGlass(_ shape: some Shape, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(.thinMaterial, in: shape)
        }
    }
}
