//
//  SettingsView.swift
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

import SwiftUI
import Sparkle
import WhiskyKit

struct SettingsView: View {
    var updater: SPUUpdater? = nil
    @AppStorage("SUEnableAutomaticChecks") var whiskyUpdate = true
    @AppStorage("killOnTerminate") var killOnTerminate = true
    @AppStorage(SilverPalaceFocusPause.preferenceKey) private var pauseSilverPalaceWhenUnfocused = true
    @AppStorage("showMenuBarExtra") var showMenuBarExtra = false
    @AppStorage(WhiskyWineInstaller.automaticUpdateCheckDefaultsKey) var checkWhiskyWineUpdates = true
    @AppStorage("defaultBottleLocation") var defaultBottleLocation = BottleData.defaultBottleDir
    @AppStorage("preferredTerminal") var preferredTerminal = "terminal"
    @AppStorage(Telemetry.consentDefaultsKey) private var telemetryConsentRaw: String = Telemetry.ConsentState
        .undecided.rawValue

    /// Mirrors the setup-flow opt-in; writing records the explicit choice.
    private var telemetryOptIn: Binding<Bool> {
        Binding(
            get: { telemetryConsentRaw == Telemetry.ConsentState.granted.rawValue },
            set: { Telemetry.setConsent(granted: $0) }
        )
    }

    var body: some View {
        Form {
            Section("settings.general") {
                Toggle("settings.toggle.kill.on.terminate", isOn: $killOnTerminate)
                if !WhiskyApp.usesAppOnlyExperience {
                    Toggle("settings.toggle.menubar", isOn: $showMenuBarExtra)
                        .help("settings.toggle.menubar.help")
                }
                Picker("settings.terminal", selection: $preferredTerminal) {
                    // installedTerminals should always include Terminal.app on macOS,
                    // but fall back to showing just Terminal if somehow empty
                    let terminals = TerminalApp.installedTerminals
                    ForEach(terminals.isEmpty ? [.terminal] : terminals) { terminal in
                        Text(terminal.displayName).tag(terminal.rawValue)
                    }
                }
                if !WhiskyApp.usesAppOnlyExperience {
                    ActionView(
                        text: "settings.path",
                        subtitle: defaultBottleLocation.prettyPath(),
                        actionName: "create.browse"
                    ) {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.allowsMultipleSelection = false
                        panel.canCreateDirectories = true
                        panel.directoryURL = BottleData.containerDir
                        panel.begin { result in
                            if result == .OK, let url = panel.urls.first {
                                defaultBottleLocation = url
                            }
                        }
                    }
                }
            }
            if WhiskyApp.usesAppOnlyExperience {
                Section("Silver Palace") {
                    Toggle(
                        "Pause when Silver Palace loses focus",
                        isOn: $pauseSilverPalaceWhenUnfocused
                    )
                    Text("This freezes the game and audio. Because it also stops network activity, an online session may disconnect.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("settings.updates") {
                if SparkleUpdateConfiguration.isConfigured {
                    if let updater {
                        SparkleView(updater: updater)
                    }
                    Toggle("settings.toggle.whisky.updates", isOn: $whiskyUpdate)
                }
                Toggle("settings.toggle.whiskywine.updates", isOn: $checkWhiskyWineUpdates)
            }
            GPTKSettingsSection()
            if Telemetry.isConfigured {
                Section("settings.privacy") {
                    Toggle("settings.toggle.telemetry", isOn: telemetryOptIn)
                        .help("setup.telemetry.consent.help")
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: ViewWidth.medium)
    }
}

#Preview {
    SettingsView()
}
