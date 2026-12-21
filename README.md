# Koyomi（曆）

Koyomi 是為 iPhone 及 iPad 而設的 Internet Archive 影片與音樂 app。最低支援 iOS／iPadOS 17，同一 Universal IPA 可安裝於 iPhone 及 iPad。

## 第一階段（0.2.0）

- Internet Archive 探索及搜尋：關鍵字、影片／音樂篩選、排序、分頁、封面及下載量；繁簡常見字形查詢擴展
- 項目詳情：簡介、創作者、日期、語言、collection、identifier、完整檔案清單、原檔／衍生版及受限制標示
- 播放：AVPlayer 與 FFmpeg 雙引擎、失敗 fallback、隊列、上一首／下一首、seek、±15 秒、速度、隨機／重複、字幕及音軌、子母畫面、背景播放
- 串流質素：自動模式優先較小衍生版，可選原檔／高質素
- Now Playing 及遠端控制：標題、創作者、項目、封面、進度、速率，以及播放／暫停／上下首／seek／±15 秒
- 資料庫：播放清單、收藏、最近播放、續播位置及完成狀態，本機持久保存
- 下載：背景下載、進度、暫停／續傳、取消、刪除、離線播放、匯出／分享
- 串流快取：預設 512 MB 上限，可選 256 MB／512 MB／1 GB／2 GB；音樂預載下一兩首，大型影片預載開頭，LRU 清理
- 輸出裝置：顯示目前 iPhone 喇叭、有線耳機、USB DAC、藍牙或 AirPlay 路線；AirPlay 使用系統選擇器
- 上載：IA-S3 憑證存入 Keychain、憑證檢查、單一本機檔案上載、metadata／collection、公開警告、進度、取消及處理狀態
- iPhone 底部導覽及迷你播放器；iPad 側欄及大畫面播放器
- 高清封面：詳情、播放器及 Now Playing 優先使用項目內的 poster／cover／front／folder 原圖，清單按顯示尺寸約 3 倍像素載入及分尺寸快取；IA `services/img` 只有約 180×124，只作清單及後備圖
- 設定內保留 MP4／MKV／WebM／FLAC／OGG 開發測試樣本

## 圖標

日式 minimalist 圖標（C2 月加朱點）以深靛藍底、和紙色大月牙及右下朱紅圓點組成，不加曆線、印記或文字。正方形 iPhone／iPad 圖標已入 asset catalog；tvOS layered icon 及 Top Shelf 橫向資產已預備於 `BrandAssets/tvOS/`，說明見 `BrandAssets/README.md`。

![Koyomi 正方形圖標](docs/assets/koyomi-icon-square.png)

![Koyomi 橫向圖標](docs/assets/koyomi-icon-wide.png)

## 尚未實現

以下功能屬於後續階段，0.2.0 沒有假按鈕或 stub：

- Google Drive、OneDrive 個人／機構、WebDAV、pCloud 資料夾定時同步
- 專注同步黑屏前景模式
- Storage.to 轉存至 Internet Archive
- DLNA 投放
- DAC 靜默自動校準及 Hi-Res 設定檔
- Siri 聲控
- 超大檔案 IA-S3 分段續傳上載
- tvOS 及電腦網頁版

## 已知限制

- Internet Archive 一般項目公開可讀，並非私人雲端硬碟。上載前必須確認擁有分享權利。
- 受限制項目不會被繞過；沒有公開檔案時不能播放或下載。
- 串流快取及預載可減少等待，但網絡速度持續低於檔案碼率時仍可能緩衝。
- iOS 不容許 app 直接列出或強制切換所有藍牙／AirPlay 裝置；AirPlay 使用系統選擇器。
- KSPlayer 2.3.4 的 interlace detector 已關閉，以避開已知整數溢出問題。
- GitHub Actions 只編譯未簽名 IPA，不執行模擬器測試。編譯及 artifact 驗證不等於實機功能已通過。

## 授權

Koyomi 使用 KSPlayer 2.3.4 及 FFmpegKit 6.1.3。KSPlayer 免費版採用 GPL-3.0；本項目源碼公開，並應按 GPL-3.0 條款分發。第三方授權及樣本來源見 `NOTICE.md`。


## 搜尋與連結（build 4）

- 中文關鍵字以完整詞組查詢（引號詞組），繁簡變體只作完整詞組變體，不拆單字。
- 相關程度分三層：標題含完整詞組、創作者／主題／identifier 含完整詞組、其餘欄位含完整詞組，逐層分頁，總數為三層之和。
- 搜尋欄貼上 archive.org 項目、檔案、集合、上載者或搜尋連結，會在 app 內原生開啟，不彈出網站。


## 登入（build 4）

- 設定可登入 Internet Archive 帳戶（官方 xauthn 接口）；密碼只用於登入請求，不儲存。IA-S3 keys 與登入 cookies 存入 Keychain。
- 手動貼上 IA-S3 keys 保留作後備，介面顯示現使用哪一種憑證；登出只清除登入資料，不影響手動 keys。
- 登入後可查看「我的上載」清單並開啟原生詳情。


## 播放與檔案結構（build 5）

- 詳情按檔案路徑逐層瀏覽資料夾（名稱、可播放檔案數、總大小），無資料夾且檔案眾多時按系列分組摺疊；撳單集會把同資料夾／系列集數入隊列連播。
- 串流改用 metadata 直連下載伺服器，免跳轉；本機串流代理以平行 Range 分段下載並快取分段，seek 優先預載目標位置。AirPlay 時自動改直連地址，令接收裝置可直接取得串流。
- 影片支援橫向全屏（轉手機或全屏按鈕），播放器控制改圖示列加「更多」選單。
- 搜尋中即時顯示載入狀態，不顯示舊結果；詳情先以搜尋資料即時呈現，封面有磁碟快取。
