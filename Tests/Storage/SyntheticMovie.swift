import AVFoundation
import XCTest

/// A 0.2 second solid frame sequence plus optional synthetic mono PCM.
enum SyntheticMovie {
    static func write(to url: URL, audio: Bool) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 64,
            AVVideoHeightKey: 64
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video,
                                                           sourcePixelBufferAttributes: nil)
        writer.add(video)
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: nil)
        if audio { writer.add(sound) }
        if !writer.startWriting() { throw try XCTUnwrap(writer.error) }
        writer.startSession(atSourceTime: .zero)
        if audio {
            try await waitUntilReady(sound)
            let sample = try tone()
            XCTAssertTrue(sound.append(sample))
            sound.markAsFinished()
        }
        for index in 0..<6 {
            try await waitUntilReady(video)
            var buffer: CVPixelBuffer?
            let result = CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
            XCTAssertEqual(result, kCVReturnSuccess)
            let frame = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(frame, [])
            memset(CVPixelBufferGetBaseAddress(frame), 80 + Int32(index), CVPixelBufferGetDataSize(frame))
            CVPixelBufferUnlockBaseAddress(frame, [])
            XCTAssertTrue(adaptor.append(frame, withPresentationTime: CMTime(value: Int64(index), timescale: 30)))
        }
        video.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 6, timescale: 30))
        await writer.finishWriting()
        if writer.status != .completed { throw try XCTUnwrap(writer.error) }
    }

    private static func waitUntilReady(_ input: AVAssetWriterInput) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !input.isReadyForMoreMediaData {
            guard ContinuousClock.now < deadline else { throw NSError(domain: "SyntheticMovie", code: 1) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func tone() throws -> CMSampleBuffer {
        let count = 9600
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                                channels: 1, interleaved: true))
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
        pcm.frameLength = AVAudioFrameCount(count)
        let samples = try XCTUnwrap(pcm.int16ChannelData?[0])
        for index in 0..<count {
            samples[index] = Int16(sin(Double(index) * 440 * 2 * .pi / 48_000) * 500)
        }
        var sample: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateWithPacketDescriptions(
            allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil,
            refcon: nil, formatDescription: format.formatDescription, sampleCount: count,
            presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sample)
        XCTAssertEqual(status, noErr)
        let result = try XCTUnwrap(sample)
        XCTAssertEqual(CMSampleBufferSetDataBufferFromAudioBufferList(
            result, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
            flags: 0, bufferList: pcm.audioBufferList), noErr)
        XCTAssertEqual(CMSampleBufferSetDataReady(result), noErr)
        return result
    }
}
