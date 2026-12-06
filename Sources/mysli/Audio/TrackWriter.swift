@preconcurrency import AVFoundation
import Foundation
import os

/// One track's file on disk. The format is fixed when the file is created;
/// when capture restarts on another device (AirPods connecting or leaving,
/// a call app switching a headset into call mode) buffers arrive in a new
/// format and are converted to the file's. The time a restart took is
/// filled with silence, so the track stays on the wall clock and lines up
/// with the other one.
///
/// `write` runs on the capture thread; the rest is called from main. A
/// lock keeps the two apart.
final class TrackWriter: @unchecked Sendable {
    enum WriterError: Error, CustomStringConvertible {
        case fileCreationFailed(Error)

        var description: String {
            switch self {
            case .fileCreationFailed(let e): return "output file creation failed: \(e)"
            }
        }
    }

    /// The file's processing format (PCM float); the file itself is AAC.
    let format: AVAudioFormat
    private let file: AVAudioFile
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var converterInput: AVAudioFormat?
    private var framesWritten: AVAudioFramePosition = 0
    /// Length of the first buffer: it arrived at `firstBufferAt` but its
    /// audio started that much earlier, which is where the file starts.
    private var firstBufferFrames: AVAudioFramePosition = 0
    private var padNextWrite = false
    private var _firstBufferAt: Date?
    private var _lastBufferAt: Date?
    private var _writeErrors = 0

    /// Longest gap filled with silence. Past this (the Mac slept for hours
    /// mid-recording) the track simply resumes; the other track has the
    /// same gap anyway.
    private static let maxPadSeconds: Double = 3 * 3600

    init(url: URL, format: AVAudioFormat) throws {
        self.format = format
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
        ]
        do {
            file = try AVAudioFile(
                forWriting: url,
                settings: settings,
                commonFormat: format.commonFormat,
                interleaved: format.isInterleaved
            )
        } catch {
            throw WriterError.fileCreationFailed(error)
        }
    }

    /// When the first buffer arrived: the track's true start, used to line
    /// the two tracks up.
    var firstBufferAt: Date? { lock.withLock { _firstBufferAt } }

    /// When the last buffer arrived; nil before the first.
    var lastBufferAt: Date? { lock.withLock { _lastBufferAt } }

    /// Capture is about to restart: the next buffer first pads the gap.
    func resumeAfterGap() {
        lock.withLock { padNextWrite = true }
    }

    /// Write a captured buffer, converting it if it isn't in the file's
    /// format. Returns what was written (in the file's format), for the
    /// live transcript; nil if nothing was.
    @discardableResult
    func write(_ buffer: AVAudioPCMBuffer, at now: Date = Date()) -> AVAudioPCMBuffer? {
        lock.lock()
        defer { lock.unlock() }
        if _firstBufferAt == nil { _firstBufferAt = now }
        _lastBufferAt = now

        guard let out = buffer.format == format ? buffer : convert(buffer), out.frameLength > 0 else {
            return nil
        }
        if framesWritten == 0 { firstBufferFrames = AVAudioFramePosition(out.frameLength) }
        if padNextWrite, let first = _firstBufferAt {
            padNextWrite = false
            // Where this buffer starts on the file's clock (buffers arrive
            // once they're full), minus what's on disk: the gap the restart
            // left.
            let due = AVAudioFramePosition(now.timeIntervalSince(first) * format.sampleRate)
                + firstBufferFrames - AVAudioFramePosition(out.frameLength)
            let gap = min(due - framesWritten, AVAudioFramePosition(Self.maxPadSeconds * format.sampleRate))
            if gap > AVAudioFramePosition(format.sampleRate * 0.2) {
                writeSilence(frames: gap)
            }
        }
        do {
            try file.write(from: out)
            framesWritten += AVAudioFramePosition(out.frameLength)
        } catch {
            _writeErrors += 1
            if _writeErrors == 1 || _writeErrors % 1000 == 0 {
                FileHandle.standardError.write(Data(
                    "\(file.url.lastPathComponent) write failed (\(_writeErrors)×): \(error)\n".utf8
                ))
            }
            return nil
        }
        return out
    }

    // MARK: -

    private func writeSilence(frames: AVAudioFramePosition) {
        let chunk = AVAudioFrameCount(format.sampleRate)
        guard let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return }
        silence.frameLength = chunk
        for c in 0..<Int(format.channelCount) {
            if let data = silence.floatChannelData?[c] {
                data.update(repeating: 0, count: Int(chunk))
            }
        }
        var left = frames
        while left > 0 {
            silence.frameLength = AVAudioFrameCount(min(left, AVAudioFramePosition(chunk)))
            guard (try? file.write(from: silence)) != nil else { return }
            framesWritten += AVAudioFramePosition(silence.frameLength)
            left -= AVAudioFramePosition(silence.frameLength)
        }
        FileHandle.standardError.write(Data(String(
            format: "%@: filled %.1f s gap with silence\n",
            file.url.lastPathComponent, Double(frames) / format.sampleRate
        ).utf8))
    }

    /// Resample and remix to the file's format. One converter per input
    /// format, kept across buffers so the filter state carries over.
    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if converter == nil || converterInput != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            converter?.downmix = true
            converterInput = buffer.format
        }
        guard let converter else { return nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }

        // The converter pulls input inside convert(); hand it this buffer
        // once, then report "no data for now" so its state survives for the
        // next buffer.
        let supplied = OSAllocatedUnfairLock(initialState: false)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            let already = supplied.withLock { state -> Bool in
                defer { state = true }
                return state
            }
            if already {
                inputStatus.pointee = .noDataNow
                return nil
            }
            inputStatus.pointee = .haveData
            return buffer
        }
        return status == .error ? nil : output
    }
}
