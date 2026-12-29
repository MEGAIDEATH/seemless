import Foundation
import Security
import SeemlessCore

/// Small wrapper around the iOS Keychain (generic passwords, this device only). Credentials for
/// Last.fm and ListenBrainz live here, never in the library files, logs or the repository.
enum Keychain {
    private static let service = "io.github.megaideath.seemless.credentials"

    static func set(_ value: String?, for key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

/// Synchronous HTTP for the scrobbling clients, run off the main thread. TLS only (ATS defaults).
struct URLSessionTransport: HttpTransport {
    func request(method: String, url: String, headers: [String: String], body: Data?, contentType: String?) throws -> HttpResult {
        guard let u = URL(string: url), u.scheme == "https" else { throw NetworkError("Only HTTPS is allowed") }
        // scrobbles wait in their queue
        if BatterySaver.isOn { throw NetworkError("Battery Saver is on") }
        var req = URLRequest(url: u, timeoutInterval: 15)
        req.httpMethod = method
        req.setValue("Seemless/1.2.1 (iOS)", forHTTPHeaderField: "User-Agent")
        headers.forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }
        if let body { req.httpBody = body; if let ct = contentType { req.setValue(ct, forHTTPHeaderField: "Content-Type") } }
        let sem = DispatchSemaphore(value: 0)
        var result: Result<HttpResult, Error> = .failure(NetworkError("No response"))
        URLSession.shared.dataTask(with: req) { data, resp, err in
            if let err { result = .failure(err) }
            else { result = .success(HttpResult(code: (resp as? HTTPURLResponse)?.statusCode ?? 0, body: String(decoding: data ?? Data(), as: UTF8.self))) }
            sem.signal()
        }.resume()
        sem.wait()
        return try result.get()
    }
}
