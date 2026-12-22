import AVFoundation
import CoreAudio

struct TapError: LocalizedError {
    let step: String, code: OSStatus
    var errorDescription: String? { "Could not listen to the Mac's sound (\(step), code \(code))." }
}

private func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    .init(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}

/// Listens to everything the Mac plays. Audio only: it never records the screen.
final class AudioTap {
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "sotto.audio", qos: .userInteractive)

    func start(_ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        do {
            let desc = CATapDescription(monoGlobalTapButExcludeProcesses: [])
            desc.isPrivate = true
            desc.muteBehavior = .unmuted
            try check("tap", AudioHardwareCreateProcessTap(desc, &tap))

            var asbd = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout.size(ofValue: asbd))
            var addr = address(kAudioTapPropertyFormat)
            try check("format", AudioObjectGetPropertyData(tap, &addr, 0, nil, &size, &asbd))
            guard let format = AVAudioFormat(streamDescription: &asbd) else { throw TapError(step: "format", code: -1) }

            // The device holds only the tap, so a headset's microphone is never opened.
            let config: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Sotto",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: desc.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ]],
            ]
            try check("device", AudioHardwareCreateAggregateDevice(config as CFDictionary, &device))
            try check("callback", AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { _, input, _, _, _ in
                guard let b = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input), b.frameLength > 0 else { return }
                onBuffer(b)
            })
            try check("start", AudioDeviceStart(device, proc))
        } catch { stop(); throw error }
    }

    func stop() {
        if let proc { AudioDeviceStop(device, proc); AudioDeviceDestroyIOProcID(device, proc) }
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        proc = nil
        device = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop() }

    private func check(_ step: String, _ code: OSStatus) throws {
        if code != noErr { throw TapError(step: step, code: code) }
    }

    /// True when some app is sending sound to the speakers right now.
    static func somethingIsPlaying() -> Bool {
        var addr = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr else { return false }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return false }
        return ids.contains { id in
            var a = address(kAudioProcessPropertyIsRunningOutput)
            var on: UInt32 = 0, s = UInt32(4)
            return AudioObjectGetPropertyData(id, &a, 0, nil, &s, &on) == noErr && on != 0
        }
    }

    /// Calls back when the user switches between speakers, headphones and so on.
    static func onOutputChange(_ block: @escaping () -> Void) {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { _, _ in block() }
    }
}
