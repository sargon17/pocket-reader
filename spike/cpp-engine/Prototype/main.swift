// Spike: play one sentence through PocketTTS.cpp's C FFI, with the same
// AVAudioEngine graph as Sources/PocketReader/Speaker.swift (24 kHz mono float,
// AVAudioPlayerNode -> AVAudioUnitTimePitch -> main mixer).
//
// The dylibs sit in Contents/Frameworks and are loaded with dlopen, so the app
// target needs no link-time dependency on ONNX Runtime.
//
// Usage: PocketTTSProto <models_dir> <voices_dir> [text]   (voices_dir holds michael.kv)
import AVFoundation
import Foundation

typealias CreateFn = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?,
                                     UnsafePointer<CChar>?, Float, Int32, Int32) -> UnsafeMutableRawPointer?
typealias StartFn = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> UnsafeMutableRawPointer?
typealias ReadFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeMutablePointer<Float>?>?,
                                   UnsafeMutablePointer<Int32>?) -> Int32
typealias VoidFn = @convention(c) (UnsafeMutableRawPointer?) -> Void
typealias FreeFn = @convention(c) (UnsafeMutablePointer<Float>?) -> Void

func sym<T>(_ h: UnsafeMutableRawPointer, _ name: String, _: T.Type) -> T {
    guard let p = dlsym(h, name) else { fatalError("missing symbol \(name)") }
    return unsafeBitCast(p, to: T.self)
}

let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: PocketTTSProto <models_dir> <voices_dir> [text]"); exit(2) }
let modelsDir = args[1], voicesDir = args[2]
let text = args.count > 3 ? args[3] : "Pocket Reader is now speaking through the C plus plus engine, inside a signed app."

let t0 = Date()
let libPath = Bundle.main.privateFrameworksPath.map { "\($0)/libpocket_tts.dylib" } ?? "libpocket_tts.dylib"
guard let lib = dlopen(libPath, RTLD_NOW) else { fatalError("dlopen failed: \(String(cString: dlerror()))") }
let create = sym(lib, "ptt_create", CreateFn.self)
let start = sym(lib, "ptt_stream_start", StartFn.self)
let read = sym(lib, "ptt_stream_read", ReadFn.self)
let end = sym(lib, "ptt_stream_end", VoidFn.self)
let destroy = sym(lib, "ptt_destroy", VoidFn.self)
let freeAudio = sym(lib, "ptt_free_audio", FreeFn.self)

// "mixed": FP32 flow_lm_main, INT8 flow head and decoder. english_2026-10 wants temperature 0.3.
guard let tts = create(modelsDir, voicesDir, "\(modelsDir)/tokenizer.model", "mixed", 0.3, 1, 0) else {
    fatalError("ptt_create failed")
}
let loaded = Date().timeIntervalSince(t0)

let engine = AVAudioEngine()
let player = AVAudioPlayerNode()
let timePitch = AVAudioUnitTimePitch()
let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
engine.attach(player); engine.attach(timePitch)
engine.connect(player, to: timePitch, format: format)
engine.connect(timePitch, to: engine.mainMixerNode, format: format)
timePitch.bypass = true
try engine.start()
player.play()

let t1 = Date()
guard let stream = start(tts, text, "michael") else { fatalError("ptt_stream_start failed") }
var firstAudio: TimeInterval?
var frames = 0
let done = DispatchSemaphore(value: 0)
var pending = 0
let lock = NSLock()
while true {
    var ptr: UnsafeMutablePointer<Float>?
    var n: Int32 = 0
    let rc = read(stream, &ptr, &n)
    if rc < 0 { fatalError("generation failed") }
    guard rc == 1, let ptr, n > 0 else { break }
    if firstAudio == nil { firstAudio = Date().timeIntervalSince(t1) }
    let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
    buf.frameLength = AVAudioFrameCount(n)
    buf.floatChannelData![0].update(from: ptr, count: Int(n))
    freeAudio(ptr)
    frames += Int(n)
    lock.lock(); pending += 1; lock.unlock()
    player.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { _ in
        lock.lock(); pending -= 1; let left = pending; lock.unlock()
        if left == 0 { done.signal() }
    }
}
let genTime = Date().timeIntervalSince(t1)
end(stream)
let audio = Double(frames) / 24_000
print(String(format: "loaded %.2f s, first audio %.0f ms, %.2f s audio generated in %.2f s (%.1fx)",
             loaded, (firstAudio ?? -1) * 1000, audio, genTime, audio / genTime))
if frames > 0 { done.wait() }
print("played to the end")
destroy(tts)
dlclose(lib)
