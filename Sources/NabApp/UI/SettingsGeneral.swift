import AppKit
import NabCore
import ServiceManagement
import SwiftUI

/// General: how the menu bar icon looks and where videos play.
struct SettingsGeneralSection: View {
    @AppStorage("menubar.iconStyle") private var iconStyle = MenuBarIconStyle.color.rawValue
    @AppStorage("player.target") private var playerTarget = PlayerTarget.nab
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        SettingsSection(title: "General") {
            SettingsGroup {
                SettingsRow(
                    title: "Menu bar icon", detail: "Monochrome follows the menu bar: white on dark, black on light."
                ) {
                    SegmentedPicker(
                        [(MenuBarIconStyle.color.rawValue, "Color"), (MenuBarIconStyle.mono.rawValue, "Monochrome")],
                        selection: $iconStyle)
                }
                SettingsRow(title: "Play videos in", detail: PlayerTarget.detail(playerTarget)) {
                    PlayerTargetPicker(selection: $playerTarget)
                }
                SettingsToggleRow(
                    title: "Open at login", detail: loginError, detailIsError: loginError != nil, isOn: $openAtLogin)
            }
        }
        .onChange(of: openAtLogin) { _, on in setOpenAtLogin(on) }
    }

    private func setOpenAtLogin(_ on: Bool) {
        guard on != (SMAppService.mainApp.status == .enabled) else { return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
            openAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

/// Values of the `player.target` setting.
enum PlayerTarget {
    static let nab = "nab"
    static let browser = "browser"

    static func detail(_ target: String) -> String {
        target == browser
            ? "YouTube opens in your browser, so you watch signed in to your own account."
            : "Videos play inside Nab, next to the transcript and the chat."
    }
}

/// Nab or Browser.
struct PlayerTargetPicker: View {
    @Binding var selection: String

    var body: some View {
        SegmentedPicker([(PlayerTarget.nab, "Nab"), (PlayerTarget.browser, "Browser")], selection: $selection)
    }
}

/// Downloads: the folder photos and clips are saved to.
struct SettingsDownloadsSection: View {
    @AppStorage(MediaFolder.key) private var folderSetting = ""

    private var folder: URL { MediaFolder.resolve(setting: folderSetting) }

    var body: some View {
        SettingsSection(title: "Downloads") {
            SettingsGroup {
                SettingsRow(title: "Save photos and videos to", detail: folder.path(percentEncoded: false)) {
                    HStack(spacing: Space.s) {
                        NabButton("Choose…", action: choose)
                        NabButton("Show in Finder", action: reveal)
                    }
                }
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folderSetting = url.path(percentEncoded: false)
    }

    private func reveal() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
}
