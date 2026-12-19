# 音波聊天 SonicChat（原型）

用近超音波（約 15–20 kHz）在附近裝置間傳短訊息，不需帳號。基於 [ggwave](https://github.com/ggerganov/ggwave)。

## 功能
- 公開頻道：附近開著頁面的人都收得到
- 私密群組：12 位數字密碼 → PBKDF2 → AES-GCM，可用數字、QR code、連結、金鑰檔分享
- 裝置 ID：首次開啟產生 P-256 金鑰，取公鑰 SHA-256 前 4 bytes
- 訊息順序：發送者序號 + 邏輯時鐘（Lamport）排序，跳號會提示漏收
- 對講機模式：偵測到頻段有訊號時暫停發送，排隊等頻道空閒
- 可選轉發：每則只轉一次；等待期間聽到別人已轉發就不再轉，延伸距離
- 送達回條：收到的人自動回傳 9 bytes 回條（訊息雜湊前 4 bytes＋自己 ID，不含內容），每則最多 3 人回；發送端顯示「✓ N 人收到」，15 秒沒回條顯示「沒有收到回條」
- 防重複：送出鍵防連點、同一則不重複排隊、兩分鐘內送相同內容會先確認；「再送一次」用同一個封包，已收到的人不會重複顯示
- 喇叭提示：首次開啟提醒開音量／關靜音／拔耳機，附「測試喇叭」（可聽見的嗶聲）；開著接收時若本機沒聽到自己送出的訊號，標示「喇叭可能沒開」

- 介面：Amber Ops 終端機風格（VT323 像素字、掃描線），配色 [Apprentice](https://terminalcolors.com/themes/apprentice/default/)；只用 ASCII 符號，不用 emoji
- 麥克風預設開啟：開頁面就要求權限，第一次點畫面時開始接收（瀏覽器規定）；header 的 `MIC ON / TAP / OFF` 顯示狀態
- 訊號監視器預設收起，`[SCAN +]` 展開；收起時 header 有小訊號條
- 序號依頻道分開計算，避免在私密群組發言造成公開頻道誤判漏收

## 限制
- 每則最多 122 bytes（公開約 30 個中文字，私密約 20 個字）
- 超音波最快模式一則約 2–5 秒
- 麥克風需要 https 或 localhost；iOS 需保持畫面在前景

## 部署到 GitHub Pages（給 Claude Code）
在這個資料夾執行：

```
gh repo create sonicchat --public --source=. --push
gh api repos/{owner}/sonicchat/pages -X POST -f "source[branch]=main" -f "source[path]=/"
```

（若還沒 git init：先 `git init -b main && git add . && git commit -m "init"`）
幾分鐘後網址為 `https://<你的帳號>.github.io/sonicchat/`。

## 本地測試
`python3 -m http.server 8000` 後開 http://localhost:8000（電腦端可收發；手機需 https）。

## iPhone app（`app/`）
Capacitor 8 包住同一個 `index.html`，音訊改走原生（`app/plugins/sonic-audio`：AVAudioEngine＋ggwave C++）。和網頁版互通。
- 不受靜音開關影響、固定從喇叭出聲、關掉語音處理；開 app 就接收，不用點畫面
- 設定裡的「背景接收」（預設關）：螢幕關掉也繼續收，收到訊息跳通知（公開訊息顯示內容，私密只顯示「收到一則私密訊息」）

建置（需要 Xcode）：
```
cd app
npm install
npm run sync     # 由 ../index.html 產生 www/（離線、不用 CDN）並同步到 iOS 專案
npm run open     # 用 Xcode 開啟
```
Xcode 裡：Signing & Capabilities 選自己的 Team（免費 Apple ID 即可，7 天後要重新安裝）→ 接上 iPhone → Run。iPhone 要開「開發者模式」。

### 模擬器

模擬器沒有可用的音訊硬體（啟動音訊會卡住），所以 app 在模擬器裡會自動改走**軟體迴路**：送出的聲音直接餵給解碼器，不經喇叭／麥克風，可以測完整的編碼→解碼→畫面流程（會看到 [ECHO OK]）。啟動參數加 `-selftest` 會自動送一則測試訊息：

```
xcrun simctl launch <模擬器 UDID> com.jchang6513.sonicchat -selftest
```

喇叭、靜音開關、背景接收這些只能在真的 iPhone 上測。

## 隱私權政策

https://jchang6513.github.io/sonicchat/privacy.html （`privacy.html`）：不收集任何資料、沒有伺服器，麥克風只在本機即時解碼。App Store Connect 的「App 隱私權」可填「不收集資料」。

## 上架素材

`app/store/`：App Store 截圖（6.9 吋，1320x2868，在模擬器以 `-demo 1..4` 拍攝）與 icon 原始檔（`icon.html`，VT323 字型繪製）。重拍截圖：

```
xcrun simctl status_bar <UDID> override --time 9:41 --batteryState charged --batteryLevel 100
xcrun simctl launch <UDID> com.jchang6513.sonicchat -demo 1   # 1 公開頻道 2 發送中＋頻譜 3 加密群組 4 設定
xcrun simctl io <UDID> screenshot 1.png
```
