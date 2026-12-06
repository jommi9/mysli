import Foundation

/// API tokens, kept out of the config file.
enum Secrets {
    /// Keychain service name for the Notion integration token. Store it with
    ///
    ///     security add-generic-password -s mysli.notion -a notion -w
    ///
    /// (prompts for the token, so it never lands in shell history).
    static let notionKeychainService = "mysli.notion"

    /// `MYSLI_NOTION_TOKEN` if set, else the Keychain item. Reading through
    /// /usr/bin/security keeps the item's access list pointing at an
    /// Apple-signed tool, so rebuilding mysli doesn't trigger a new Keychain
    /// prompt.
    static func notionToken() -> String? {
        if let env = ProcessInfo.processInfo.environment["MYSLI_NOTION_TOKEN"], !env.isEmpty {
            return env
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        task.arguments = ["find-generic-password", "-s", notionKeychainService, "-w"]
        let out = Pipe()
        task.standardOutput = out
        task.standardError = Pipe()
        do {
            try task.run()
        } catch {
            return nil
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return nil }
        let token = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

    /// What's wrong with something pasted as the Notion key, or nil if it
    /// looks like an integration secret. The common mistake is copying the
    /// integration page's link instead of its secret.
    static func notionKeyProblem(_ key: String) -> String? {
        if key.isEmpty { return "Paste the secret first." }
        if key.hasPrefix("http") || key.contains("notion.so") {
            return "That's a link to a Notion page, not the secret. On the integration page, click the copy icon next to the API token."
        }
        guard key.hasPrefix("ntn_") || key.hasPrefix("secret_") else {
            return "That doesn't look like a Notion secret: they start with ntn_ (or secret_ for older ones)."
        }
        guard key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else {
            return "The secret has characters a Notion secret doesn't. Copy it again with the copy icon."
        }
        return nil
    }

    enum SaveError: Error, CustomStringConvertible {
        case failed(String)
        var description: String {
            switch self { case .failed(let why): return "Couldn't save the key in Keychain: \(why)" }
        }
    }

    /// Save (or replace) the Notion key in Keychain. Goes through
    /// /usr/bin/security like `notionToken()` does, so reading it back needs
    /// no prompt. The key is passed on stdin, never as an argument, so it
    /// doesn't show up in the process list. Call only with a key that has
    /// no `notionKeyProblem`.
    static func saveNotionToken(_ key: String) throws {
        precondition(notionKeyProblem(key) == nil)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        task.arguments = ["-i"]
        let input = Pipe()
        let errors = Pipe()
        task.standardInput = input
        task.standardOutput = Pipe()
        task.standardError = errors
        do { try task.run() } catch { throw SaveError.failed("\(error)") }
        let command = "add-generic-password -U -s \(notionKeychainService) -a notion -w \(key)\n"
        input.fileHandleForWriting.write(Data(command.utf8))
        try? input.fileHandleForWriting.close()
        task.waitUntilExit()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard task.terminationStatus == 0, notionToken() == key else {
            throw SaveError.failed(message.isEmpty ? "security exited \(task.terminationStatus)" : message)
        }
    }
}
