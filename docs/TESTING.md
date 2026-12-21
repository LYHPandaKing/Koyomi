# Koyomi 小型測試 IPA 實機清單

此清單只驗證播放核心。編譯成功或 artifact 存在，不代表真機播放已通過。

## 安裝

1. 下載 GitHub Actions artifact `Koyomi-test-unsigned-ipa`。
2. 解壓後取得 `Koyomi-test-unsigned.ipa`。
3. 以平常使用的方法簽名並安裝到 iPhone／iPad。
4. 記錄裝置型號、iOS／iPadOS 版本、簽名方法及是否成功安裝。

## 格式與引擎

逐一播放以下樣本，記錄狀態面板的引擎、緩衝、音軌、視訊軌及錯誤：

- MP4：Tears of Steel 1080p
- MKV：Tears of Steel 720p
- WebM：Tears of Steel 1080p
- FLAC：Tears of Steel 立體聲配樂
- OGG：Elephants Dream 立體聲配樂

每個樣本至少播放 30 秒。MKV、WebM 及 FLAC 檔案較大，首次緩衝可能較久。

## 控制

- 暫停及續播
- 拖動進度至中段
- 後退及前進 15 秒
- 0.5、1、1.5、2 倍速度
- 切換自動、AVPlayer 優先、FFmpeg 優先後重新載入同一樣本

## 字幕

1. 播放任一影片。
2. 按字幕按鈕開啟外掛測試字幕。
3. 確認畫面底部每 10 秒顯示測試字幕。
4. 查看狀態面板的內嵌字幕軌；樣本如無內嵌字幕，顯示「無」屬預期結果。

## 背景、子母畫面及 AirPlay

- FLAC 或 OGG 播放時返回主畫面及鎖屏，確認聲音、控制中心及耳機控制。
- 影片播放時按子母畫面，離開 app 後確認小視窗及聲音。
- 按 AirPlay 選擇可用裝置，記錄影像與聲音是否同時輸出；如 FFmpeg 引擎只有聲音，請記錄樣本及引擎。

## 回報格式

請按樣本記錄：成功／失敗、引擎、錯誤文字、裝置及系統版本。介面或狀態異常時，附上截圖最有幫助。
