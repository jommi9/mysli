import Foundation
import MysliCore

/// Copies finished transcripts to the configured destinations and records
/// the outcome per destination in the session's exports.json, so a failed
/// export (Drive not mounted, offline, Notion down) is retried on the next
/// launch and a finished one is never repeated.
struct Exporter {
    enum Target {
        case folder(URL)
        case notion(databaseID: String)

        /// Key in exports.json and destinations.json.
        var key: String {
            switch self {
            case .folder(let url): return "folder:\(url.path)"
            case .notion(let id): return "notion:\(id)"
            }
        }

        /// Short name for the window: the folder's name, or "Notion".
        var name: String {
            switch self {
            case .folder(let url): return url.lastPathComponent
            case .notion: return "Notion"
            }
        }
    }

    /// A configured destination as one meeting sees it.
    struct Destination: Identifiable, Equatable {
        enum Status: Equatable {
            /// Switched off for this meeting.
            case off
            /// Switched on, not exported yet: waiting for the transcript, or
            /// an older meeting that was never sent here.
            case pending
            case done
            case failed(String)
        }

        let id: String
        let name: String
        let detail: String
        var status: Status
        /// Where the finished export is: the file's path, or the Notion
        /// page's URL.
        var location: String? = nil

        var isOn: Bool { status != .off }
    }

    enum ExportError: Error, CustomStringConvertible {
        case folderMissing(URL)
        case noNotionToken

        var description: String {
            switch self {
            case .folderMissing(let url):
                return "\(url.path) doesn't exist (is Google Drive / the sync app running?)"
            case .noNotionToken:
                return "no Notion token: run `security add-generic-password -s \(Secrets.notionKeychainService) -a notion -w`"
            }
        }
    }

    static func configuredTargets() -> [Target] {
        Config.exportFolders().map(Target.folder)
            + (Config.notionDatabaseID().map { [Target.notion(databaseID: $0)] } ?? [])
    }

    /// Configured targets, minus the ones switched off for this session.
    static func targets(for dir: URL) -> [Target] {
        let choices = ExportChoices.read(from: dir)
        return configuredTargets().filter { choices.isEnabled($0.key) }
    }

    /// This session's targets it hasn't been exported to yet.
    static func pendingTargets(for dir: URL) -> [Target] {
        let state = readState(dir)
        return targets(for: dir).filter { state[$0.key]?["status"]?.stringValue != "done" }
    }

    /// Every configured destination with this session's choice and outcome.
    /// A finished export stays "done" even if it's switched off afterwards,
    /// since the copy is already out there.
    static func destinations(for dir: URL) -> [Destination] {
        let state = readState(dir)
        let choices = ExportChoices.read(from: dir)
        return configuredTargets().map { target in
            let entry = state[target.key]
            let status: Destination.Status
            if entry?["status"]?.stringValue == "done" {
                status = .done
            } else if !choices.isEnabled(target.key) {
                status = .off
            } else if entry?["status"]?.stringValue == "failed" {
                status = .failed(entry?["error"]?.stringValue ?? "unknown error")
            } else {
                status = .pending
            }
            let detail: String
            switch target {
            case .folder(let url): detail = (url.path as NSString).abbreviatingWithTildeInPath
            case .notion: detail = "Notion database"
            }
            return Destination(
                id: target.key, name: target.name, detail: detail, status: status,
                location: status == .done ? entry?["detail"]?.stringValue : nil
            )
        }
    }

    /// Switch a destination on or off for one session.
    static func setEnabled(_ key: String, _ enabled: Bool, for dir: URL) throws {
        var choices = ExportChoices.read(from: dir)
        choices.set(key, enabled: enabled)
        try choices.write(to: dir)
    }

    /// Whether an export was ever attempted for this session. Retries at
    /// launch are limited to these, so configuring a new destination
    /// doesn't upload the whole archive (use `mysli export` for that).
    static func wasAttempted(_ dir: URL) -> Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent("exports.json").path)
    }

    /// Export to every pending target. Returns the failures, already logged.
    @discardableResult
    static func run(dir: URL, log: @Sendable (String) -> Void) async -> [String] {
        let targets = pendingTargets(for: dir)
        guard !targets.isEmpty else { return [] }

        let document: TranscriptDocument
        do {
            let data = try Data(contentsOf: dir.appendingPathComponent("transcript.json"))
            document = try TranscriptDocument.decode(from: data)
        } catch {
            // Transcripts from before the v2 schema can't be exported;
            // re-transcribe by deleting transcript.json.
            log("export skipped: transcript.json isn't \(TranscriptDocument.currentSchema) (\(error))")
            return []
        }

        var state = readState(dir)
        var failures: [String] = []
        for target in targets {
            do {
                let detail = try await export(document, dir: dir, to: target)
                state[target.key] = .object([
                    "status": .string("done"),
                    "at": .string(ISO8601DateFormatter().string(from: Date())),
                    "detail": .string(detail),
                ])
                log("exported → \(detail)")
            } catch {
                state[target.key] = .object([
                    "status": .string("failed"),
                    "at": .string(ISO8601DateFormatter().string(from: Date())),
                    "error": .string("\(error)"),
                ])
                log("export to \(target.key) failed: \(error)")
                failures.append("\(target.key): \(error)")
            }
            writeState(state, dir)
        }
        return failures
    }

    /// Returns a short description of where the transcript went.
    private static func export(_ document: TranscriptDocument, dir: URL, to target: Target) async throws -> String {
        switch target {
        case .folder(let folder):
            return try writeFolderCopy(document, to: folder).path

        case .notion(let databaseID):
            guard let token = Secrets.notionToken() else { throw ExportError.noNotionToken }
            let page = try await NotionClient(token: token)
                .createTranscriptPage(databaseID: databaseID, document: document)
            return page.url.isEmpty ? "notion page \(page.id)" : page.url
        }
    }

    /// Write `<base>.md` and `<base>.json` into an export folder. Returns
    /// the Markdown file.
    private static func writeFolderCopy(_ document: TranscriptDocument, to folder: URL) throws -> URL {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else {
            throw ExportError.folderMissing(folder)
        }
        let base = document.exportBaseName
        let md = folder.appendingPathComponent("\(base).md")
        try Data(document.markdown().utf8).write(to: md, options: .atomic)
        try document.jsonData().write(to: folder.appendingPathComponent("\(base).json"), options: .atomic)
        return md
    }

    /// After a meeting's title or tags change, rewrite the copies already in
    /// export folders. When the file name changes, the old copy is removed,
    /// but only if it is exactly what mysli wrote (`previous`); one you've
    /// edited since, in Obsidian say, is kept next to the new one. Notion
    /// pages keep the title they were created with.
    static func updateFolderCopies(
        dir: URL,
        previous: TranscriptDocument,
        document: TranscriptDocument,
        log: (String) -> Void
    ) {
        var state = readState(dir)
        var changed = false
        let fm = FileManager.default
        for target in configuredTargets() {
            guard case .folder(let folder) = target,
                  state[target.key]?["status"]?.stringValue == "done",
                  let oldPath = state[target.key]?["detail"]?.stringValue
            else { continue }
            do {
                let newMD = try writeFolderCopy(document, to: folder)
                let oldMD = URL(fileURLWithPath: oldPath)
                let oldJSON = oldMD.deletingPathExtension().appendingPathExtension("json")
                if oldMD.standardizedFileURL != newMD.standardizedFileURL,
                   oldMD.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL {
                    for (old, written) in [(oldMD, Data(previous.markdown().utf8)), (oldJSON, try previous.jsonData())]
                    where fm.fileExists(atPath: old.path) {
                        if (try? Data(contentsOf: old)) == written {
                            try? fm.removeItem(at: old)
                        } else {
                            log("kept \(old.lastPathComponent): it was edited after export")
                        }
                    }
                }
                state[target.key] = .object([
                    "status": .string("done"),
                    "at": .string(ISO8601DateFormatter().string(from: Date())),
                    "detail": .string(newMD.path),
                ])
                changed = true
                log("updated export → \(newMD.path)")
            } catch {
                log("couldn't update the copy in \(folder.path): \(error)")
            }
        }
        // An exports.json also means "export was attempted", which makes
        // launches retry exports, so never create one with nothing in it.
        if changed { writeState(state, dir) }
    }

    // MARK: - exports.json

    private static func readState(_ dir: URL) -> [String: JSONValue] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("exports.json")),
              case .object(let state)? = try? JSONDecoder().decode(JSONValue.self, from: data)
        else { return [:] }
        return state
    }

    private static func writeState(_ state: [String: JSONValue], _ dir: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(JSONValue.object(state)) {
            try? data.write(to: dir.appendingPathComponent("exports.json"), options: .atomic)
        }
    }
}
