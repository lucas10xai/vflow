import AVFoundation
import CoreAudio
import VFlowCore

/// Cổng chỉ chạy trên hàng đợi nối tiếp của RecordingAudioFeedback. Không gửi phím media: tạm giảm
/// thiết bị đầu ra rồi trả lại đúng thiết bị, nếu mức hiện tại vẫn là mức vflow đã đặt.
final class SystemRecordingAudioOutput: RecordingAudioOutput, @unchecked Sendable {
    private struct Channel: Codable {
        let element: AudioObjectPropertyElement
        let original: Float
        var applied: Float
    }
    private struct Change: Codable {
        let uid: String
        var channels: [Channel]
    }
    private let defaults: UserDefaults
    private static let journalKey = "recordingOutputRestore"
    private var change: Change?
    private var player: AVAudioPlayer?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.journalKey) { change = try? JSONDecoder().decode(Change.self, from: data) }
    }

    func playCue(_ cue: DictationCue) {
        stopCue()
        for sound in cue.sounds {
            guard let player = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: sound.path)) else { continue }
            player.volume = sound.volume
            if player.play() { self.player = player }
            return
        }
    }

    func stopCue() {
        player?.stop()
        player = nil
    }

    func reduceOutput() {
        restoreOutput()
        guard change == nil, let device = Self.outputDevice(), let uid = Self.uid(of: device),
              let elements = Self.volumeElements(on: device) else { return }
        var channels: [Channel] = []
        for element in elements {
            guard let original = Self.volume(of: device, element: element) else { return }
            if let reduced = RecordingOutputPolicy.reducedVolume(original) {
                channels.append(Channel(element: element, original: original, applied: reduced))
            }
        }
        guard !channels.isEmpty else { return }
        remember(Change(uid: uid, channels: channels))
        var written: [Channel] = []
        for var channel in channels {
            guard Self.setVolume(channel.applied, on: device, element: channel.element) else { continue }
            // Một số thiết bị làm tròn mức âm; so với giá trị thiết bị thật sự đã nhận.
            channel.applied = Self.volume(of: device, element: channel.element) ?? channel.applied
            if channel.applied != channel.original { written.append(channel) }
        }
        remember(written.isEmpty ? nil : Change(uid: uid, channels: written))
    }

    func restoreOutput() {
        guard var change, let device = AudioRecorder.audioDeviceID(forUID: change.uid) else { return }
        change.channels = change.channels.filter { channel in
            guard let current = Self.volume(of: device, element: channel.element) else { return true }
            guard let original = RecordingOutputPolicy.restoreVolume(original: channel.original, applied: channel.applied, current: current) else { return false }
            return !Self.setVolume(original, on: device, element: channel.element)
        }
        remember(change.channels.isEmpty ? nil : change)
    }

    private func remember(_ change: Change?) {
        self.change = change
        defaults.set(change.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.journalKey)
    }

    private static func outputDevice() -> AudioDeviceID? {
        var device = AudioDeviceID(kAudioObjectUnknown)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func uid(of device: AudioDeviceID) -> String? {
        var uid: Unmanaged<CFString>?
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr else { return nil }
        return uid.map { $0.takeRetainedValue() as String }
    }

    private static func volumeAddress(_ element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                   mScope: kAudioDevicePropertyScopeOutput, mElement: element)
    }

    private static func volumeElements(on device: AudioDeviceID) -> [AudioObjectPropertyElement]? {
        func settable(_ element: AudioObjectPropertyElement) -> Bool {
            var address = volumeAddress(element)
            var result: DarwinBoolean = false
            return AudioObjectIsPropertySettable(device, &address, &result) == noErr && result.boolValue
        }
        if settable(kAudioObjectPropertyElementMain) { return [kAudioObjectPropertyElementMain] }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyPreferredChannelsForStereo,
                                                 mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var channels = [AudioObjectPropertyElement](repeating: 0, count: 2)
        var size = UInt32(channels.count * MemoryLayout<AudioObjectPropertyElement>.size)
        let status = channels.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, buffer.baseAddress!)
        }
        guard status == noErr, channels[0] != channels[1], channels.allSatisfy(settable) else { return nil }
        return channels
    }

    private static func volume(of device: AudioDeviceID, element: AudioObjectPropertyElement) -> Float? {
        var address = volumeAddress(element)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr, value.isFinite else { return nil }
        return value
    }

    private static func setVolume(_ volume: Float, on device: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool {
        var address = volumeAddress(element)
        var value = volume
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }
}
