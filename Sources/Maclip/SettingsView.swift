import SwiftUI
import MaclipCore
import KeyboardShortcuts
import ServiceManagement

struct SettingsView: View {
    @ObservedObject var appDelegate: AppDelegate
    @AppStorage("maxStorageMB", store: AppPreferences.defaults) private var maxStorageMB: Int = 500
    @AppStorage("autoPaste", store: AppPreferences.defaults) private var autoPaste: Bool = true
    @AppStorage("launchAtLogin", store: AppPreferences.defaults) private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section {
                KeyboardShortcuts.Recorder(L10n.s("settings.hotkey"), name: .toggleSearchPanel)

                VStack(alignment: .leading, spacing: 4) {
                    Toggle(L10n.s("settings.autoPaste"), isOn: $autoPaste)
                        .onChange(of: autoPaste) { oldValue, newValue in
                            appDelegate.autoPasteSettingChanged(from: oldValue, to: newValue)
                        }
                    if autoPaste && !appDelegate.accessibilityTrusted {
                        HStack(spacing: 8) {
                            Text(L10n.s("settings.accessibility.required"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button(L10n.s("settings.accessibility.grant")) {
                                appDelegate.accessibility.requestIfNeeded(autoPasteEnabled: true)
                            }
                            .font(.caption)
                        }
                    }
                }

                Toggle(L10n.s("settings.launchAtLogin"), isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        do {
                            if newValue {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            }

            Section {
                Picker(L10n.s("settings.maxStorage"), selection: $maxStorageMB) {
                    Text("200 MB").tag(200)
                    Text("500 MB").tag(500)
                    Text("1 GB").tag(1024)
                    Text("2 GB").tag(2048)
                }
                Text(L10n.s("settings.maxStorage.note"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button(L10n.s("settings.clear")) {
                    appDelegate.clearHistory()
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
    }
}
