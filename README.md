# Koyomi

Koyomi（曆）是一個為 iPhone 及 iPad 而設的 Internet Archive 播放與收藏項目。

目前 repository 只包含小型播放核心測試 app，用於驗證 KSPlayer 2.3.4 在 iPhone／iPad 真機上的格式支援、簽名安裝、背景播放、子母畫面及 AirPlay。完整第一版尚未建立。

## 測試範圍

- iPhone／iPad Universal，最低 iOS／iPadOS 17
- KSPlayer 2.3.4，AVPlayer 與 FFmpeg 雙引擎
- Internet Archive 公開樣本：MP4、MKV、WebM、FLAC、OGG
- 外掛 SRT 測試字幕、內嵌軌資訊、播放速度、進度拖動
- 背景音樂、子母畫面、AirPlay 入口
- 引擎、緩衝、輸出裝置及錯誤顯示

GitHub Actions 只編譯未簽名 IPA，不執行模擬器測試。下載 artifact 後需要自行簽名安裝，再按 app 內清單逐項實機測試。

## 授權

Koyomi 使用 KSPlayer 2.3.4。KSPlayer 免費版採用 GPL-3.0；本項目源碼公開，並應按 GPL-3.0 條款分發。第三方授權及樣本來源見 `NOTICE.md`。
