import SwiftUI
import UniformTypeIdentifiers

/// The handful of settings worth a UI. Everything else stays in
/// config.json; saving rewrites only these keys.
@MainActor
@Observable
final class SettingsModel {
    var model = "v2"
    var echoFilter = true
    var liveEnabled = true
    var liveShowWindow = true
    var calendarEnabled = true
    var askWho = true
    var autoTitle = true
    var exportFolders: [URL] = []
    var notionDatabaseID = ""
    var hasNotionToken = false
    var notionStatus: NotionStatus = .unknown
    /// The secret being pasted; never shown back once saved.
    var notionKeyDraft = ""

    enum NotionStatus: Equatable {
        case unknown
        case checking
        /// The key works and can read the database (its title).
        case connected(String)
        case problem(String)
    }

    static func fromConfig() -> SettingsModel {
        let m = SettingsModel()
        m.model = Config.parakeetVersion() == .v3 ? "v3" : "v2"
        m.echoFilter = Config.echoFilterEnabled()
        m.liveEnabled = Config.liveEnabled()
        m.liveShowWindow = Config.liveShowWindow()
        m.calendarEnabled = Config.calendarEnabled()
        m.askWho = Config.askWhoIsOnTheCall()
        m.autoTitle = Config.autoTitleEnabled()
        m.exportFolders = Config.exportFolders()
        m.notionDatabaseID = Config.notionDatabaseID() ?? ""
        m.hasNotionToken = Secrets.notionToken() != nil
        return m
    }

    /// Ask Notion whether the saved key can read the database.
    func checkNotion() async {
        let id = notionDatabaseID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { notionStatus = .unknown; return }
        guard let token = Secrets.notionToken() else {
            hasNotionToken = false
            notionStatus = .problem("No key saved yet. Paste the secret below.")
            return
        }
        hasNotionToken = true
        if let problem = Secrets.notionKeyProblem(token) {
            notionStatus = .problem("The saved key isn't a Notion secret. \(problem)")
            return
        }
        notionStatus = .checking
        do {
            let title = try await NotionClient(token: token).databaseTitle(id)
            notionStatus = .connected(title.isEmpty ? "the database" : title)
        } catch {
            notionStatus = .problem("\(error)")
        }
    }

    /// Save the pasted secret, then check it. Returns whether Notion
    /// accepted it.
    func saveNotionKey() async -> Bool {
        let key = notionKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = Secrets.notionKeyProblem(key) {
            notionStatus = .problem(problem)
            return false
        }
        do {
            try Secrets.saveNotionToken(key)
        } catch {
            notionStatus = .problem("\(error)")
            return false
        }
        notionKeyDraft = ""
        await checkNotion()
        if case .connected = notionStatus { return true }
        return false
    }

    func save() throws {
        let folders = exportFolders.map { ($0.path as NSString).abbreviatingWithTildeInPath }
        let notionID = notionDatabaseID.trimmingCharacters(in: .whitespacesAndNewlines)
        try Config.update { json in
            var transcription = json["transcription"] as? [String: Any] ?? [:]
            transcription["model"] = model
            transcription["echo_filter"] = echoFilter
            json["transcription"] = transcription

            var live = json["live"] as? [String: Any] ?? [:]
            live["enabled"] = liveEnabled
            live["show_window"] = liveShowWindow
            json["live"] = live

            var calendar = json["calendar"] as? [String: Any] ?? [:]
            calendar["enabled"] = calendarEnabled
            json["calendar"] = calendar

            var meetings = json["meetings"] as? [String: Any] ?? [:]
            meetings["ask_who"] = askWho
            meetings["auto_title"] = autoTitle
            json["meetings"] = meetings

            var exports = json["exports"] as? [String: Any] ?? [:]
            exports["folders"] = folders
            if notionID.isEmpty {
                exports["notion"] = nil
            } else {
                var notion = exports["notion"] as? [String: Any] ?? [:]
                notion["database_id"] = notionID
                exports["notion"] = notion
            }
            json["exports"] = exports
        }
    }
}

private struct NotionStatusText: View {
    let status: SettingsModel.NotionStatus

    var body: some View {
        switch status {
        case .unknown:
            Text("Not checked").foregroundStyle(.secondary)
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking…").foregroundStyle(.secondary)
            }
        case .connected(let title):
            Label("Connected to \(title)", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .problem(let why):
            Label(why, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SettingsView: View {
    @Bindable var model: SettingsModel
    let recordingsRoot: URL
    /// Notion accepted a new key: resend the meetings that failed.
    var onNotionReady: () -> Void = {}
    let dismiss: () -> Void

    @State private var choosingFolder = false
    @State private var error: String?

    private func saveKey() {
        Task {
            if await model.saveNotionKey() { onNotionReady() }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Transcription") {
                    Picker("Language", selection: $model.model) {
                        Text("English (most accurate)").tag("v2")
                        Text("Multilingual, incl. Finnish").tag("v3")
                    }
                    Toggle("Remove echo when on speakers", isOn: $model.echoFilter)
                    Toggle("Name meetings and people from Calendar", isOn: $model.calendarEnabled)
                    Toggle("Ask who's on the call when Calendar doesn't say", isOn: $model.askWho)
                    Toggle("Name other meetings from what was said", isOn: $model.autoTitle)
                        .help("Made on this Mac: by Apple Intelligence when it's on, otherwise from the names and terms that kept coming up")
                }

                Section("Live transcript") {
                    Toggle("Transcribe live while recording", isOn: $model.liveEnabled)
                    Toggle("Open the live window when recording starts", isOn: $model.liveShowWindow)
                        .disabled(!model.liveEnabled)
                }

                Section {
                    LabeledContent("Recordings") {
                        Text((recordingsRoot.path as NSString).abbreviatingWithTildeInPath)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.exportFolders, id: \.self) { folder in
                        LabeledContent("Copy to") {
                            HStack {
                                Text((folder.path as NSString).abbreviatingWithTildeInPath)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .foregroundStyle(.secondary)
                                Button {
                                    model.exportFolders.removeAll { $0 == folder }
                                } label: {
                                    Image(systemName: "minus.circle")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    Button("Add export folder…") { choosingFolder = true }
                } header: {
                    Text("Storage")
                } footer: {
                    Text("Transcripts are copied as Markdown and JSON. Pick a Google Drive, Dropbox or iCloud folder to sync them.")
                        .foregroundStyle(.secondary)
                }

                Section {
                    TextField("Database ID", text: $model.notionDatabaseID, prompt: Text("Leave empty to skip Notion"))
                    if !model.notionDatabaseID.isEmpty {
                        LabeledContent("Status") {
                            NotionStatusText(status: model.notionStatus)
                        }
                        HStack {
                            SecureField("Secret", text: $model.notionKeyDraft,
                                        prompt: Text(model.hasNotionToken ? "Paste a new secret (ntn_…)" : "Paste the secret (ntn_…)"))
                                .onSubmit(saveKey)
                            Button("Save key", action: saveKey)
                                .disabled(model.notionKeyDraft.isEmpty || model.notionStatus == .checking)
                        }
                        Button("Check again") { Task { await model.checkNotion() } }
                            .disabled(model.notionStatus == .checking)
                    }
                } header: {
                    Text("Notion")
                } footer: {
                    if !model.notionDatabaseID.isEmpty {
                        Text("""
                        1. Open notion.so/profile/integrations, pick your integration and click the copy icon next to the API token (the secret starts with ntn_).
                        2. Paste it above and click Save key.
                        3. In Notion, open the database, click ••• → Connections and add the integration.
                        Meetings that failed to export are sent again once Notion accepts the key.
                        """)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                if let error {
                    Text(error).foregroundStyle(.red).font(.callout).lineLimit(2)
                }
                Spacer()
                Button("Cancel", role: .cancel, action: dismiss)
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        try model.save()
                        dismiss()
                    } catch {
                        self.error = "Couldn't save: \(error.localizedDescription)"
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 520, height: 850)
        .task { await model.checkNotion() }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result, !model.exportFolders.contains(url) {
                model.exportFolders.append(url)
            }
        }
    }
}
