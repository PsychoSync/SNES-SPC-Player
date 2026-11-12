import AVFoundation
import CGme
import Foundation

/// Plays SPC music through Game_Music_Emu. An AVAudioEngine source node pulls samples on demand.
final class SPCPlayer {
    enum State {
        case stopped
        case playing
        case paused
    }

    struct PlayerError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// The SPC700 native rate, so the emulator needs no resampling.
    private static let sampleRate: Int32 = 32_000
    private static let chunkFrames = 1_024
    /// Length of the fade-out used when a track is stopped or replaced, about 20 ms.
    private static let fadeFrames = 640
    /// How long to keep a faded-out emulator alive before closing it, which is longer than the fade.
    private static let retireDelay: TimeInterval = 0.1

    private(set) var state: State = .stopped
    private(set) var current: URL?
    /// Called on the main queue when the current track reaches its play length.
    /// The argument is the emulator warning, such as an SPC emulation error, or nil when there is none.
    var onTrackEnded: ((String?) -> Void)?
    /// Called on the main queue after play, pause, resume or stop.
    var onStateChange: (() -> Void)?

    /// Guards the emulator and playback fields shared with the audio thread.
    private let lock = NSLock()
    private var emulator: OpaquePointer?
    private var framesPlayed = 0
    private var endReported = false
    /// A stopped or replaced emulator that is still mixed in with a falling gain.
    private var retiring: OpaquePointer?
    private var retiringFadeLeft = 0
    private var retireToken = 0
    private let scratch = UnsafeMutablePointer<Int16>.allocate(capacity: SPCPlayer.chunkFrames * 2)
    private let fadeScratch = UnsafeMutablePointer<Int16>.allocate(capacity: SPCPlayer.chunkFrames * 2)
    private let engine = AVAudioEngine()

    init() {
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(SPCPlayer.sampleRate), channels: 2)!
        let source = AVAudioSourceNode(format: format) { [unowned self] isSilence, _, frameCount, bufferList in
            self.render(frames: Int(frameCount), into: bufferList, isSilence: isSilence)
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
    }

    deinit {
        scratch.deallocate()
        fadeScratch.deallocate()
    }

    var elapsedSeconds: Double {
        lock.lock()
        defer { lock.unlock() }
        return Double(framesPlayed) / Double(SPCPlayer.sampleRate)
    }

    func play(_ url: URL) throws {
        var error = [CChar](repeating: 0, count: 256)
        guard let opened = cgme_open(url.path, SPCPlayer.sampleRate, &error, Int32(error.count)) else {
            throw PlayerError(message: "\(url.lastPathComponent) could not be opened. \(String(cString: error))")
        }
        guard cgme_start(opened) == 0 else {
            cgme_close(opened)
            throw PlayerError(message: "\(url.lastPathComponent) could not be started.")
        }
        if !engine.isRunning {
            try engine.start()
        }

        lock.lock()
        let previous = emulator
        emulator = opened
        framesPlayed = 0
        endReported = false
        state = .playing
        current = url
        retire(previous)
        lock.unlock()

        notifyStateChange()
    }

    func pause() {
        changeState(from: .playing, to: .paused)
    }

    func resume() {
        changeState(from: .paused, to: .playing)
    }

    func stop() {
        lock.lock()
        let previous = emulator
        emulator = nil
        state = .stopped
        current = nil
        retire(previous)
        lock.unlock()

        notifyStateChange()
    }

    /// Fades out an emulator that is no longer the main output, then closes it. Must be called with `lock` held.
    private func retire(_ emu: OpaquePointer?) {
        guard let emu else { return }
        if let stale = retiring {
            cgme_close(stale)
        }
        retiring = emu
        retiringFadeLeft = SPCPlayer.fadeFrames
        retireToken += 1
        let token = retireToken
        DispatchQueue.main.asyncAfter(deadline: .now() + SPCPlayer.retireDelay) { [weak self] in
            self?.finishRetire(token: token)
        }
    }

    private func finishRetire(token: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard token == retireToken, let old = retiring else { return }
        cgme_close(old)
        retiring = nil
        retiringFadeLeft = 0
    }

    private func changeState(from expected: State, to newState: State) {
        lock.lock()
        let changed = state == expected
        if changed { state = newState }
        lock.unlock()
        if changed { notifyStateChange() }
    }

    private func notifyStateChange() {
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?()
        }
    }

    /// Runs on the audio thread. Renders from the emulator in small chunks without allocating.
    private func render(frames: Int, into bufferList: UnsafeMutablePointer<AudioBufferList>, isSilence: UnsafeMutablePointer<ObjCBool>) {
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        guard buffers.count >= 2,
              let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
              let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return }

        lock.lock()
        defer { lock.unlock() }

        let main = state == .playing ? emulator : nil
        let fading = retiringFadeLeft > 0 ? retiring : nil
        for frame in 0..<frames {
            left[frame] = 0
            right[frame] = 0
        }
        guard main != nil || fading != nil else {
            isSilence.pointee = true
            return
        }

        var offset = 0
        while offset < frames {
            let chunk = min(SPCPlayer.chunkFrames, frames - offset)
            if let emu = main {
                _ = cgme_play(emu, Int32(chunk), scratch)
                for index in 0..<chunk {
                    left[offset + index] = Float(scratch[index * 2]) / 32768
                    right[offset + index] = Float(scratch[index * 2 + 1]) / 32768
                }
            }
            if let old = fading, retiringFadeLeft > 0 {
                _ = cgme_play(old, Int32(chunk), fadeScratch)
                for index in 0..<chunk where retiringFadeLeft > 0 {
                    let gain = Float(retiringFadeLeft) / Float(SPCPlayer.fadeFrames)
                    left[offset + index] += gain * Float(fadeScratch[index * 2]) / 32768
                    right[offset + index] += gain * Float(fadeScratch[index * 2 + 1]) / 32768
                    retiringFadeLeft -= 1
                }
            }
            offset += chunk
        }
        isSilence.pointee = false

        guard let emu = main else { return }
        framesPlayed += frames

        if cgme_track_ended(emu) != 0, !endReported {
            endReported = true
            let warning = cgme_warning(emu).map { String(cString: $0) }
            DispatchQueue.main.async { [weak self] in
                self?.onTrackEnded?(warning)
            }
        }
    }
}

