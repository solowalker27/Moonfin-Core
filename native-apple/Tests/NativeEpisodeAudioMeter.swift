import AVFoundation
import Foundation
import MediaToolbox
import Synchronization
import XCTest
@testable import MoonfinNative

final class NativeEpisodeAudioMeter: Sendable {
    private let sampleRate = Atomic<Int>(0)
    private let measuredFrequency = Atomic<Int>(0)

    var frequency: Double { Double(measuredFrequency.load(ordering: .relaxed)) }
    var rate: Int { sampleRate.load(ordering: .relaxed) }

    @MainActor
    @available(iOS 27, tvOS 27, *)
    func observe(_ item: AVPlayerItem, language: String) async throws {
        let track = try await audibleTrack(in: item.asset, language: language)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100,
                                         channels: 1, interleaved: false) else {
            throw PlaybackFailure("The stock episode test could not create its audio meter format.")
        }
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(self).toOpaque(),
            init: { _, context, storage in
                storage.pointee = Unmanaged<NativeEpisodeAudioMeter>.fromOpaque(context!).retain().toOpaque()
            },
            finalize: { tap in
                Unmanaged<NativeEpisodeAudioMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                let meter = Unmanaged<NativeEpisodeAudioMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let description = format.pointee
                let isFloat = description.mFormatID == kAudioFormatLinearPCM
                    && description.mFormatFlags & kAudioFormatFlagIsFloat != 0 && description.mBitsPerChannel == 32
                meter.sampleRate.store(isFloat ? Int(description.mSampleRate) : 0, ordering: .relaxed)
            },
            unprepare: nil,
            process: { tap, frames, _, output, received, flags in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, output, flags, nil, received) == noErr else { return }
                let meter = Unmanaged<NativeEpisodeAudioMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                meter.measure(output.pointee.mBuffers, frames: received.pointee)
            }
        )
        var created: MTAudioProcessingTap?
        let result = MTAudioProcessingTapCreateWithPreferredFormat(kCFAllocatorDefault, &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects, format.formatDescription, &created)
        guard result == noErr, let created else {
            throw PlaybackFailure("The stock episode test could not tap AVPlayer's mixed audio (\(result)).")
        }
        let input = AVMutableAudioMixInputParameters(track: track)
        input.audioTapProcessor = created
        let mix = AVMutableAudioMix()
        mix.inputParameters = [input]
        item.audioMix = mix
    }

    @MainActor
    func decodeSelectedPart(of item: AVPlayerItem, language: String, time: Double) async throws -> Double {
        let streamed = try XCTUnwrap(item.asset as? AVURLAsset)
        let (download, response) = try await URLSession.shared.download(from: streamed.url)
        defer { try? FileManager.default.removeItem(at: download) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.host() == streamed.url.host(),
              response.url?.port == streamed.url.port, response.url?.path() == streamed.url.path() else {
            throw PlaybackFailure("The stock episode test could not read the exact Direct Play file.")
        }
        let original = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        try FileManager.default.moveItem(at: download, to: original)
        defer { try? FileManager.default.removeItem(at: original) }
        let asset = AVURLAsset(url: original)
        let track = try await audibleTrack(in: asset, language: language)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1
        ])
        guard reader.canAdd(output) else { throw PlaybackFailure("The selected stock audio could not be decoded.") }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: time, preferredTimescale: 1_000),
                                       duration: CMTime(seconds: 0.5, preferredTimescale: 1_000))
        guard reader.startReading() else {
            throw reader.error ?? PlaybackFailure("Reading the selected stock audio failed.")
        }
        sampleRate.store(44_100, ordering: .relaxed)
        while frequency == 0, let samples = output.copyNextSampleBuffer() {
            try samples.withAudioBufferList { buffers, _ in
                if let buffer = buffers.first { measure(buffer, frames: samples.numSamples) }
            }
        }
        reader.cancelReading()
        XCTAssertGreaterThan(frequency, 0)
        return frequency
    }

    private func audibleTrack(in asset: AVAsset, language: String) async throws -> AVAssetTrack {
        let code = PlaybackEpisodeTrackIdentity(language: language, title: nil)?.language
        var options: [AVAssetTrack] = []
        for track in try await asset.loadTracks(withMediaType: .audio) {
            let tag = try await track.load(.extendedLanguageTag)
            let languageCode = try await track.load(.languageCode)
            let codeInFile = PlaybackEpisodeTrackIdentity(language: tag ?? languageCode, title: nil)?.language
            if code != nil && code == codeInFile { options.append(track) }
        }
        XCTAssertEqual(options.count, 1)
        return try XCTUnwrap(options.first)
    }

    private func measure(_ buffer: AudioBuffer, frames: Int) {
        let rate = sampleRate.load(ordering: .relaxed)
        let channels = Int(buffer.mNumberChannels)
        guard rate > 0, frames >= 512, channels > 0,
              Int(buffer.mDataByteSize) >= frames * channels * MemoryLayout<Float>.stride, let data = buffer.mData else { return }
        let samples = data.assumingMemoryBound(to: Float.self)
        var crossings = 0
        var previous = samples[0]
        var peak = abs(previous)
        for frame in 1..<frames {
            let current = samples[frame * channels]
            if previous <= 0 && current > 0 { crossings += 1 }
            peak = max(peak, abs(current))
            previous = current
        }
        guard peak > 0.025, crossings > 0 else { return }
        measuredFrequency.store(crossings * rate / (frames - 1), ordering: .relaxed)
    }
}
