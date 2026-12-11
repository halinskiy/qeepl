import AppKit
import CryptoKit
import Security

/// Share Note on anyone's Mac (0.4.154). My Macs publish on my worker
/// (`notes.shareKey` in their settings). Everyone else connects their own free
/// Cloudflare account once: Qeepl opens the token page with the right
/// permissions ticked, the person pastes the token, and Qeepl puts the same
/// notes worker (`share-worker/src/index.js`, bundled as share-worker.js) on
/// their account. Their notes, their limits, nothing on my account
/// (a tester, 23.11). The token stays in the Keychain so a newer Qeepl can update
/// that worker by itself (`redeployIfNeeded`).
@MainActor
enum CloudflareShare {
    nonisolated static let api = "https://api.cloudflare.com/client/v4"
    nonisolated static let scriptName = "qeepl-notes"
    nonisolated static let endpointDefaults = "notes.shareEndpoint"
    nonisolated static let hashDefaults = "notes.shareWorkerHash"
    nonisolated static let migrationTag = "presence-v1"

    /// Cloudflare's token page with the three permissions already ticked
    /// (template URL: permissionGroupKeys, accountId, zoneId, name).
    static let tokenPage: URL = {
        let perms = #"[{"key":"workers_scripts","type":"edit"},{"key":"workers_kv_storage","type":"edit"},{"key":"account_settings","type":"read"}]"#
        var c = URLComponents(string: "https://dash.cloudflare.com/profile/api-tokens")!
        c.queryItems = [URLQueryItem(name: "permissionGroupKeys", value: perms),
                        URLQueryItem(name: "accountId", value: "*"),
                        URLQueryItem(name: "zoneId", value: "all"),
                        URLQueryItem(name: "name", value: "Qeepl notes")]
        return c.url!
    }()

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: - Setup from Settings > Note Sharing

    /// Puts the notes worker on the person's Cloudflare with `token` and
    /// saves where it lives; `progress` says each step (0.4.333: a page of
    /// Settings, before an alert over the note).
    static func connect(token: String, progress: (String) -> Void) async throws {
        do {
            let result = try await deploy(token: token, session: .shared, source: try bundledSource(), progress: progress)
            save(result, token: token)
            Log.info("share", "notes worker set up on the person's Cloudflare: \(result.endpoint)")
            Telemetry.shared.track("note_share_setup", ["ok": true])
        } catch {
            Log.warn("share", "Cloudflare setup failed: \(error.localizedDescription)")
            Telemetry.shared.track("note_share_setup", ["ok": false])
            throw error
        }
    }

    struct Result: Equatable {
        let endpoint: String
        let key: String
        let hash: String
    }

    static func save(_ r: Result, token: String) {
        UserDefaults.standard.set(r.endpoint, forKey: endpointDefaults)
        UserDefaults.standard.set(r.key, forKey: NoteShare.keyDefaults)
        UserDefaults.standard.set(r.hash, forKey: hashDefaults)
        Keychain.set(token)
    }

    static func bundledSource() throws -> String {
        guard let url = Bundle.main.url(forResource: "share-worker", withExtension: "js"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw Failure(message: L("This Qeepl has no notes worker inside"))
        }
        return text
    }

    static func hash(_ source: String) -> String {
        SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// A newer Qeepl carries a newer worker: put it on the person's account.
    static func redeployIfNeeded() {
        guard let token = Keychain.get(),
              let key = NoteShare.shared.writeKey,
              let source = try? bundledSource(),
              hash(source) != UserDefaults.standard.string(forKey: hashDefaults) else { return }
        Task { @MainActor in
            do {
                let r = try await deploy(token: token, session: .shared, source: source, key: key, waitForAddress: false) { _ in }
                save(r, token: token)
                Log.info("share", "notes worker on the person's Cloudflare updated")
            } catch {
                Log.warn("share", "notes worker update failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Cloudflare API

    /// Account, workers.dev name, KV namespace, the worker with its key, its
    /// workers.dev address; then waits until the address answers.
    static func deploy(token: String, session: URLSession, source: String, key: String? = nil,
                       script: String = scriptName, waitForAddress: Bool = true,
                       progress: (String) -> Void) async throws -> Result {
        let cf = API(token: token, session: session)
        let accounts = try await cf.call("GET", "/accounts")
        guard let account = (accounts as? [[String: Any]])?.first, let id = account["id"] as? String else {
            throw Failure(message: L("This token sees no Cloudflare account. Create it with the Open Cloudflare button."))
        }
        // workers.dev name: a new account has none yet.
        var sub = (try? await cf.call("GET", "/accounts/\(id)/workers/subdomain") as? [String: Any])?["subdomain"] as? String
        if sub == nil || sub?.isEmpty == true {
            progress(L("Choosing your workers.dev address…"))
            for _ in 0..<5 where sub == nil {
                let name = "qeepl-" + randomString(6, alphabet: "abcdefghijklmnopqrstuvwxyz0123456789")
                if let r = try? await cf.call("PUT", "/accounts/\(id)/workers/subdomain", json: ["subdomain": name]) as? [String: Any] {
                    sub = (r["subdomain"] as? String) ?? name
                }
            }
        }
        guard let sub else { throw Failure(message: L("Cloudflare did not give this account a workers.dev address")) }
        // The notes store.
        let title = script
        let spaces = try await cf.call("GET", "/accounts/\(id)/storage/kv/namespaces?per_page=100") as? [[String: Any]] ?? []
        var ns = spaces.first { $0["title"] as? String == title }?["id"] as? String
        if ns == nil {
            let made = try await cf.call("POST", "/accounts/\(id)/storage/kv/namespaces", json: ["title": title]) as? [String: Any]
            ns = made?["id"] as? String
        }
        guard let ns else { throw Failure(message: L("Cloudflare did not create the notes storage")) }
        // The worker, with migrations on its first upload only.
        progress(L("Putting the notes page on your Cloudflare…"))
        let key = key ?? randomString(48, alphabet: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        do {
            try await cf.upload(account: id, script: script, source: source, namespace: ns, key: key, migrate: true)
        } catch let e as Failure where e.message.localizedCaseInsensitiveContains("migration") {
            try await cf.upload(account: id, script: script, source: source, namespace: ns, key: key, migrate: false)
        }
        _ = try await cf.call("POST", "/accounts/\(id)/workers/scripts/\(script)/subdomain",
                              json: ["enabled": true, "previews_enabled": false])
        let endpoint = "https://\(script).\(sub).workers.dev"
        if waitForAddress {
            progress(L("Waiting for Cloudflare to publish your address…"))
            try await waitUntilAnswers(endpoint: endpoint, key: key, session: session)
        }
        return Result(endpoint: endpoint, key: key, hash: hash(source))
    }

    /// A new workers.dev address can take a minute or two to resolve.
    static func waitUntilAnswers(endpoint: String, key: String, session: URLSession, timeout: TimeInterval = 240) async throws {
        let probe = URL(string: endpoint + "/api/notes/" + randomString(20, alphabet: "abcdefghijklmnopqrstuvwxyz") + "/comments")!
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            var req = URLRequest(url: probe, timeoutInterval: 10)
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            if let (_, response) = try? await session.data(for: req), let http = response as? HTTPURLResponse,
               http.statusCode == 404 || http.statusCode == 200 { return }
            try await Task.sleep(nanoseconds: 5_000_000_000)
        }
        throw Failure(message: L("Your notes page is set up, but its address does not open yet. Try Share Note again in a few minutes."))
    }

    static func randomString(_ n: Int, alphabet: String) -> String {
        let chars = Array(alphabet)
        return String((0..<n).map { _ in chars[Int.random(in: 0..<chars.count)] })
    }

    struct API {
        let token: String
        let session: URLSession

        func call(_ method: String, _ path: String, json: [String: Any]? = nil) async throws -> Any? {
            var req = URLRequest(url: URL(string: CloudflareShare.api + path)!, timeoutInterval: 30)
            req.httpMethod = method
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let json {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: json)
            }
            let (data, _) = try await session.data(for: req)
            return try Self.result(data)
        }

        func upload(account: String, script: String, source: String, namespace: String, key: String, migrate: Bool) async throws {
            var meta: [String: Any] = [
                "main_module": "index.js",
                "compatibility_date": "2026-10-01",
                "bindings": [
                    ["type": "kv_namespace", "name": "NOTES", "namespace_id": namespace],
                    ["type": "durable_object_namespace", "name": "PRESENCE", "class_name": "Presence"],
                    ["type": "secret_text", "name": "WRITE_KEY", "text": key],
                ],
            ]
            if migrate { meta["migrations"] = ["new_tag": CloudflareShare.migrationTag, "new_sqlite_classes": ["Presence"]] }
            let boundary = "qeepl-" + UUID().uuidString
            var body = Data()
            func part(_ name: String, filename: String?, type: String, _ content: Data) {
                body.append(Data("--\(boundary)\r\n".utf8))
                let file = filename.map { "; filename=\"\($0)\"" } ?? ""
                body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\(file)\r\nContent-Type: \(type)\r\n\r\n".utf8))
                body.append(content)
                body.append(Data("\r\n".utf8))
            }
            part("metadata", filename: nil, type: "application/json", try JSONSerialization.data(withJSONObject: meta))
            part("index.js", filename: "index.js", type: "application/javascript+module", Data(source.utf8))
            body.append(Data("--\(boundary)--\r\n".utf8))
            var req = URLRequest(url: URL(string: CloudflareShare.api + "/accounts/\(account)/workers/scripts/\(script)")!,
                                 timeoutInterval: 60)
            req.httpMethod = "PUT"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
            let (data, _) = try await session.data(for: req)
            _ = try Self.result(data)
        }

        /// Cloudflare's envelope: `success`, `errors[].message`, `result`.
        static func result(_ data: Data) throws -> Any? {
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw Failure(message: L("Cloudflare answered something unexpected"))
            }
            if obj["success"] as? Bool == true { return obj["result"] }
            let errors = (obj["errors"] as? [[String: Any]] ?? []).compactMap { $0["message"] as? String }
            let text = errors.joined(separator: "; ")
            if text.localizedCaseInsensitiveContains("authentication") || text.localizedCaseInsensitiveContains("invalid api token") {
                throw Failure(message: L("Cloudflare did not accept this token. Create a new one with the Open Cloudflare button."))
            }
            throw Failure(message: text.isEmpty ? L("Cloudflare refused the request") : "Cloudflare: \(text)")
        }
    }

    /// The token, in this Mac's Keychain.
    enum Keychain {
        static let service = "com.empq.qeepl.cloudflare"
        static let account = "notes"

        static func set(_ token: String) {
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                        kSecAttrService as String: service, kSecAttrAccount as String: account]
            SecItemDelete(query as CFDictionary)
            var add = query
            add[kSecValueData as String] = Data(token.utf8)
            SecItemAdd(add as CFDictionary, nil)
        }

        static func get() -> String? {
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                        kSecAttrService as String: service, kSecAttrAccount as String: account,
                                        kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
            var out: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }
    }
}
