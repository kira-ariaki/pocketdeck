// SPDX-License-Identifier: BSD-2-Clause-Patent
// Copyright (c) 2026, UniXNU contributors.
// Derived from ThorVolume in ThorControl d2b7c6b, Sources/Thor/ThorSystem.swift. See NOTICE and LICENSES/.
// Changed for PocketDeck, 2026-12: tries the virtual main volume first, reads the mute state.
import AudioToolbox
import CoreAudio
import Foundation

/// 默认输出设备的音量。设备没有可调音量时 read() 为 nil，界面就不出滑块。
enum OutputVolume {
    private static func address(_ sel: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }
    private static func device() -> AudioDeviceID? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
                                           mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0), n = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &id) == noErr, id != 0 else { return nil }
        return id
    }
    /// 设备上能写的那个音量属性：先试各声道合成的主音量，再试硬件主声道
    private static func control(_ d: AudioDeviceID) -> AudioObjectPropertyAddress? {
        for sel in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyVolumeScalar] {
            var a = address(sel), settable = DarwinBoolean(false)
            if AudioObjectHasProperty(d, &a), AudioObjectIsPropertySettable(d, &a, &settable) == noErr, settable.boolValue { return a }
        }
        return nil
    }

    static func read() -> (level: Double, muted: Bool?)? {
        guard let d = device(), var a = control(d) else { return nil }
        var v = Float32(0), n = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(d, &a, 0, nil, &n, &v) == noErr, v.isFinite else { return nil }
        var m = address(kAudioDevicePropertyMute), mute = UInt32(0), k = UInt32(MemoryLayout<UInt32>.size)
        let hasMute = AudioObjectHasProperty(d, &m) && AudioObjectGetPropertyData(d, &m, 0, nil, &k, &mute) == noErr
        return (Double(min(max(v, 0), 1)), hasMute ? mute != 0 : nil)
    }

    static func write(_ level: Double) {
        guard let d = device(), var a = control(d) else { return }
        var v = Float32(min(max(level, 0), 1))
        AudioObjectSetPropertyData(d, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
    }
}
