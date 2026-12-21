import Foundation
import Security
import UniformTypeIdentifiers

enum KeychainStore {
    static let serviceName = "com.koyomi.app.ia-s3"

    static func save(accessKey: String, secretKey: String) -> Bool {
        delete()
        let value = "\(accessKey)\n\(secretKey)"
        guard let data = value.data(using: .utf8) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: "credentials",
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func load() -> (accessKey: String, secretKey: String)? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: "credentials",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else { return nil }
        let parts = value.split(separator: "\n", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        return (parts[0], parts[1])
    }

    static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: "credentials"
        ]
        SecItemDelete(query as CFDictionary)
    }
}


enum CredentialSource: String, CaseIterable, Identifiable {
    case login = "登入帳戶"
    case manual = "手動 IA-S3 keys"
    var id: String { rawValue }
}

struct LoginSession: Codable {
    var screenName: String
    var email: String
    var accessKey: String
    var secretKey: String
    var loggedInUserCookie: String
    var loggedInSigCookie: String
}

extension KeychainStore {
    static func saveData(_ data: Data, account: String) -> Bool {
        deleteData(account: account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func loadData(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func deleteData(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func saveLoginSession(_ session: LoginSession) -> Bool {
        guard let data = try? JSONEncoder().encode(session) else { return false }
        return saveData(data, account: "login-session")
    }

    static func loadLoginSession() -> LoginSession? {
        guard let data = loadData(account: "login-session") else { return nil }
        return try? JSONDecoder().decode(LoginSession.self, from: data)
    }

    static func deleteLoginSession() {
        deleteData(account: "login-session")
    }
}

struct UploadDraft {
    var fileURL: URL?
    var fileName: String = ""
    var fileSize: Int64 = 0
    var identifier: String = ""
    var title: String = ""
    var creator: String = ""
    var description: String = ""
    var date: String = ""
    var language: String = ""
    var subjects: String = ""
    var mediaType: String = "movies"
    var collection: String = "opensource_movies"
}

@MainActor
final class UploadManager: NSObject, ObservableObject {
    enum State: Equatable {
        case idle
        case validating
        case uploading
        case processing
        case completed
        case failed(String)
        case cancelled
    }

    @Published var state: State = .idle
    @Published var progress: Double = 0
    @Published var statusText = "尚未開始上載"
    @Published var hasCredentials = false
    @Published var hasManualCredentials = false
    @Published var hasLoginSession = false
    @Published var accountName: String?
    @Published var credentialSource: CredentialSource = .manual
    @Published var isLoggingIn = false
    @Published var uploadedIdentifier: String?

    override init() {
        super.init()
        if let raw = UserDefaults.standard.string(forKey: "koyomi.credentialSource"),
           let source = CredentialSource(rawValue: raw) {
            credentialSource = source
        }
        refreshCredentialState()
    }

    var loginSession: LoginSession? { KeychainStore.loadLoginSession() }

    func refreshCredentialState() {
        hasManualCredentials = KeychainStore.load() != nil
        let session = KeychainStore.loadLoginSession()
        hasLoginSession = session != nil
        accountName = session?.screenName
        if credentialSource == .login && !hasLoginSession && hasManualCredentials {
            credentialSource = .manual
        }
        if credentialSource == .manual && !hasManualCredentials && hasLoginSession {
            credentialSource = .login
        }
        hasCredentials = effectiveCredentials() != nil
    }

    func effectiveCredentials() -> (accessKey: String, secretKey: String)? {
        switch credentialSource {
        case .login:
            if let session = KeychainStore.loadLoginSession() {
                return (session.accessKey, session.secretKey)
            }
            return KeychainStore.load()
        case .manual:
            if let manual = KeychainStore.load() { return manual }
            if let session = KeychainStore.loadLoginSession() {
                return (session.accessKey, session.secretKey)
            }
            return nil
        }
    }

    func setCredentialSource(_ source: CredentialSource) {
        credentialSource = source
        UserDefaults.standard.set(source.rawValue, forKey: "koyomi.credentialSource")
        refreshCredentialState()
        statusText = "現使用\(source.rawValue)憑證上載"
    }

    /// 以電郵及密碼登入。密碼只用於是次請求，不儲存、不記錄。
    /// 回傳 nil 表示成功，否則為書面語錯誤訊息。
    func login(email: String, password: String) async -> String? {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedEmail.contains("@"), !password.isEmpty else {
            return "請輸入電郵及密碼。"
        }
        isLoggingIn = true
        defer { isLoggingIn = false }
        var request = URLRequest(url: URL(string: "https://archive.org/services/xauthn/?op=login")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Koyomi/0.2 (iOS; Internet Archive client)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encodedEmail = trimmedEmail.addingPercentEncoding(withAllowedCharacters: allowed) ?? trimmedEmail
        let encodedPassword = password.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        request.httpBody = "email=\(encodedEmail)&password=\(encodedPassword)".data(using: .utf8)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return code == 200 ? "登入回覆無法辨認，請稍後再試。" : "登入失敗（HTTP \(code)），請稍後再試。"
            }
            let success = (object["success"] as? Bool) ?? false
            let values = object["values"] as? [String: Any] ?? [:]
            guard success else {
                let reason = (values["reason"] as? String) ?? (object["error"] as? String) ?? ""
                switch reason {
                case "account_not_found":
                    return "帳戶不存在，請檢查電郵是否正確。"
                case "account_bad_password":
                    return "密碼錯誤，請再試一次。"
                default:
                    return "登入被拒絕，請檢查電郵及密碼後再試。"
                }
            }
            let s3 = values["s3"] as? [String: Any] ?? [:]
            let cookies = values["cookies"] as? [String: Any] ?? [:]
            func cookieValue(_ key: String) -> String {
                let raw = cookies[key] as? String ?? ""
                return raw.split(separator: ";", maxSplits: 1).first.map(String.init) ?? raw
            }
            guard let access = s3["access"] as? String, !access.isEmpty,
                  let secret = s3["secret"] as? String, !secret.isEmpty else {
                return "登入成功但未取得 IA-S3 keys，請改用手動貼上 keys。"
            }
            let screenName = (values["screenname"] as? String) ?? trimmedEmail
            let session = LoginSession(
                screenName: screenName,
                email: (values["email"] as? String) ?? trimmedEmail,
                accessKey: access,
                secretKey: secret,
                loggedInUserCookie: cookieValue("logged-in-user"),
                loggedInSigCookie: cookieValue("logged-in-sig")
            )
            guard KeychainStore.saveLoginSession(session) else {
                return "無法將登入資料存入 Keychain。"
            }
            credentialSource = .login
            UserDefaults.standard.set(CredentialSource.login.rawValue, forKey: "koyomi.credentialSource")
            refreshCredentialState()
            statusText = "已登入 \(screenName)"
            return nil
        } catch {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain {
                return "網絡連接失敗，未能登入。請檢查網絡後再試。"
            }
            return "登入失敗，請稍後再試。"
        }
    }

    func logout() {
        KeychainStore.deleteLoginSession()
        if credentialSource == .login {
            credentialSource = .manual
            UserDefaults.standard.set(CredentialSource.manual.rawValue, forKey: "koyomi.credentialSource")
        }
        refreshCredentialState()
        statusText = hasManualCredentials ? "已登出；現改用手動 IA-S3 keys" : "已登出"
    }

    private var task: URLSessionUploadTask?
    private lazy var session: URLSession = URLSession(configuration: .default, delegate: self, delegateQueue: nil)

    func saveCredentials(accessKey: String, secretKey: String) -> Bool {
        let access = accessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = secretKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !access.isEmpty, !secret.isEmpty else { return false }
        let saved = KeychainStore.save(accessKey: access, secretKey: secret)
        if saved {
            credentialSource = .manual
            UserDefaults.standard.set(CredentialSource.manual.rawValue, forKey: "koyomi.credentialSource")
        }
        refreshCredentialState()
        statusText = saved ? "手動 IA-S3 keys 已存入 Keychain，現使用手動 keys 上載" : "無法儲存憑證"
        return saved
    }

    func deleteCredentials() {
        KeychainStore.delete()
        if credentialSource == .manual && hasLoginSession {
            credentialSource = .login
            UserDefaults.standard.set(CredentialSource.login.rawValue, forKey: "koyomi.credentialSource")
        }
        refreshCredentialState()
        statusText = hasLoginSession ? "手動 keys 已刪除；現改用登入帳戶憑證" : "手動 keys 已刪除"
    }

    func validateCredentials() async {
        guard let credentials = effectiveCredentials() else {
            state = .failed("尚未登入或儲存 IA-S3 憑證。")
            statusText = "尚未登入或儲存 IA-S3 憑證"
            return
        }
        state = .validating
        statusText = "正在檢查憑證及上載限制"
        var components = URLComponents(string: "https://s3.us.archive.org/")!
        components.queryItems = [
            URLQueryItem(name: "check_limit", value: "1"),
            URLQueryItem(name: "accesskey", value: credentials.accessKey),
            URLQueryItem(name: "bucket", value: "koyomi-credential-check")
        ]
        guard let url = components.url else { return }
        var request = URLRequest(url: url)
        request.setValue("LOW \(credentials.accessKey):\(credentials.secretKey)", forHTTPHeaderField: "Authorization")
        request.setValue("Koyomi/0.2 (iOS; Internet Archive client)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let body = String(data: data.prefix(500), encoding: .utf8) ?? ""
            if code == 401 || code == 403 {
                state = .failed("憑證被拒絕（HTTP \(code)）。")
                statusText = "憑證被拒絕"
            } else if (200..<300).contains(code) {
                state = .idle
                statusText = body.localizedCaseInsensitiveContains("over limit") ? "憑證可用，但目前上載受限制" : "憑證檢查完成"
            } else {
                state = .failed("檢查失敗（HTTP \(code)）。")
                statusText = "憑證檢查失敗"
            }
        } catch {
            state = .failed(error.localizedDescription)
            statusText = "憑證檢查失敗"
        }
    }

    func upload(draft: UploadDraft) {
        guard let fileURL = draft.fileURL else {
            state = .failed("請先選擇檔案。")
            return
        }
        guard let credentials = effectiveCredentials() else {
            state = .failed("請先登入或儲存 IA-S3 憑證。")
            return
        }
        let identifier = draft.identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidIdentifier(identifier) else {
            state = .failed("Identifier 須為 5–100 個 ASCII 英數字、底線、連字號或句點，並以英數字開頭。")
            return
        }
        guard !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            state = .failed("請填寫標題。")
            return
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "s3.us.archive.org"
        let encodedFileName = draft.fileName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? draft.fileName
        components.percentEncodedPath = "/\(identifier)/\(encodedFileName)"
        guard let url = components.url else {
            state = .failed("上載網址無效。")
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("LOW \(credentials.accessKey):\(credentials.secretKey)", forHTTPHeaderField: "Authorization")
        request.setValue("1", forHTTPHeaderField: "x-archive-auto-make-bucket")
        request.setValue("Koyomi/0.2 (iOS; Internet Archive client)", forHTTPHeaderField: "User-Agent")
        if let type = UTType(filenameExtension: (draft.fileName as NSString).pathExtension)?.preferredMIMEType {
            request.setValue(type, forHTTPHeaderField: "Content-Type")
        }
        setMetadata(&request, name: "mediatype", value: draft.mediaType)
        setMetadata(&request, name: "collection", value: draft.collection, index: 1)
        setMetadata(&request, name: "title", value: draft.title)
        setMetadata(&request, name: "creator", value: draft.creator)
        setMetadata(&request, name: "description", value: draft.description)
        setMetadata(&request, name: "date", value: draft.date)
        setMetadata(&request, name: "language", value: draft.language)
        setMetadata(&request, name: "subject", value: draft.subjects)

        state = .uploading
        progress = 0
        uploadedIdentifier = identifier
        statusText = "正在上載 \(draft.fileName)"
        task = session.uploadTask(with: request, fromFile: fileURL)
        task?.resume()
    }

    func cancelUpload() {
        task?.cancel()
        task = nil
        state = .cancelled
        statusText = "上載已取消"
    }

    func refreshProcessingStatus() async {
        guard let identifier = uploadedIdentifier else { return }
        do {
            _ = try await ArchiveAPI.shared.itemDetail(identifier: identifier)
            state = .completed
            statusText = "Internet Archive 已建立項目；衍生檔案可能仍在處理"
        } catch {
            state = .processing
            statusText = "已提交，Internet Archive 仍在處理或尚未公開"
        }
    }

    private func isValidIdentifier(_ value: String) -> Bool {
        guard (5...100).contains(value.count), let first = value.first, first.isLetter || first.isNumber else { return false }
        return value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == ".") }
    }

    private func setMetadata(_ request: inout URLRequest, name: String, value: String, index: Int? = nil) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let header = index.map { "x-archive-meta\($0)-\(name)" } ?? "x-archive-meta-\(name)"
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? trimmed
        request.setValue("uri(\(encoded))", forHTTPHeaderField: header)
    }
}

extension UploadManager: URLSessionTaskDelegate {
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        let value = min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend))
        Task { @MainActor in progress = value }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let code = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        Task { @MainActor in
            self.task = nil
            if let error {
                let nsError = error as NSError
                if nsError.code == NSURLErrorCancelled {
                    if state != .cancelled {
                        state = .cancelled
                        statusText = "上載已取消"
                    }
                } else {
                    state = .failed(error.localizedDescription)
                    statusText = "上載失敗"
                }
                return
            }
            if (200..<300).contains(code) {
                progress = 1
                state = .processing
                statusText = "上載完成，Internet Archive 正在處理衍生檔案"
            } else {
                state = .failed("Internet Archive 回覆 HTTP \(code)。")
                statusText = "上載失敗"
            }
        }
    }
}
