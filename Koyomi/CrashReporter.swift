import Foundation

/// 閃退紀錄：捕捉未處理例外同致命訊號，寫入檔案；下次開 app 喺
/// 設定 → 開發 → 上次異常退出紀錄 顯示，方便回報。唔彈窗阻住使用。
enum CrashReporter {
    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("last-crash.txt")
    }

    private static let cachedSignalPath: String = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("last-crash.txt").path
    }()

    static func install() {
        _ = cachedSignalPath
        NSSetUncaughtExceptionHandler { exception in
            let text = """
            時間：\(Date())
            類型：未處理例外 \(exception.name.rawValue)
            原因：\(exception.reason ?? "未知")
            最後開啟項目：\(UserDefaults.standard.string(forKey: "koyomi.lastOpenedItem") ?? "無")
            堆疊：
            \(exception.callStackSymbols.joined(separator: "\n"))
            """
            try? text.write(to: CrashReporter.fileURL, atomically: true, encoding: .utf8)
        }
        for sig in [SIGSEGV, SIGABRT, SIGBUS, SIGILL, SIGFPE, SIGTRAP] {
            signal(sig) { received in
                // 訊號處理只做最少 async-safe 操作：open/write 固定文字。
                let message = "Koyomi crash signal \(received)\n"
                let path = CrashReporter.cachedSignalPath
                let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
                if fd >= 0 {
                    _ = message.withCString { write(fd, $0, strlen($0)) }
                    close(fd)
                }
                signal(received, SIG_DFL)
                raise(received)
            }
        }
    }

    static func noteOpenedItem(_ identifier: String) {
        UserDefaults.standard.set(identifier, forKey: "koyomi.lastOpenedItem")
    }

    static var lastReport: String? {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let item = UserDefaults.standard.string(forKey: "koyomi.lastOpenedItem") ?? "無"
        return text + "\n最後開啟項目：\(item)"
    }

    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
