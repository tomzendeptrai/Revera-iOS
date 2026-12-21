// SPDX-License-Identifier: GPL-3.0-only
// Revera Extensions Manager: Installed (with drag/arrow ordering & per-extension settings), Store (index.json repos + .zip URL + local .zip file import), and Activity Log.

import SwiftUI
import UniformTypeIdentifiers

public struct ExtensionsView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var extensions: ExtensionManager
    @Environment(\.dismiss) private var dismiss

    @State private var tab: Int = 0 // 0 Installed, 1 Store, 2 Logs
    @State private var repoInput: String = ""
    @State private var zipURLInput: String = ""
    @State private var showFileImporter: Bool = false
    @State private var statusAlert: String?
    @State private var pendingInstallEntry: (entry: StoreExtensionEntry, repoURL: String)?
    @State private var consentChecked: Bool = false

    public var body: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $tab) {
                Text("Installed (\(extensions.installed.count))").tag(0)
                Text("Store").tag(1)
                Text("Logs").tag(2)
            }
            .pickerStyle(.segmented)
            .padding()

            if tab == 0 {
                installedList
            } else if tab == 1 {
                storeView
            } else {
                logsView
            }
        }
        .background(theme.background.ignoresSafeArea())
        .navigationTitle("Extensions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.zip]) { result in
            switch result {
            case .success(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let data = try Data(contentsOf: url)
                    try extensions.installZipData(data)
                    statusAlert = extensions.lastMessage
                } catch {
                    statusAlert = "Install failed: \(error.localizedDescription)"
                }
            case .failure(let err):
                statusAlert = err.localizedDescription
            }
        }
        .alert("Extensions", isPresented: Binding(get: { statusAlert != nil }, set: { if !$0 { statusAlert = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(statusAlert ?? "")
        }
        .sheet(isPresented: Binding(get: { pendingInstallEntry != nil }, set: { if !$0 { pendingInstallEntry = nil } })) {
            if let pending = pendingInstallEntry {
                installConsentSheet(entry: pending.entry, repoURL: pending.repoURL)
            }
        }
    }

    // MARK: - Installed Tab

    private var installedList: some View {
        List {
            Section {
                Text("Audio extensions run in order from top to bottom (e.g. FLAC / Hi-Res lossless first). If none has a song, Revera falls back to built-in Ad-Free playback.")
                    .font(.caption)
                    .foregroundStyle(theme.muted)
            }
            .listRowBackground(theme.surface)

            Section("Installed Extensions") {
                if extensions.installed.isEmpty {
                    Text("No extensions installed yet. Add a repository or import a Revera/Myspoti .zip extension in the Store tab.")
                        .font(.subheadline)
                        .foregroundStyle(theme.muted)
                        .listRowBackground(theme.surface)
                } else {
                    ForEach(extensions.installed) { ext in
                        NavigationLink {
                            ExtensionDetailSettingsView(ext: ext)
                                .environmentObject(theme)
                                .environmentObject(extensions)
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(theme.accent.opacity(0.2))
                                        .frame(width: 40, height: 40)
                                    Image(systemName: ext.manifest.hasAudioSource ? "hifispeaker.fill" : "puzzlepiece.extension.fill")
                                        .foregroundStyle(theme.accent)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ext.manifest.name).font(.subheadline.weight(.semibold))
                                    Text("v\(ext.manifest.version) · \(ext.manifest.author)")
                                        .font(.caption).foregroundStyle(theme.muted)
                                    if let err = ext.lastError {
                                        Text(err).font(.caption2).foregroundStyle(.red).lineLimit(1)
                                    }
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { ext.enabled },
                                    set: { _ in extensions.toggleEnabled(ext.id) }
                                ))
                                .labelsHidden()
                                .tint(theme.accent)
                            }
                        }
                        .listRowBackground(theme.surface)
                    }
                    .onMove(perform: extensions.moveExtension)
                    .onDelete { offsets in
                        for i in offsets { extensions.uninstall(extensions.installed[i].id) }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .toolbar { EditButton() }
    }

    // MARK: - Store Tab

    private var storeView: some View {
        List {
            Section("Install Package (.zip)") {
                Button { showFileImporter = true } label: {
                    Label("Import .zip from Files", systemImage: "folder.badge.plus")
                        .foregroundStyle(theme.accent)
                }
                HStack {
                    TextField("https://.../extension.zip", text: $zipURLInput)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("Install") {
                        Task {
                            do {
                                try await extensions.installFromURL(zipURLInput)
                                zipURLInput = ""
                                statusAlert = extensions.lastMessage
                            } catch {
                                statusAlert = error.localizedDescription
                            }
                        }
                    }
                    .disabled(zipURLInput.trimmingCharacters(in: .whitespaces).isEmpty || extensions.isBusy)
                }
            }
            .listRowBackground(theme.surface)

            Section("Add Repository (index.json)") {
                HStack {
                    TextField("https://.../index.json", text: $repoInput)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("Add") {
                        Task {
                            do {
                                try await extensions.addRepository(urlString: repoInput)
                                repoInput = ""
                            } catch {
                                statusAlert = error.localizedDescription
                            }
                        }
                    }
                    .disabled(repoInput.trimmingCharacters(in: .whitespaces).isEmpty || extensions.isBusy)
                }
                if !extensions.repoURLs.isEmpty {
                    Button("Refresh Repositories") {
                        Task { await extensions.refreshRepositories() }
                    }
                    .foregroundStyle(theme.accent)
                }
            }
            .listRowBackground(theme.surface)

            ForEach(extensions.repoURLs, id: \.self) { repoURL in
                let repo = extensions.storeRepos[repoURL]
                Section(repo?.name ?? repoURL) {
                    if let entries = repo?.extensions, !entries.isEmpty {
                        ForEach(entries) { entry in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.name).font(.subheadline.weight(.semibold))
                                    Text("v\(entry.version) · \(entry.author)").font(.caption).foregroundStyle(theme.muted)
                                    if let d = entry.description, !d.isEmpty {
                                        Text(d).font(.caption2).foregroundStyle(theme.muted).lineLimit(2)
                                    }
                                }
                                Spacer()
                                let isInstalled = extensions.installed.contains { $0.id == entry.id }
                                Button(isInstalled ? "Update" : "Install") {
                                    consentChecked = false
                                    pendingInstallEntry = (entry, repoURL)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(theme.accent)
                                .controlSize(.small)
                            }
                            .listRowBackground(theme.surface)
                        }
                    } else {
                        Text("Tap Refresh to load extensions").font(.caption).foregroundStyle(theme.muted)
                            .listRowBackground(theme.surface)
                    }
                    Button("Remove Repository", role: .destructive) {
                        extensions.removeRepository(repoURL)
                    }
                    .listRowBackground(theme.surface)
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    // MARK: - Logs Tab

    private var logsView: some View {
        List {
            if extensions.logs.isEmpty {
                Text("No extension activity yet.").foregroundStyle(theme.muted).listRowBackground(theme.surface)
            } else {
                ForEach(extensions.logs) { log in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(log.extensionId).font(.caption2.bold()).foregroundStyle(theme.accent)
                        Text(log.message).font(.caption.monospaced()).foregroundStyle(.white)
                    }
                    .listRowBackground(theme.surface)
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    // MARK: - Consent Prompt

    private func installConsentSheet(entry: StoreExtensionEntry, repoURL: String) -> some View {
        NavigationStack {
            List {
                Section("Extension") {
                    LabeledContent("Name", value: entry.name)
                    LabeledContent("Author", value: entry.author)
                    LabeledContent("Version", value: entry.version)
                    if let d = entry.description { Text(d).font(.caption).foregroundStyle(theme.muted) }
                }
                if let actions = entry.actions, !actions.isEmpty {
                    Section("Permissions Requested") {
                        ForEach(actions, id: \.name) { act in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(act.name).font(.subheadline.weight(.semibold))
                                        .foregroundStyle(act.isCritical ? .orange : .white)
                                    if act.isCritical {
                                        Text("CRITICAL").font(.caption2.bold()).foregroundStyle(.orange)
                                    }
                                }
                                Text(act.why).font(.caption).foregroundStyle(theme.muted)
                            }
                        }
                    }
                }
                Section {
                    Toggle("I understand this is a third-party extension and install it on my own responsibility.", isOn: $consentChecked)
                        .font(.caption)
                    Button("Install Extension") {
                        let resolvedURL = Self.resolvePackageURL(entryURL: entry.url ?? "", repoURL: repoURL)
                        pendingInstallEntry = nil
                        Task {
                            do {
                                try await extensions.installFromURL(resolvedURL, expectedSha256: entry.sha256, repoURL: repoURL)
                                statusAlert = extensions.lastMessage
                            } catch {
                                statusAlert = error.localizedDescription
                            }
                        }
                    }
                    .disabled(!consentChecked)
                    .foregroundStyle(consentChecked ? theme.accent : theme.muted)
                }
            }
            .navigationTitle("Install Extension")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { pendingInstallEntry = nil }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private static func resolvePackageURL(entryURL: String, repoURL: String) -> String {
        if entryURL.hasPrefix("https://") || entryURL.hasPrefix("http://") { return entryURL }
        guard let base = URL(string: repoURL)?.deletingLastPathComponent() else { return entryURL }
        return base.appendingPathComponent(entryURL).absoluteString
    }
}

// MARK: - Per-Extension Settings Page

public struct ExtensionDetailSettingsView: View {
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var extensions: ExtensionManager
    @Environment(\.dismiss) private var dismiss

    public let ext: InstalledExtension

    public var body: some View {
        List {
            Section("About") {
                LabeledContent("Version", value: ext.manifest.version)
                LabeledContent("Author", value: ext.manifest.author)
                if let desc = ext.manifest.description, !desc.isEmpty {
                    Text(desc).font(.caption).foregroundStyle(theme.muted)
                }
            }
            .listRowBackground(theme.surface)

            if let settings = ext.manifest.settings, !settings.isEmpty {
                Section("Settings") {
                    ForEach(settings) { spec in
                        settingRow(spec)
                    }
                }
                .listRowBackground(theme.surface)
            }

            Section {
                Button("Uninstall Extension", role: .destructive) {
                    extensions.uninstall(ext.id)
                    dismiss()
                }
            }
            .listRowBackground(theme.surface)
        }
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .navigationTitle(ext.manifest.name)
    }

    @ViewBuilder
    private func settingRow(_ spec: ExtensionSettingSpec) -> some View {
        switch spec.resolvedType {
        case "toggle":
            Toggle(spec.label, isOn: Binding(
                get: { (extensions.settingValue(extId: ext.id, spec: spec) as? Bool) ?? false },
                set: { extensions.setSettingValue(extId: ext.id, key: spec.key, value: $0) }
            ))
            .tint(theme.accent)
        case "choice":
            let options = spec.options ?? []
            Picker(spec.label, selection: Binding(
                get: { (extensions.settingValue(extId: ext.id, spec: spec) as? String) ?? options.first ?? "" },
                set: { extensions.setSettingValue(extId: ext.id, key: spec.key, value: $0) }
            )) {
                ForEach(options, id: \.self) { opt in Text(opt).tag(opt) }
            }
        case "secret":
            VStack(alignment: .leading, spacing: 4) {
                Text(spec.label).font(.subheadline)
                SecureField(spec.description ?? "Enter secret", text: Binding(
                    get: { (extensions.settingValue(extId: ext.id, spec: spec) as? String) ?? "" },
                    set: { extensions.setSettingValue(extId: ext.id, key: spec.key, value: $0) }
                ))
                .textFieldStyle(.roundedBorder)
            }
        case "button":
            Button(spec.label) {
                extensions.triggerSettingButton(extId: ext.id, key: spec.key)
            }
            .foregroundStyle(theme.accent)
        default:
            VStack(alignment: .leading, spacing: 4) {
                Text(spec.label).font(.subheadline)
                TextField(spec.description ?? "", text: Binding(
                    get: { (extensions.settingValue(extId: ext.id, spec: spec) as? String) ?? "" },
                    set: { extensions.setSettingValue(extId: ext.id, key: spec.key, value: $0) }
                ))
                .textFieldStyle(.roundedBorder)
            }
        }
    }
}
