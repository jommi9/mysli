import AVFoundation
import Foundation

/// Records the default input device to a file via AVAudioEngine, encoding AAC
/// mono. Buffers stream straight to disk — nothing is held in memory, so
/// session length is unbounded.
///
/// When the input device changes mid-call (AirPods connecting, switching to
/// the phone, or a call app putting a headset into call mode), macOS stops
/// the engine and posts a configuration change. Capture is then rebuilt on
/// whatever the input is now and carries on into the same file (see
/// `TrackWriter`); before, the track simply ended there. The session's
/// watchdog calls `restart` too if buffers stop arriving for any other
/// reason.
///
/// With voice processing on (opt-in), Apple's echo canceller subtracts
/// speaker playback from the mic so the system track doesn't bleed into the
/// mic track. VoiceProcessingIO is a duplex unit, not an input effect: it
/// needs a rendered output path and one explicit mono client format on both
/// sides, or it silently delivers zeroed buffers (rca-001). A first-second
/// liveness check catches routes where even the correct graph stays silent
/// and restarts capture raw. Restarts after a device change always capture
/// raw: a route change is exactly when the voice unit is least reliable.
final class MicRecorder: @unchecked Sendable {
    enum RecorderError: Error, CustomStringConvertible {
        case engineStartFailed(Error)
        /// The format's description: errors are Sendable, AVAudioFormat
        /// isn't on every SDK.
        case formatUnsupported(String)

        var description: String {
            switch self {
            case .engineStartFailed(let e): return "mic engine start failed: \(e)"
            case .formatUnsupported(let f): return "can't downmix mic format \(f)"
            }
        }
    }

    private var engine = AVAudioEngine()
    private var writer: TrackWriter?
    private var url: URL?
    private var configObserver: NSObjectProtocol?
    private var restartPending = false
    private(set) var isRecording = false
    /// How many times capture was rebuilt this session.
    private(set) var restarts = 0
    /// Told why each time capture is rebuilt (main thread), for the
    /// session's log.
    var onRestart: ((String) -> Void)?
    /// Wall-clock time of the first captured buffer — the track's true start,
    /// used to offset-align the two tracks' transcript timestamps.
    var firstBufferAt: Date? { writer?.firstBufferAt }
    /// When audio last arrived; the watchdog's signal.
    var lastBufferAt: Date? { writer?.lastBufferAt }
    /// Receives every mono buffer after it is written, on the capture
    /// thread. Set before `start`. Used by the live transcript.
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?

    // Liveness check state (voice-processing path only). Written from the tap
    // callback, read on main when deciding to fall back.
    private var livenessFrames = 0
    private var livenessPeak: Float = 0
    private var livenessSettled = false

    /// Start capturing the mic, encoding AAC into `url` (use a .caf extension
    /// — CAF needs no finalization pass, so a crash loses nothing written).
    func start(writingTo url: URL) throws {
        guard !isRecording else { return }
        self.url = url
        try attach(voiceProcessing: Config.micVoiceProcessing())
        isRecording = true
    }

    /// Stop capturing and finalize the file. Idempotent.
    func stop() {
        guard isRecording else { return }
        isRecording = false
        detachEngine()
        writer = nil
    }

    /// Rebuild capture on the current default input, writing on into the
    /// same file. Main thread.
    func restart(reason: String) {
        guard isRecording else { return }
        restarts += 1
        FileHandle.standardError.write(Data("mic: restarting capture (\(reason))\n".utf8))
        onRestart?(reason)
        detachEngine()
        writer?.resumeAfterGap()
        do {
            try attach(voiceProcessing: false)
        } catch {
            FileHandle.standardError.write(Data("mic: restart failed: \(error)\n".utf8))
        }
    }

    // MARK: -

    /// Build the engine graph and start capture. The file is created on the
    /// first call and kept across restarts.
    private func attach(voiceProcessing: Bool) throws {
        engine = AVAudioEngine()
        let input = engine.inputNode

        var voice = voiceProcessing
        if voice {
            do {
                try input.setVoiceProcessingEnabled(true)
                // The live voice unit makes macOS treat the session like a
                // call and duck all other audio — meetings played through the
                // speakers would get quieter the moment recording starts.
                input.voiceProcessingOtherAudioDuckingConfiguration =
                    .init(enableAdvancedDucking: false, duckingLevel: .min)
            } catch {
                FileHandle.standardError.write(Data(
                    "warning: mic voice processing unavailable (\(error)) — recording raw mic\n".utf8
                ))
                voice = false
            }
        }
        let inputFormat = input.outputFormat(forBus: 0)

        // One explicit mono client format. With voice processing this is the
        // Voice I/O boundary format on both sides of the duplex unit — never
        // accept the inherited multichannel route format (a 9-channel device
        // yielded digital silence). Raw capture downmixes to the same shape;
        // speech models want one channel anyway.
        guard inputFormat.sampleRate > 0, let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: inputFormat.sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw RecorderError.formatUnsupported("\(inputFormat)")
        }

        if writer == nil, let url {
            writer = try TrackWriter(url: url, format: monoFormat)
        }

        if voice {
            // Complete the duplex graph: VoiceProcessingIO must render to an
            // output device or the input side never produces audio. The mixer
            // has no sources — nothing is monitored or played — its connection
            // exists solely to give the unit a formatted output path.
            engine.connect(engine.mainMixerNode, to: engine.outputNode, format: monoFormat)
            livenessFrames = 0
            livenessPeak = 0
            livenessSettled = false
            installVoiceTap(on: input, format: monoFormat)
        } else {
            input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
                guard let self, let written = self.writer?.write(buffer) else { return }
                self.onBuffer?(written)
            }
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw RecorderError.engineStartFailed(error)
        }
        watchConfiguration()

        let report = "mic: voiceProcessing=\(input.isVoiceProcessingEnabled) "
            + "input=\(inputFormat) file=\(writer?.format.description ?? "-")\n"
        FileHandle.standardError.write(Data(report.utf8))
    }

    private func detachEngine() {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
        configObserver = nil
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
    }

    /// macOS stops the engine when the input device or its format changes.
    /// Several changes often arrive together (a headset switching profiles),
    /// so the restart waits for them to settle.
    private func watchConfiguration() {
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            guard let self, !self.restartPending else { return }
            self.restartPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                self.restartPending = false
                self.restart(reason: "audio input changed")
            }
        }
    }

    /// Voice-processing path: the unit converts to the mono client format
    /// itself, so tapped buffers write straight to the file. Tracks signal
    /// peak over the first second — an unsupported route (device pair, macOS
    /// AUVPAggregate defects) delivers callbacks full of digital zeros, and
    /// the only recovery is restarting raw.
    private func installVoiceTap(on input: AVAudioInputNode, format: AVAudioFormat) {
        let checkFrames = Int(format.sampleRate)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            if !self.livenessSettled {
                let frames = Int(buffer.frameLength)
                if let data = buffer.floatChannelData?[0] {
                    for i in 0..<frames {
                        self.livenessPeak = max(self.livenessPeak, abs(data[i]))
                    }
                }
                self.livenessFrames += frames
                if self.livenessFrames >= checkFrames {
                    self.livenessSettled = true
                    if self.livenessPeak == 0 {
                        DispatchQueue.main.async { self.restart(reason: "voice processing delivered silence") }
                        return
                    }
                }
            }
            guard let written = self.writer?.write(buffer) else { return }
            self.onBuffer?(written)
        }
    }
}
