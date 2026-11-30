import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var model: BlindersModel

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Blinders").font(.title3.weight(.semibold))
                        Text(model.isOn ? "On" : "Off")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("Blinders", isOn: $model.isOn)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.large)
                }
                .padding(.vertical, 4)
            }

            Section("Turn On and Off") {
                Toggle("Shake the cursor", isOn: $model.shakeEnabled)
                Picker("Shake sensitivity", selection: $model.sensitivity) {
                    ForEach(ShakeSensitivity.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(!model.shakeEnabled)
            }

            Section("Look") {
                Picker("Background", selection: $model.strength) {
                    ForEach(Strength.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Grain", selection: $model.grain) {
                    ForEach(Grain.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(!model.strength.allowsGrain)
                Picker("Fade speed", selection: $model.speed) {
                    ForEach(MotionSpeed.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }

            Section("Always Visible") {
                ForEach(model.alwaysVisible, id: \.self) { id in
                    AlwaysVisibleRow(bundleID: id) {
                        model.alwaysVisible.removeAll { $0 == id }
                    }
                }
                Button("Add App…") { addApps() }
            }

            Section {
                ForEach(ShortcutAction.allCases, id: \.self) { action in
                    LabeledContent(action.title) { ShortcutRecorder(model: model, action: action) }
                }
            } header: {
                Text("Shortcuts")
            } footer: {
                if model.recording != nil {
                    Text("Press the new shortcut. Esc cancels. Delete removes it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Toggle("Open at login", isOn: $model.openAtLogin)
            }
        }
        .pickerStyle(.segmented)
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct ShortcutRecorder: View {
    @ObservedObject var model: BlindersModel
    let action: ShortcutAction

    private var isRecording: Bool { model.recording == action }

    var body: some View {
        HStack(spacing: 6) {
            if model.failedShortcuts.contains(action) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help("macOS didn't accept this shortcut. Try another.")
            }
            if model.shortcuts[action] != nil && !isRecording {
                Button {
                    model.shortcuts.assign(nil, to: action)
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Remove shortcut")
            }
            Button {
                model.recording = isRecording ? nil : action
            } label: {
                Text(isRecording ? "Type shortcut" : (model.shortcuts[action]?.display ?? "None"))
                    .font(.system(.body, design: .rounded).weight(.medium))
                    .foregroundStyle(model.shortcuts[action] == nil && !isRecording ? .secondary : .primary)
                    .frame(minWidth: 110)
            }
            .buttonStyle(.bordered)
            .tint(isRecording ? .accentColor : nil)
        }
    }
}

extension SettingsView {
    func addApps() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        model.addAlwaysVisible(panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier })
    }
}

struct AlwaysVisibleRow: View {
    let bundleID: String
    let remove: () -> Void

    private var appURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }

    var body: some View {
        HStack(spacing: 8) {
            if let url = appURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .frame(width: 20, height: 20)
                Text(FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
            } else {
                Image(systemName: "app.dashed").frame(width: 20, height: 20)
                Text(bundleID).foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: remove) {
                Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Remove")
        }
    }
}
