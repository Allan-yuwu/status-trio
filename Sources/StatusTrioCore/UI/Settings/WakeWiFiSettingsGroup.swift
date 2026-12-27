import SwiftUI

struct WakeWiFiSettingsGroup: View {
    @ObservedObject var store: SettingsStore
    let access: WiFiNameAccess
    @EnvironmentObject private var localization: Localization
    @State private var names: [String] = []
    @State private var revision = 0
    @State private var loading = false
    @State private var hotspotPassword = ""
    @State private var passwordSaved = false

    private var selection: WakeWiFiSelection { store.wakeWiFiSelection }
    private var authorized: Bool { access == .authorized }
    private var namesByID: [String: String] {
        Dictionary(uniqueKeysWithValues: names.map { (WakeWiFiSelection.id(for: $0), $0) })
    }

    var body: some View {
        SettingsGroup(localization.string(.wakeWiFiTitle)) {
            SettingsToggleRow(
                symbol: "wifi", tint: .blue,
                title: localization.string(.wakeWiFiEnabled),
                subtitle: localization.string(.wakeWiFiDescription),
                isOn: $store.wakeWiFiEnabled
            )
            if authorized {
                SettingsDivider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(localization.string(.wakeWiFiPriority)).font(.headline)
                        Spacer()
                        Button { revision += 1 } label: {
                            Label(localization.string(.wifiRefresh), systemImage: "arrow.clockwise")
                        }.disabled(loading)
                    }
                    ForEach(selection.preferred, id: \.self) { id in
                        HStack {
                            Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                            Text(verbatim: namesByID[id] ?? localization.string(.wifiValueUnavailable))
                            Spacer()
                            Button { store.wakeWiFiSelection.preferred.removeAll { $0 == id } } label: {
                                Image(systemName: "minus.circle")
                            }.buttonStyle(.borderless).accessibilityLabel(localization.string(.settingsLocalPluginsRemove))
                        }
                        .contentShape(Rectangle())
                        .draggable(id)
                        .dropDestination(for: String.self) { items, _ in
                            guard let source = items.first, selection.preferred.contains(source) else { return false }
                            store.wakeWiFiSelection.move(source, to: id)
                            return true
                        }
                    }
                    let available = names.filter { !selection.order.contains(WakeWiFiSelection.id(for: $0)) }
                    Menu(localization.string(.wakeWiFiAdd)) {
                        ForEach(available, id: \.self) { name in
                            Button { store.wakeWiFiSelection.add(WakeWiFiSelection.id(for: name)) } label: {
                                Text(verbatim: name)
                            }
                        }
                    }.disabled(available.isEmpty)
                    if names.isEmpty && !loading {
                        Text(localization.string(.wakeWiFiEmpty)).font(.caption).foregroundStyle(.secondary)
                    }
                    Picker(localization.string(.wakeWiFiHotspot), selection: Binding(
                        get: { selection.hotspot ?? "" },
                        set: { store.wakeWiFiSelection.setHotspot($0.isEmpty ? nil : $0) }
                    )) {
                        Text(localization.string(.settingsShortcutNotSet)).tag("")
                        if let id = selection.hotspot, namesByID[id] == nil {
                            Text(localization.string(.wifiValueUnavailable)).tag(id)
                        }
                        ForEach(names, id: \.self) { name in
                            Text(verbatim: name).tag(WakeWiFiSelection.id(for: name))
                        }
                    }
                    if let hotspotName = namesByID[selection.hotspot ?? ""] {
                        VStack(alignment: .leading, spacing: 6) {
                            SecureField(localization.string(.wakeWiFiHotspotPassword), text: $hotspotPassword)
                                .textFieldStyle(.roundedBorder)
                                .task(id: hotspotName) {
                                    hotspotPassword = WiFiHotspotPasswordStore.password(for: hotspotName) ?? ""
                                }
                            HStack {
                                Button(localization.string(.wakeWiFiHotspotPasswordSave)) {
                                    passwordSaved = WiFiHotspotPasswordStore.setPassword(hotspotPassword, for: hotspotName)
                                }
                                if passwordSaved {
                                    Text(localization.string(.wakeWiFiHotspotPasswordSaved))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(localization.string(.wakeWiFiHotspotPasswordNote))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .onChange(of: hotspotName) { _ in passwordSaved = false }
                    }
                    Text(localization.string(.wakeWiFiHandoffNote))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }.padding(12)
            }
        }
        .task(id: "\(authorized)-\(revision)") {
            names = []
            guard authorized else { loading = false; return }
            loading = true
            let fetched = await MacWakeWiFiRadio().knownNames()
            guard !Task.isCancelled else { return }
            names = fetched
            loading = false
        }
    }
}
