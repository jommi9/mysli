import AVFoundation
import CoreAudio
import Foundation

/// Records system audio output to a file via a Core Audio process tap
/// (macOS 14.2+). No virtual device, no kernel extension — the tap mixes the
/// selected processes' output to stereo and hands us buffers through a
/// private aggregate device. First use triggers the one-time "System Audio
/// Recording" TCC prompt and lights the purple recording indicator while
/// active.
///
/// Which processes the tap hears is a `TapScope`: by default everything
/// except media players, or only the listed apps. Processes come and go
/// during a meeting (a browser spins up its audio helper when the call
/// connects), so the tap's process list follows Core Audio's process list
/// for the whole session.
///
/// When the default output device changes (AirPods connecting or leaving)
/// or the tap's format changes, the tap and its aggregate device are rebuilt
/// and capture carries on into the same file (see `TrackWriter`). Before,
/// the aggregate device could stop delivering audio for the rest of the
/// call with nothing noticing. The session's watchdog calls `restart` too
/// if buffers stop arriving for any other reason.
final class SystemAudioRecorder: @unchecked Sendable {
    enum RecorderError: Error, CustomStringConvertible {
        case tapCreationFailed(OSStatus)
        case tapFormatUnreadable(OSStatus)
        case aggregateCreationFailed(OSStatus)
        case ioProcCreationFailed(OSStatus)
        case deviceStartFailed(OSStatus)

        var description: String {
            switch self {
            case .tapCreationFailed(let s):
                return "process tap creation failed (OSStatus \(s)) — check System Settings → Privacy & Security → Screen & System Audio Recording"
            case .tapFormatUnreadable(let s): return "couldn't read tap stream format (OSStatus \(s))"
            case .aggregateCreationFailed(let s): return "aggregate device creation failed (OSStatus \(s))"
            case .ioProcCreationFailed(let s): return "IO proc creation failed (OSStatus \(s))"
            case .deviceStartFailed(let s): return "device start failed (OSStatus \(s))"
            }
        }
    }

    private let scope: TapScope
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var tapDescription: CATapDescription?
    private var tappedProcesses: [AudioObjectID] = []
    private var processListListener: AudioObjectPropertyListenerBlock?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var formatListener: AudioObjectPropertyListenerBlock?
    private var restartPending = false
    private var tapUpdateFailed = false
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var writer: TrackWriter?
    private var url: URL?
    private let queue = DispatchQueue(label: "com.jommi9.mysli.system-tap")
    private(set) var isRecording = false
    /// How many times capture was rebuilt this session.
    private(set) var restarts = 0
    /// Told why each time capture is rebuilt (main thread), for the
    /// session's log.
    var onRestart: ((String) -> Void)?
    /// Wall-clock time of the first captured buffer — the track's true start,
    /// used to offset-align the two tracks' transcript timestamps.
    var firstBufferAt: Date? { writer?.firstBufferAt }
    /// When audio last arrived; the watchdog's signal. The tap delivers
    /// buffers (of silence) even when nothing is playing.
    var lastBufferAt: Date? { writer?.lastBufferAt }
    /// Receives every buffer after it is written, on the tap queue. The
    /// buffer wraps Core Audio's memory and is only valid during the call.
    /// Set before `start`. Used by the live transcript.
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?

    init(scope: TapScope = .fromConfig()) {
        self.scope = scope
    }

    /// Start capturing system audio, encoding AAC into `url` (use a .caf
    /// extension — CAF needs no finalization pass, so a crash mid-meeting
    /// loses nothing already written).
    func start(writingTo url: URL) throws {
        guard !isRecording else { return }
        self.url = url
        try attach()
        isRecording = true
    }

    /// Stop capturing and finalize the file. Idempotent.
    func stop() {
        guard isRecording else { return }
        isRecording = false
        detach()
        writer = nil
    }

    /// Rebuild the tap and aggregate device, writing on into the same file.
    /// Main thread.
    func restart(reason: String) {
        guard isRecording else { return }
        restarts += 1
        FileHandle.standardError.write(Data("system tap: restarting capture (\(reason))\n".utf8))
        onRestart?(reason)
        detach()
        writer?.resumeAfterGap()
        do {
            try attach()
        } catch {
            FileHandle.standardError.write(Data("system tap: restart failed: \(error)\n".utf8))
        }
    }

    // MARK: -

    /// Create the tap and its aggregate device and start capture. The file
    /// is created on the first call, in the tap's format, and kept across
    /// restarts.
    private func attach() throws {
        let processes = scope.matchingProcesses()
        let description = scope.isInclusive
            ? CATapDescription(stereoMixdownOfProcesses: processes)
            : CATapDescription(stereoGlobalTapButExcludeProcesses: processes)
        description.name = "mysli system tap"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &newTapID)
        guard status == noErr else { throw RecorderError.tapCreationFailed(status) }
        tapID = newTapID
        tapDescription = description
        tappedProcesses = processes
        FileHandle.standardError.write(Data(
            "system tap: \(scope.summary) · \(processes.count) matching process(es) now\n".utf8
        ))

        do {
            let format = try tapStreamFormat()
            try createAggregateDevice(tapUUID: description.uuid)
            if writer == nil, let url {
                writer = try TrackWriter(url: url, format: format)
            }
            try installIOProc(format: format)
            watchProcessList()
            watchDeviceAndFormat()
        } catch {
            detach()
            throw error
        }
    }

    private func detach() {
        if let procID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
        }
        cleanup()
    }

    private func tapStreamFormat() throws -> AVAudioFormat {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd)
        guard status == noErr, let format = AVAudioFormat(streamDescription: &asbd) else {
            throw RecorderError.tapFormatUnreadable(status)
        }
        return format
    }

    private func createAggregateDevice(tapUUID: UUID) throws {
        let desc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "mysli-tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [] as [[String: Any]],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUUID.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ]
            ],
        ]
        var newAggregateID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(desc as CFDictionary, &newAggregateID)
        guard status == noErr else { throw RecorderError.aggregateCreationFailed(status) }
        aggregateID = newAggregateID
    }

    private func installIOProc(format: AVAudioFormat) throws {
        var status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) {
            [weak self] _, inInputData, _, _, _ in
            guard let self, let writer = self.writer,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inInputData, deallocator: nil),
                  let written = writer.write(buffer)
            else { return }
            self.onBuffer?(written)
        }
        guard status == noErr, let procID else { throw RecorderError.ioProcCreationFailed(status) }

        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { throw RecorderError.deviceStartFailed(status) }
    }

    /// Re-evaluate the scope whenever Core Audio's process list changes and
    /// push the new process set into the live tap.
    private func watchProcessList() {
        var address = Self.processListAddress
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.refreshTappedProcesses()
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, queue, listener
        )
        if status == noErr {
            processListListener = listener
        } else {
            FileHandle.standardError.write(Data(
                "warning: can't watch audio processes (OSStatus \(status)) — tap scope fixed at start\n".utf8
            ))
        }
    }

    /// Runs on `queue`.
    private func refreshTappedProcesses() {
        guard !tapUpdateFailed, tapID != kAudioObjectUnknown, let description = tapDescription else { return }
        let processes = scope.matchingProcesses()
        guard processes != tappedProcesses else { return }

        description.processes = processes
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyDescription,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = description
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectSetPropertyData(
                tapID, &address, 0, nil,
                UInt32(MemoryLayout<CATapDescription>.size), pointer
            )
        }
        if status == noErr {
            tappedProcesses = processes
            FileHandle.standardError.write(Data(
                "system tap: now \(processes.count) matching process(es)\n".utf8
            ))
        } else {
            // Keep recording with the set we have rather than retrying on
            // every process-list change.
            tapUpdateFailed = true
            FileHandle.standardError.write(Data(
                "warning: tap update failed (OSStatus \(status)) — keeping the process set from start\n".utf8
            ))
        }
    }

    /// A new default output device (AirPods connecting or leaving) or a
    /// new tap format (the device's sample rate changed) can leave the
    /// aggregate device silent or dead: rebuild. Several changes often land
    /// together, so the restart waits for them to settle. Runs on `queue`.
    private func watchDeviceAndFormat() {
        // Only a method call in here: the Core Audio block isn't @Sendable,
        // so Swift 6.1 won't let it hand `self` to a main-queue closure.
        let schedule: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleRestart()
        }
        var device = Self.defaultOutputAddress
        if AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &device, queue, schedule
        ) == noErr {
            deviceListener = schedule
        }
        var format = Self.tapFormatAddress
        if AudioObjectAddPropertyListenerBlock(tapID, &format, queue, schedule) == noErr {
            formatListener = schedule
        }
    }

    /// Restart once the device or format changes settle. The flag lives on
    /// the main queue, so a burst of changes restarts only once.
    private func scheduleRestart() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.restartPending else { return }
            self.restartPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                self.restartPending = false
                self.restart(reason: "audio output or tap format changed")
            }
        }
    }

    private static var defaultOutputAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static var tapFormatAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static var processListAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private func cleanup() {
        if let listener = processListListener {
            var address = Self.processListAddress
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, queue, listener
            )
            processListListener = nil
        }
        if let listener = deviceListener {
            var address = Self.defaultOutputAddress
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, queue, listener
            )
            deviceListener = nil
        }
        if let listener = formatListener, tapID != kAudioObjectUnknown {
            var address = Self.tapFormatAddress
            AudioObjectRemovePropertyListenerBlock(tapID, &address, queue, listener)
        }
        formatListener = nil
        // Let a listener or IO callback already running on the queue finish
        // before the tap it touches is destroyed.
        queue.sync {}
        if let procID, aggregateID != kAudioObjectUnknown {
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        tapDescription = nil
        tappedProcesses = []
        tapUpdateFailed = false
    }
}
