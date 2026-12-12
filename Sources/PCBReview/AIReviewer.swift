import Foundation
import Security
import KiCadKit

/// The Anthropic API key, kept in the login Keychain (never in the settings file).
enum APIKeyStore {
    private static let service = "PCB Review"
    private static let account = "Anthropic API key"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static var hasKey: Bool { read() != nil }

    /// Saves the key, replacing any saved one. Returns an error message, or nil.
    @discardableResult
    static func save(_ key: String) -> String? {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return "The key is empty." }
        SecItemDelete(query as CFDictionary)
        var q = query
        q[kSecValueData as String] = Data(key.utf8)
        q[kSecAttrLabel as String] = "PCB Review: Anthropic API key"
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else {
            return "The Keychain did not save the key (\(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"))."
        }
        return nil
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}

/// Sends the board summary to the Claude API and reads the streamed answer.
enum AIReviewClient {
    /// Runs one review. `progress` gets the stream state a few times a second while Claude works.
    static func run(brief: String, model: AIModel, key: String,
                    progress: @escaping @MainActor (AIStreamReader) -> Void) async throws -> AIStreamReader {
        var request = URLRequest(url: AIReviewRequest.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(AIReviewRequest.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue(AIReviewRequest.betas, forHTTPHeaderField: "anthropic-beta")
        // Time allowed between two pieces of the stream; a long review sends thinking updates in between.
        request.timeoutInterval = 600
        request.httpBody = try AIReviewRequest.body(brief: brief, model: model)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var body = ""
            for try await line in bytes.lines {
                body += line
                if body.count > 20_000 { break }
            }
            let message = AIReviewRequest.errorMessage(fromBody: body)
            switch status {
            case 401: throw AIReviewError.message("The API key was not accepted. Check it in Settings › AI Review.")
            case 429: throw AIReviewError.message("The API rate limit was reached. Wait a minute and try again." + (message.map { " (\($0))" } ?? ""))
            case 529: throw AIReviewError.message("Claude is overloaded right now. Try again in a few minutes.")
            default: throw AIReviewError.api(message ?? "HTTP status \(status)")
            }
        }

        var reader = AIStreamReader()
        var lastUpdate = Date.distantPast
        for try await line in bytes.lines {
            try Task.checkCancellation()
            reader.feed(line: line)
            if Date().timeIntervalSince(lastUpdate) > 0.25 {
                lastUpdate = Date()
                let snapshot = reader
                await progress(snapshot)
            }
        }
        let final = reader
        await progress(final)
        return reader
    }
}
