# Koyomi 圖標資產

設計語言：和紙底、靛藍月相、細曆線、朱紅印記。呼應 Koyomi（曆）的歲月與日子意象，保持 minimalist、留白及小尺寸可辨認；不使用 Internet Archive 官方 logo。

## 已入 iPhone／iPad IPA

- `Koyomi/Assets.xcassets/AppIcon.appiconset/`：iPhone、iPad 及 1024 marketing icon 完整尺寸。
- 正方形預覽：`preview-square-1024.png`、`docs/assets/koyomi-icon-square.png`。

## tvOS 預備資產（未入今次 iOS IPA）

- Layered icon 後層：`tvOS/layer-back-400x240.png`、`tvOS/layer-back-800x480.png`
- Layered icon 中層：`tvOS/layer-middle-400x240.png`、`tvOS/layer-middle-800x480.png`
- Layered icon 前層：`tvOS/layer-front-400x240.png`、`tvOS/layer-front-800x480.png`
- Top Shelf：`tvOS/top-shelf-1920x720.png`、`tvOS/top-shelf-3840x1440.png`
- 橫向預覽：`preview-wide-1600x600.png`、`docs/assets/koyomi-icon-wide.png`

建立 tvOS target 時，將三層放入 tvOS Brand Assets 的 App Icon layered image set，並將 Top Shelf 放入對應 image set；今次不預置 tvOS asset catalog，避免影響 iOS build。

## 可編輯源檔

- `source/koyomi-icon-square.svg`
- `source/koyomi-icon-wide.svg`
- `generate_icons.py`：重新生成全部 PNG 的腳本。
