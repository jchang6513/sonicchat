# sonic-audio

SonicChat 的 iOS 原生音訊外掛（Capacitor 8，SPM）。用 AVAudioEngine 播放與錄音，ggwave v0.4.0 的 C++ 核心（`ios/Sources/GGWave`，MIT，與網頁版 npm `ggwave@0.4.0` 同版本）做編碼與解碼。

- 音訊設定：`playAndRecord` + `measurement` 模式（不受靜音開關影響、關掉語音處理），輸出固定走手機喇叭
- JS API 寫在 `SonicAudioPlugin.swift` 開頭的註解
