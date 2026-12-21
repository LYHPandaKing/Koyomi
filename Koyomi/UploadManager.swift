import Foundation
import Security
import UniformTypeIdentifiers

enum KeychainStore {
    private static let service = "com.koyomi.app.ia-s3"

    static func save(accessKey: String, secretKey: String) -> Bool {
        delete()
        let value = "\(accessKey)\n\(secretKey)"
        guard let data = value.data(using: .utf8) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "credentials",
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func load() -> (accessKey: String, secretKey: String)? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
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
            kSecAttrService as String: service,
            kSecAttrAccount as String: "credentials"
        ]
        SecItemDelete(query as CFDictionary)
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
    @Published var hasCredentials = KeychainStore.load() != nil
    @Published var uploadedIdentifier: String?

    private var task: URLSessionUploadTask?
    private lazy var session: URLSession = URLSession(configuration: .default, delegate: self, delegateQueue: nil)

    func saveCredentials(accessKey: String, secretKey: String) -> Bool {
        let access = accessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = secretKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !access.isEmpty, !secret.isEmpty else { return false }
        let saved = KeychainStore.save(accessKey: access, secretKey: secret)
        hasCredentials = saved
        statusText = saved ? "憑證已存入 Keychain" : "無法儲存憑證"
        return saved
    }

    func deleteCredentials() {
        KeychainStore.delete()
        hasCredentials = false
        statusText = "憑證已刪除"
    }

    func validateCredentials() async {
        guard let credentials = KeychainStore.load() else {
            state = .failed("尚未儲存 IA-S3 憑證。")
            statusText = "尚未儲存 IA-S3 憑證"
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
        guard let credentials = KeychainStore.load() else {
            state = .failed("請先儲存 IA-S3 憑證。")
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
        components.percentEncodedPath = "/\(identifier)/\(draft.fileName.addingPercentEncoding(withAllowedCharacters: CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: \"#?/\"))) ?? draft.fileName)"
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
