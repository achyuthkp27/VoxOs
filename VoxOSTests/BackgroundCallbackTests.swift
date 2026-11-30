import AVFoundation
import CoreAudio
import Foundation
import Testing

@testable import VoxOS

/// macOS calls these on threads of its own. In Swift 6 a closure written inside a main-actor
/// method is main-actor too, and calling one on another thread stops the app; so each is built
/// the way the app builds it, on the main actor, and called from a background thread. A
/// regression takes the test host down.
@MainActor
@Suite
struct BackgroundCallbackTests {

    /// Runs `work` on a new thread, which is never the main one, and waits for it.
    private func onAnotherThread(_ work: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                work()
                continuation.resume()
            }
        }
    }

    /// A device connecting or disconnecting, or the default microphone changing.
    @Test func coreAudioListenersRunOnCoreAudiosThread() async {
        let listeners = [AudioDeviceManager.deviceListListener, AudioDeviceManager.defaultInputListener]
        await onAnotherThread {
            for listener in listeners {
                var address = AudioObjectPropertyAddress()
                // No manager: only which thread it may run on is under test.
                #expect(listener(AudioObjectID(kAudioObjectSystemObject), 1, &address, nil) == noErr)
            }
        }
    }

    @Test func thePrompterHearsFromTheAudioThread() async throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let made = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 256))
        made.frameLength = 256
        let samples = try #require(made.floatChannelData?[0])
        for index in 0..<256 { samples[index] = 1 }
        nonisolated(unsafe) let buffer = made

        let level: Float = await withCheckedContinuation { continuation in
            nonisolated(unsafe) let tap = Prompter.tap(feeding: PrompterFeed()) { level in
                MainActor.assertIsolated()
                continuation.resume(returning: level)
            }
            Thread.detachNewThread { tap(buffer, AVAudioTime(hostTime: 0)) }
        }
        #expect(level == 1, "a full-scale signal fills the meter")
    }

    @Test func theAudioPlayerMayFinishOnAnyThread() async throws {
        let manager = AudioPlayerManager()
        manager.isPlaying = true
        nonisolated(unsafe) let player = try AVAudioPlayer(data: Self.silence)
        await onAnotherThread { manager.audioPlayerDidFinishPlaying(player, successfully: true) }
        // It resets on the next turn of the main queue.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(!manager.isPlaying)
    }

    /// A tenth of a second of silence: 16-bit mono WAV at 8 kHz.
    private static var silence: Data {
        func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let rate: UInt32 = 8_000
        let size: UInt32 = rate / 10 * 2
        var wav = Data("RIFF".utf8) + bytes(36 + size) + Data("WAVEfmt ".utf8)
        wav += bytes(UInt32(16)) + bytes(UInt16(1)) + bytes(UInt16(1))
        wav += bytes(rate) + bytes(rate * 2) + bytes(UInt16(2)) + bytes(UInt16(16))
        wav += Data("data".utf8) + bytes(size) + Data(count: Int(size))
        return wav
    }
}
