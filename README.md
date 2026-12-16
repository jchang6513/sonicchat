# 音波聊天 SonicChat（原型）

用近超音波（約 15–20 kHz）在附近裝置間傳短訊息，不需帳號。基於 [ggwave](https://github.com/ggerganov/ggwave)。

## 功能
- 公開頻道：附近開著頁面的人都收得到
- 私密群組：12 位數字密碼 → PBKDF2 → AES-GCM，可用數字、QR code、連結、金鑰檔分享
- 裝置 ID：首次開啟產生 P-256 金鑰，取公鑰 SHA-256 前 4 bytes
- 訊息順序：發送者序號 + 邏輯時鐘（Lamport）排序，跳號會提示漏收
- 對講機模式：偵測到頻段有訊號時暫停發送，排隊等頻道空閒
- 可選轉發：每則只轉一次，延伸距離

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
