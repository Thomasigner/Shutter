import AVFoundation
import CoreImage
import CryptoKit
import Testing
@testable import Shutter

enum TestMedia {
    static func tempDir(_ name: String = #function) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShutterTests", isDirectory: true)
            .appendingPathComponent("\(name.filter(\.isLetter))-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func pixelBuffer420(width: Int, height: Int, luma: UInt8) -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attrs, &pb)
        let buffer = pb!
        CVPixelBufferLockBaseAddress(buffer, [])
        let y = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!
        memset(y, Int32(luma), CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) * height)
        let uv = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!
        memset(uv, 128, CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * height / 2)
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    /// Runs real frames through the production encoder into `buffer`. Timestamps are synthetic
    /// (`start` + i/fps), so tests don't depend on wall-clock time.
    @discardableResult
    static func encode(into buffer: ReplayBuffer, seconds: Double, fps: Int = 30, start: Double = 0,
                       width: Int = 640, height: Int = 360) throws -> Int {
        let encoder = try VideoEncoder(config: .init(width: width, height: height, frameRate: fps, codec: .h264, bitrate: 2_000_000)) { sample in
            buffer.appendVideo(sample)
        } failure: { status in
            Issue.record("encoder failed \(status)")
        }
        let count = Int(seconds * Double(fps))
        for i in 0..<count {
            let pb = pixelBuffer420(width: width, height: height, luma: UInt8(16 + (i * 7) % 200))
            encoder.encode(pb, pts: CMTime(value: CMTimeValue(start * 600) + CMTimeValue(i * 600 / fps), timescale: 600))
            if i % 30 == 29 { usleep(2_000) }
        }
        encoder.invalidate()
        return count
    }

    static func sineChunks(seconds: Double, rate: Double = 48_000, channels: Int = 2, start: Double = 0,
                           frequency: Double = 440, amplitude: Double = 8000, chunkFrames: Int = 1024) -> [PCMChunk] {
        let total = Int(seconds * rate)
        var chunks: [PCMChunk] = []
        var f = 0
        while f < total {
            let n = min(chunkFrames, total - f)
            var samples = [Int16](repeating: 0, count: n * channels)
            for i in 0..<n {
                let v = Int16(amplitude * sin(2 * .pi * frequency * Double(f + i) / rate))
                for c in 0..<channels { samples[i * channels + c] = v }
            }
            let pts = CMTime(value: CMTimeValue(start * rate) + CMTimeValue(f), timescale: CMTimeScale(rate))
            chunks.append(PCMChunk(pts: pts, frames: n, samples: samples))
            f += n
        }
        return chunks
    }

    /// A small H.264 + AAC file: left half red, right half blue, with a moving white bar so frames differ.
    /// Audio is a 440 Hz tone. With `stems`, it's laid out like a clip saved with separate tracks: the
    /// mix (440 + 880 Hz) enabled, then system audio (440 Hz) and microphone (880 Hz), both disabled.
    static func makeVideo(at url: URL, seconds: Double = 4, fps: Int = 30, width: Int = 640, height: Int = 360,
                          audio: Bool = true, stems: Bool = false) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        ])
        video.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(video)

        var tracks: [(input: AVAssetWriterInput, chunks: [PCMChunk])] = []
        var audioFormat: CMAudioFormatDescription?
        if audio {
            var asbd = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                                                   mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                                                   mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                                                   mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                           magicCookie: nil, extensions: nil, formatDescriptionOut: &audioFormat)
            let layout: [[Double]] = stems ? [[440, 880], [440], [880]] : [[440]]
            for (i, tones) in layout.enumerated() {
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                ], sourceFormatHint: audioFormat)
                input.expectsMediaDataInRealTime = false
                input.marksOutputTrackAsEnabled = i == 0
                writer.add(input)
                tracks.append((input, toneChunks(seconds: seconds, frequencies: tones)))
            }
        }

        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let frames = Int(seconds * Double(fps))
        var frame = 0
        while frame < frames || tracks.contains(where: { !$0.chunks.isEmpty }) {
            var progressed = false
            if frame < frames, video.isReadyForMoreMediaData {
                let pb = bgraFrame(width: width, height: height, index: frame, of: frames)
                adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
                frame += 1
                if frame == frames { video.markAsFinished() }
                progressed = true
            }
            for i in tracks.indices {
                guard let audioFormat, !tracks[i].chunks.isEmpty, tracks[i].input.isReadyForMoreMediaData else { continue }
                let chunk = tracks[i].chunks.removeFirst()
                tracks[i].input.append(pcmSample(chunk, format: audioFormat))
                if tracks[i].chunks.isEmpty { tracks[i].input.markAsFinished() }
                progressed = true
            }
            if !progressed { try await Task.sleep(for: .milliseconds(2)) }
            if writer.status == .failed { throw writer.error! }
        }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? ShutterError.writerFailed("test video") }
    }

    /// Stereo 48 kHz chunks of equal-amplitude tones summed together.
    private static func toneChunks(seconds: Double, frequencies: [Double], amplitude: Double = 6000) -> [PCMChunk] {
        var chunks = sineChunks(seconds: seconds, frequency: frequencies[0], amplitude: amplitude)
        for f in frequencies.dropFirst() {
            for (i, other) in sineChunks(seconds: seconds, frequency: f, amplitude: amplitude).enumerated() {
                chunks[i] = PCMChunk(pts: chunks[i].pts, frames: chunks[i].frames,
                                     samples: zip(chunks[i].samples, other.samples).map { $0 &+ $1 })
            }
        }
        return chunks
    }

    private static func bgraFrame(width: Int, height: Int, index: Int, of total: Int) -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &pb)
        let buffer = pb!
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        let barX = (index * width / max(total, 1)) % width
        for y in 0..<height {
            for x in 0..<width {
                let p = base + y * row + x * 4
                let bar = abs(x - barX) < 4 && y > height * 3 / 4
                if bar {
                    p[0] = 255; p[1] = 255; p[2] = 255
                } else if x < width / 2 {
                    p[0] = 0; p[1] = 0; p[2] = 200    // red (BGRA)
                } else {
                    p[0] = 200; p[1] = 0; p[2] = 0    // blue
                }
                p[3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    private static func pcmSample(_ chunk: PCMChunk, format: CMAudioFormatDescription) -> CMSampleBuffer {
        let bytes = chunk.samples.count * 2
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                                           flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        chunk.samples.withUnsafeBytes { raw in
            _ = CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes)
        }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format,
                                                             sampleCount: chunk.frames, presentationTimeStamp: chunk.pts,
                                                             packetDescriptions: nil, sampleBufferOut: &sample)
        return sample!
    }

    struct Probe {
        var duration: Double
        var width: Int
        var height: Int
        var decodedFrames: Int
        var hasAudio: Bool
        var audioPeak: Int16
    }

    /// Decodes every frame and audio sample to make sure the file is genuinely playable.
    static func probe(_ url: URL) async throws -> Probe {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let size = try await track.load(.naturalSize)
        let reader = try AVAssetReader(asset: asset)
        let vo = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(vo)
        var ao: AVAssetReaderTrackOutput?
        if let a = try await asset.loadTracks(withMediaType: .audio).first {
            let o = AVAssetReaderTrackOutput(track: a, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM,
                                                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false])
            reader.add(o)
            ao = o
        }
        #expect(reader.startReading())
        var frames = 0
        while let s = vo.copyNextSampleBuffer() {
            if CMSampleBufferGetImageBuffer(s) != nil { frames += 1 }
        }
        var peak: Int16 = 0
        if let ao {
            while let s = ao.copyNextSampleBuffer() {
                guard let bb = s.dataBuffer else { continue }
                var len = 0
                var ptr: UnsafeMutablePointer<CChar>?
                CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr)
                ptr?.withMemoryRebound(to: Int16.self, capacity: len / 2) { p in
                    for i in stride(from: 0, to: len / 2, by: 8) { peak = max(peak, p[i] == .min ? .max : abs(p[i])) }
                }
            }
        }
        #expect(reader.status == .completed, "reader ended with \(reader.status.rawValue): \(String(describing: reader.error))")
        return Probe(duration: duration, width: Int(size.width), height: Int(size.height),
                     decodedFrames: frames, hasAudio: ao != nil, audioPeak: peak)
    }

    /// Mean RGB of a normalized region (top-left origin) of the frame at `seconds`.
    static func meanColor(_ url: URL, at seconds: Double, region: CGRect) async throws -> (r: Double, g: Double, b: Double) {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
        let w = image.width, h = image.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let x0 = Int(region.minX * Double(w)), x1 = Int(region.maxX * Double(w))
        let y0 = Int(region.minY * Double(h)), y1 = Int(region.maxY * Double(h))
        var r = 0.0, g = 0.0, b = 0.0, n = 0.0
        for y in y0..<max(y0 + 1, y1) {
            for x in x0..<max(x0 + 1, x1) {
                let i = (y * w + x) * 4
                r += Double(data[i]); g += Double(data[i + 1]); b += Double(data[i + 2]); n += 1
            }
        }
        return (r / n, g / n, b / n)
    }

    /// Amplitude (0...1 of full scale) of each frequency in the left channel of an audio track,
    /// measured over `window` seconds with the Goertzel algorithm.
    static func toneLevels(_ url: URL, track index: Int = 0, frequencies: [Double],
                           window: ClosedRange<Double> = 0.5...1.5) async throws -> [Double] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try #require(index < tracks.count ? tracks[index] : nil)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
        ])
        reader.add(output)
        #expect(reader.startReading())
        var left: [Double] = []
        while let s = output.copyNextSampleBuffer() {
            guard let bb = s.dataBuffer else { continue }
            var len = 0
            var ptr: UnsafeMutablePointer<CChar>?
            CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr)
            ptr?.withMemoryRebound(to: Int16.self, capacity: len / 2) { p in
                for i in stride(from: 0, to: len / 2, by: 2) { left.append(Double(p[i]) / 32768) }
            }
        }
        let lo = min(left.count, Int(window.lowerBound * 48_000)), hi = min(left.count, Int(window.upperBound * 48_000))
        let samples = left[lo..<hi]
        let n = Double(max(samples.count, 1))
        return frequencies.map { f in
            let coeff = 2 * cos(2 * .pi * f / 48_000)
            var s1 = 0.0, s2 = 0.0
            for x in samples {
                let s0 = x + coeff * s1 - s2
                s2 = s1
                s1 = s0
            }
            return 2 * sqrt(max(0, s1 * s1 + s2 * s2 - coeff * s1 * s2)) / n
        }
    }

    static func sha256(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }
}
