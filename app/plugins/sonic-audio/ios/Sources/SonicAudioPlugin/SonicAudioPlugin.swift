import Foundation
import AVFoundation
import Accelerate
import UIKit
import UserNotifications
import Capacitor
import GGWave

/// Native audio for SonicChat: ggwave encode/decode on AVAudioEngine.
///
/// Why native: in a web view iOS mutes Web Audio with the silent switch, applies voice
/// processing to the mic and needs a tap before audio starts. Here the session is
/// playAndRecord + measurement mode (no voice processing, ignores the silent switch)
/// and output is forced to the built-in speaker.
///
/// JS API (window.Capacitor.registerPlugin('SonicAudio')):
///   start() -> {mic: Bool, sampleRate}
///   send({codes:[Int], protocol:Int, volume:Int}) -> {duration}   resolves when played back
///   beep({volume:Int})
///   setBackground({enabled:Bool}) -> {enabled, notifications}
///   getBackground() -> {enabled}
///   drainPending() -> {packets:[{codes:[Int], t:ms}]}    packets heard while the app was in background
///   events: "packet" {codes:[Int]}, "level" {bins:[Float], peak:Float}
@objc(SonicAudioPlugin)
public class SonicAudioPlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "SonicAudioPlugin"
    public let jsName = "SonicAudio"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "start", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "send", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "beep", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "setBackground", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "getBackground", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "drainPending", returnType: CAPPluginReturnPromise)
    ]

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let outFormat = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    private let rxQueue = DispatchQueue(label: "sonicchat.rx")
    /// All AVAudioSession / AVAudioEngine work runs here: activating the session can block
    /// for a long time (seen in the simulator), and on the main queue that freezes the web view.
    private let audioQueue = DispatchQueue(label: "sonicchat.audio", qos: .userInitiated)
    private var rx: ggwave_Instance = -1
    private var tx: ggwave_Instance = -1
    private var rxRate: Double = 0
    private var wantRunning = false
    private var micGranted = false
    private var tapInstalled = false
    private var appActive = true
    private var backgroundEnabled = false
    private var pending: [[String: Any]] = []
    private var lastNotify: Date = .distantPast
    private var lastLevel: CFTimeInterval = 0
    private var history: [Float] = []

    // spectrum
    private let fftN = 2048
    private let fftLog2n: vDSP_Length = 11
    private lazy var fftSetup = vDSP_create_fftsetup(fftLog2n, FFTRadix(kFFTRadix2))!
    private lazy var window: [Float] = {
        var w = [Float](repeating: 0, count: fftN)
        vDSP_hann_window(&w, vDSP_Length(fftN), Int32(vDSP_HANN_NORM))
        return w
    }()

    override public func load() {
        ggwave_setLogFile(nil)
        backgroundEnabled = UserDefaults.standard.bool(forKey: "sonicchat.background")
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outFormat)
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(didEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(willEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(onInterruption(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        nc.addObserver(self, selector: #selector(onMediaReset), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        nc.addObserver(self, selector: #selector(onConfigChange), name: .AVAudioEngineConfigurationChange, object: engine)
    }

    // MARK: - JS methods

    /// Simulator: no usable audio hardware (activating the session blocks forever), so sound
    /// is looped back in software: every played wave goes straight into the decoder.
    #if targetEnvironment(simulator)
    private let simLoopback = true
    #else
    private let simLoopback = false
    #endif

    @objc func start(_ call: CAPPluginCall) {
        if simLoopback {
            audioQueue.async {
                self.micGranted = true
                self.wantRunning = true
                self.ensureTx()
                self.rxQueue.sync { self.setupRx(rate: 48000) }
                call.resolve(["mic": true, "sampleRate": 48000, "loopback": true,
                              "selftest": ProcessInfo.processInfo.arguments.contains("-selftest"),
                              "demo": UserDefaults.standard.integer(forKey: "demo")])
            }
            return
        }
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
            self.audioQueue.async {
                self.micGranted = granted
                self.wantRunning = true
                do {
                    try self.startEngine()
                    call.resolve(["mic": granted, "sampleRate": self.rxRate])
                } catch {
                    call.reject("audio start failed: \(error.localizedDescription)")
                }
            }
        }
    }

    @objc func send(_ call: CAPPluginCall) {
        guard let codes = call.getArray("codes", Int.self), !codes.isEmpty else {
            call.reject("missing codes"); return
        }
        let proto = call.getInt("protocol") ?? Int(GGWAVE_PROTOCOL_ULTRASOUND_FASTEST.rawValue)
        let volume = max(1, min(100, call.getInt("volume") ?? 30))
        self.audioQueue.async {
            do { try self.ensureEngine() } catch { call.reject("audio not running"); return }
            let payload = codes.map { UInt8(truncatingIfNeeded: $0) }
            let pid = ggwave_ProtocolId(rawValue: UInt32(proto))
            let nBytes = payload.withUnsafeBytes {
                ggwave_encode(self.tx, $0.baseAddress, Int32(payload.count), pid, Int32(volume), nil, 1)
            }
            guard nBytes > 0 else { call.reject("encode failed"); return }
            var wave = [Float](repeating: 0, count: Int(nBytes) / MemoryLayout<Float>.size)
            let ok = payload.withUnsafeBytes { p in
                wave.withUnsafeMutableBytes { w in
                    ggwave_encode(self.tx, p.baseAddress, Int32(payload.count), pid, Int32(volume), w.baseAddress, 0)
                }
            }
            guard ok > 0 else { call.reject("encode failed"); return }
            self.play(wave) { call.resolve(["duration": Double(wave.count) / 48000]) }
        }
    }

    @objc func beep(_ call: CAPPluginCall) {
        let volume = Float(max(5, min(100, call.getInt("volume") ?? 30))) / 100
        self.audioQueue.async {
            do { try self.ensureEngine() } catch { call.reject("audio not running"); return }
            let sr: Float = 48000
            let len = Int(sr * 0.18)
            var wave = [Float](repeating: 0, count: Int(sr * 0.5))
            for start in [0, Int(sr * 0.3)] {
                for i in 0..<len where start + i < wave.count {
                    let t = Float(i) / sr
                    let env = min(1, min(t, 0.18 - t) * 200)   // short fade in/out, no clicks
                    wave[start + i] = sinf(2 * .pi * 880 * t) * volume * 0.6 * env
                }
            }
            self.play(wave) { call.resolve() }
        }
    }

    @objc func setBackground(_ call: CAPPluginCall) {
        let enabled = call.getBool("enabled") ?? false
        backgroundEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "sonicchat.background")
        guard enabled else { call.resolve(["enabled": false, "notifications": false]); return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            call.resolve(["enabled": true, "notifications": granted])
        }
    }

    @objc func getBackground(_ call: CAPPluginCall) {
        call.resolve(["enabled": backgroundEnabled])
    }

    @objc func drainPending(_ call: CAPPluginCall) {
        rxQueue.async {
            let p = self.pending
            self.pending.removeAll()
            call.resolve(["packets": p])
        }
    }

    // MARK: - engine

    private func configureSession() throws {
        let s = AVAudioSession.sharedInstance()
        if micGranted {
            // measurement = no AGC / noise suppression / echo cancellation; playAndRecord ignores the silent switch
            try s.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .mixWithOthers])
        } else {
            try s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        }
        try? s.setPreferredSampleRate(48000)
        try s.setActive(true)
        if micGranted { try? s.overrideOutputAudioPort(.speaker) }
    }

    private func ensureTx() {
        if tx < 0 {
            var p = ggwave_getDefaultParameters()
            p.sampleRateOut = 48000
            p.sampleRate = 48000
            p.sampleFormatOut = GGWAVE_SAMPLE_FORMAT_F32
            p.operatingMode = Int32(GGWAVE_OPERATING_MODE_TX)
            tx = ggwave_init(p)
        }
    }

    private func startEngine() throws {
        try configureSession()
        ensureTx()
        if micGranted && !tapInstalled {
            let input = engine.inputNode
            let fmt = input.outputFormat(forBus: 0)
            if fmt.sampleRate > 0 {
                rxQueue.sync { self.setupRx(rate: fmt.sampleRate) }
                input.installTap(onBus: 0, bufferSize: 4096, format: fmt) { [weak self] buf, _ in
                    guard let self = self, let ch = buf.floatChannelData?[0] else { return }
                    let samples = Array(UnsafeBufferPointer(start: ch, count: Int(buf.frameLength)))
                    self.rxQueue.async { self.process(samples) }
                }
                tapInstalled = true
            }
        }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    private func ensureEngine() throws {
        if simLoopback { ensureTx(); return }
        if !engine.isRunning { try startEngine() }
    }

    private func stopEngine() {
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        player.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func setupRx(rate: Double) {
        if rx >= 0 && rate == rxRate { return }
        if rx >= 0 { ggwave_free(rx) }
        var p = ggwave_getDefaultParameters()
        p.sampleRateInp = Float(rate)
        p.sampleRate = 48000
        p.sampleFormatInp = GGWAVE_SAMPLE_FORMAT_F32
        p.operatingMode = Int32(GGWAVE_OPERATING_MODE_RX)
        rx = ggwave_init(p)
        rxRate = rate
        history.removeAll()
    }

    private func play(_ wave: [Float], done: @escaping () -> Void) {
        guard !wave.isEmpty,
              let buf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(wave.count)) else { done(); return }
        if simLoopback {
            // feed the decoder in mic-sized chunks at real-time pace, then ~1 s of silence
            // so the level meter / busy detection settle like they would with a real mic
            let padded = wave + [Float](repeating: 0, count: 48000)
            let t0 = DispatchTime.now()
            stride(from: 0, to: padded.count, by: 4096).forEach { i in
                let chunk = Array(padded[i..<min(padded.count, i + 4096)])
                rxQueue.asyncAfter(deadline: t0 + Double(i + chunk.count) / 48000) { self.process(chunk) }
            }
            audioQueue.asyncAfter(deadline: .now() + Double(wave.count) / 48000) { done() }
            return
        }
        buf.frameLength = AVAudioFrameCount(wave.count)
        wave.withUnsafeBufferPointer { src in
            buf.floatChannelData![0].update(from: src.baseAddress!, count: wave.count)
        }
        player.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { _ in
            done()
        }
        if !player.isPlaying { player.play() }
    }

    // MARK: - receive (rxQueue)

    private func process(_ samples: [Float]) {
        guard rx >= 0 else { return }
        var out = [UInt8](repeating: 0, count: 256)
        let n = samples.withUnsafeBytes { w in
            out.withUnsafeMutableBytes { o in
                ggwave_ndecode(rx, w.baseAddress, Int32(w.count), o.baseAddress, 256)
            }
        }
        if n > 0 { deliver(out[0..<Int(n)].map { Int($0) }) }

        // spectrum for the monitor / busy detection, ~12 times a second while in foreground
        history.append(contentsOf: samples)
        if history.count > fftN { history.removeFirst(history.count - fftN) }
        let now = CACurrentMediaTime()
        if appActive && history.count == fftN && now - lastLevel > 0.08 {
            lastLevel = now
            let bins = spectrum(history, rate: rxRate)
            notifyListeners("level", data: ["bins": bins, "peak": bins.max() ?? -120])
        }
    }

    private func deliver(_ codes: [Int]) {
        if appActive {
            notifyListeners("packet", data: ["codes": codes])
            return
        }
        pending.append(["codes": codes, "t": Date().timeIntervalSince1970 * 1000])
        if pending.count > 200 { pending.removeFirst(pending.count - 200) }
        notifyBackground(codes)
    }

    /// 14-21 kHz in 64 bands, roughly dBFS (same scale the web analyser uses: about -120...-30)
    private func spectrum(_ x: [Float], rate: Double) -> [Float] {
        let half = fftN / 2
        var frame = [Float](repeating: 0, count: fftN)
        vDSP_vmul(x, 1, window, 1, &frame, 1, vDSP_Length(fftN))
        var re = [Float](repeating: 0, count: half)
        var im = [Float](repeating: 0, count: half)
        var mags = [Float](repeating: 0, count: half)
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var sc = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                frame.withUnsafeBufferPointer { fp in
                    fp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                        vDSP_ctoz($0, 2, &sc, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(fftSetup, &sc, 1, fftLog2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&sc, 1, &mags, 1, vDSP_Length(half))
            }
        }
        let binHz = rate / Double(fftN)
        let lo = Int(14000 / binHz), hi = min(half - 1, Int(min(21000, rate / 2) / binHz))
        let bands = 64
        let norm = Float(fftN * fftN)
        var res = [Float](repeating: -120, count: bands)
        guard hi > lo else { return res }
        for b in 0..<bands {
            let a = lo + (hi - lo) * b / bands
            let e = max(a + 1, lo + (hi - lo) * (b + 1) / bands)
            var m: Float = 0
            for i in a..<e { m = max(m, mags[i]) }
            res[b] = max(-120, 10 * log10f(m / norm + 1e-14))
        }
        return res
    }

    /// Local notification while in background. Public messages can be shown;
    /// private ones are encrypted, so only say that one arrived. Receipts are silent.
    private func notifyBackground(_ codes: [Int]) {
        let b = unpack7(codes)
        guard let type = b.first, type == 1 || type == 2 else { return }
        guard Date().timeIntervalSince(lastNotify) > 3 else { return }
        lastNotify = Date()
        let content = UNMutableNotificationContent()
        content.title = "SonicChat"
        if type == 1 && b.count >= 10 {
            let nl = Int(b[9])
            let nameEnd = min(b.count, 10 + nl)
            let name = String(decoding: b[10..<nameEnd], as: UTF8.self)
            let text = String(decoding: b[nameEnd...], as: UTF8.self)
            content.body = "\(name.isEmpty ? "ANON" : name): \(text)"
        } else {
            content.body = "收到一則私密訊息"
        }
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    /// Inverse of the 7-bit packing in index.html (ggwave payloads are kept to 0...127)
    private func unpack7(_ codes: [Int]) -> [UInt8] {
        var out: [UInt8] = []
        var acc = 0, n = 0
        for c in codes {
            acc = (acc << 7) | (c & 127); n += 7
            if n >= 8 { n -= 8; out.append(UInt8((acc >> n) & 255)); acc &= (1 << n) - 1 }
        }
        return out
    }

    // MARK: - lifecycle

    @objc private func didEnterBackground() {
        appActive = false
        audioQueue.async {
            if !self.backgroundEnabled && self.wantRunning { self.stopEngine() }
        }
    }

    @objc private func willEnterForeground() {
        appActive = true
        audioQueue.async {
            if self.wantRunning { try? self.startEngine() }
        }
    }

    @objc private func onInterruption(_ n: Notification) {
        guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .ended && wantRunning && (appActive || backgroundEnabled) {
            self.audioQueue.async { try? self.startEngine() }
        }
    }

    @objc private func onConfigChange() {
        // route or sample-rate change: reinstall the tap with the new input format
        self.audioQueue.async {
            guard self.wantRunning, self.appActive || self.backgroundEnabled else { return }
            if self.tapInstalled { self.engine.inputNode.removeTap(onBus: 0); self.tapInstalled = false }
            try? self.startEngine()
        }
    }

    @objc private func onMediaReset() {
        self.audioQueue.async {
            self.tapInstalled = false
            if self.wantRunning { try? self.startEngine() }
        }
    }
}
