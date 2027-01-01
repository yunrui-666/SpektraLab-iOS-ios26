//  MovieGrade.swift — bake the viewfinder look into recorded video.
//
//  A Live Photo movie carries metadata that Photos uses to pair it with its
//  still: the top-level `com.apple.quicktime.content.identifier` and a timed
//  metadata track (`com.apple.quicktime.still-image-time`). An
//  `AVAssetExportSession` does not carry the timed track across, which
//  silently turns the pair into a photo plus a loose clip. So this grader
//  drives AVAssetReader / AVAssetWriter itself: video frames are rendered
//  through Core Image (white balance → tilt-shift → film / style 3D cube),
//  audio is passed through untouched, and every extra track — including the
//  still-image-time track — is copied sample for sample. The top-level
//  metadata is copied too, so the content identifier survives.
//
//  Every failure path returns nil; the caller then files the original movie,
//  which keeps Live Photos valid even if grading cannot run.

import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation

enum MovieGrade {
    /// The look to bake: white balance gains, an optional half-float RGBA cube
    /// (r fastest, same layout the viewfinder texture uses) and tilt-shift.
    struct Look: Sendable {
        var gains: SIMD3<Float> = SIMD3<Float>(1, 1, 1)
        var cube: [Float16]?
        var cubeSize: Int = 17
        var tilt: Double = 0

        var hasWhiteBalance: Bool {
            abs(gains.x - 1) > 0.001 || abs(gains.y - 1) > 0.001 || abs(gains.z - 1) > 0.001
        }

        var isIdentity: Bool { !hasWhiteBalance && tilt <= 0.001 && cube == nil }
    }

    /// Grade `source` into a temporary .mov. Returns nil when nothing could be
    /// produced.
    static func grade(source: URL, look: Look) async -> URL? {
        guard !look.isIdentity else { return nil }
        let asset = AVURLAsset(url: source)
        guard let videoTrack = (try? await asset.loadTracks(withMediaType: .video))?.first else { return nil }
        let audioTrack = (try? await asset.loadTracks(withMediaType: .audio))?.first
        let metaTracks = (try? await asset.loadTracks(withMediaType: .metadata)) ?? []
        let metadata = (try? await asset.load(.metadata)) ?? []
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("Graded-\(UUID().uuidString).mov")
        let ok = encode(asset: asset,
                        videoTrack: videoTrack,
                        audioTrack: audioTrack,
                        metaTracks: metaTracks,
                        metadata: metadata,
                        look: look,
                        to: out)
        if ok {
            // The graded movie is only usable as the paired half of a Live
            // Photo while it still carries the source's content identifier.
            // If the writer dropped it, refuse the file so the caller files
            // the original movie and the pair stays valid.
            if let want = contentIdentifier(of: metadata), !want.isEmpty {
                let got = (try? await AVURLAsset(url: out).load(.metadata))
                    .flatMap { contentIdentifier(of: $0) }
                if got != want {
                    try? FileManager.default.removeItem(at: out)
                    return nil
                }
            }
            return out
        }
        try? FileManager.default.removeItem(at: out)
        return nil
    }

    private static func contentIdentifier(of metadata: [AVMetadataItem]) -> String? {
        let item = AVMetadataItem.metadataItems(from: metadata,
                                                filteredByIdentifier: .quickTimeMetadataContentIdentifier).first
        guard let value = item?.stringValue, !value.isEmpty else { return nil }
        return value
    }

    /// Grade a plain recorded clip (no Live Photo metadata to protect) with
    /// an `AVVideoComposition` + `AVAssetExportSession`: hardware-accelerated
    /// and keeps audio, rotation and colour tags, so a 4K clip comes back in
    /// seconds with the look the viewfinder showed.
    static func gradeVideo(source: URL, look: Look) async -> URL? {
        guard !look.isIdentity else { return nil }
        let asset = AVURLAsset(url: source)
        let cubeData = look.cube.flatMap { rgbaCubeData($0, size: look.cubeSize) }
        let composition = AVVideoComposition(asset: asset) { request in
            var image = request.sourceImage
            if look.hasWhiteBalance, let filter = CIFilter(name: "CIColorMatrix") {
                let g = look.gains
                filter.setValue(image, forKey: kCIInputImageKey)
                filter.setValue(CIVector(x: CGFloat(g.x), y: 0, z: 0, w: 0), forKey: "inputRVector")
                filter.setValue(CIVector(x: 0, y: CGFloat(g.y), z: 0, w: 0), forKey: "inputGVector")
                filter.setValue(CIVector(x: 0, y: 0, z: CGFloat(g.z), w: 0), forKey: "inputBVector")
                filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
                if let out = filter.outputImage { image = out }
            }
            if look.tilt > 0.001 {
                image = PostGrade.tiltShift(image, strength: look.tilt)
            }
            if let cubeData, let filter = CIFilter(name: "CIColorCube") {
                filter.setValue(image, forKey: kCIInputImageKey)
                filter.setValue(look.cubeSize, forKey: "inputCubeDimension")
                filter.setValue(cubeData, forKey: "inputCubeData")
                if let out = filter.outputImage { image = out }
            }
            request.finish(with: image, context: nil)
        }
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("Graded-\(UUID().uuidString).mov")
        // The HEVC preset keeps hardware encoding (H.264 at 4K60 is far slower
        // and much larger); fall back when the system does not offer it.
        let hevc = "AVAssetExportPresetHEVCHighestQuality"
        let preset = AVAssetExportSession.allExportPresets().contains(hevc)
            ? hevc : AVAssetExportPresetHighestQuality
        guard let export = AVAssetExportSession(asset: asset, presetName: preset) else {
            return nil
        }
        export.videoComposition = composition
        export.shouldOptimizeForNetworkUse = false
        export.outputURL = out
        export.outputFileType = .mov
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            export.exportAsynchronously { continuation.resume() }
        }
        if export.status == .completed, FileManager.default.fileExists(atPath: out.path) {
            return out
        }
        try? FileManager.default.removeItem(at: out)
        return nil
    }

    // MARK: - pipeline

    private static func encode(asset: AVAsset,
                               videoTrack: AVAssetTrack,
                               audioTrack: AVAssetTrack?,
                               metaTracks: [AVAssetTrack],
                               metadata: [AVMetadataItem],
                               look: Look,
                               to outURL: URL) -> Bool {
        guard let reader = try? AVAssetReader(asset: asset) else { return false }

        let videoReadSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
        ]
        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: videoReadSettings)
        videoOut.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOut) else { return false }
        reader.add(videoOut)

        guard let writer = try? AVAssetWriter(outputURL: outURL, fileType: .mov) else { return false }
        let natural = videoTrack.naturalSize
        let sourceWidth = Int(natural.width.rounded())
        let sourceHeight = Int(natural.height.rounded())
        guard sourceWidth > 0, sourceHeight > 0 else { return false }
        // A Live Photo plays as a 3-second clip, so a long edge of 1280 is
        // plenty — re-encoding a 4K movie frame by frame was what made Live
        // Photo saves feel slow. Center the downscale on the even sizes HEVC
        // encoders want.
        let maxLongEdge = 1280
        var width = sourceWidth
        var height = sourceHeight
        if max(sourceWidth, sourceHeight) > maxLongEdge {
            let scale = Double(maxLongEdge) / Double(max(sourceWidth, sourceHeight))
            width = max(2, Int((Double(sourceWidth) * scale).rounded(.down)) & ~1)
            height = max(2, Int((Double(sourceHeight) * scale).rounded(.down)) & ~1)
        }
        let scaleX = CGFloat(width) / CGFloat(sourceWidth)
        let scaleY = CGFloat(height) / CGFloat(sourceHeight)
        let bitrate = max(width * height * 4, 3_500_000)
        let videoWriteSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitrate],
        ]
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: videoWriteSettings)
        videoIn.transform = videoTrack.preferredTransform
        videoIn.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoIn,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ])
        guard writer.canAdd(videoIn) else { return false }
        writer.add(videoIn)

        var audioIn: AVAssetWriterInput?
        var audioOut: AVAssetReaderTrackOutput?
        if let audioTrack {
            let hint = audioTrack.formatDescriptions.first.map { $0 as! CMFormatDescription }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hint)
            input.expectsMediaDataInRealTime = false
            let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
            if writer.canAdd(input), reader.canAdd(output) {
                writer.add(input)
                reader.add(output)
                audioIn = input
                audioOut = output
            }
        }

        // Timed metadata tracks (Live Photo's still-image-time is one).
        var metaInputs: [AVAssetWriterInput] = []
        var metaOutputs: [AVAssetReaderTrackOutput] = []
        for track in metaTracks {
            let hint = track.formatDescriptions.first.map { $0 as! CMFormatDescription }
            let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: hint)
            input.expectsMediaDataInRealTime = false
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            guard writer.canAdd(input), reader.canAdd(output) else { return false }
            writer.add(input)
            reader.add(output)
            metaInputs.append(input)
            metaOutputs.append(output)
        }

        writer.metadata = metadata
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)
        guard reader.startReading() else {
            writer.cancelWriting()
            return false
        }
        guard let pool = adaptor.pixelBufferPool else {
            reader.cancelReading()
            writer.cancelWriting()
            return false
        }

        let cubeData = look.cube.flatMap { rgbaCubeData($0, size: look.cubeSize) }
        // A private context for the movie keeps its render queue from
        // serialising behind the still bake on the shared `PostGrade.context`.
        let movieContext = CIContext(options: [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            .cacheIntermediates: false,
        ])

        var videoSample = videoOut.copyNextSampleBuffer()
        var audioSample = audioOut?.copyNextSampleBuffer()
        var metaSamples: [CMSampleBuffer?] = metaOutputs.map { $0.copyNextSampleBuffer() }
        var metaCount = 0
        var ok = true

        while ok && (videoSample != nil || audioSample != nil || metaSamples.contains(where: { $0 != nil })) {
            if let sample = videoSample {
                guard waitReady(videoIn, writer) else { ok = false; break }
                if let imageBuffer = CMSampleBufferGetImageBuffer(sample) {
                    let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                    guard let graded = render(imageBuffer, look: look, cubeData: cubeData, pool: pool,
                                              scaleX: scaleX, scaleY: scaleY, context: movieContext),
                          adaptor.append(graded, withPresentationTime: pts) else {
                        ok = false
                        break
                    }
                }
                videoSample = videoOut.copyNextSampleBuffer()
            }
            if ok, let sample = audioSample, let audioIn {
                guard waitReady(audioIn, writer) else { ok = false; break }
                if !audioIn.append(sample) {
                    ok = false
                    break
                }
                audioSample = audioOut?.copyNextSampleBuffer()
            }
            if ok {
                for index in metaInputs.indices {
                    guard let sample = metaSamples[index] else { continue }
                    let input = metaInputs[index]
                    guard waitReady(input, writer) else { ok = false; break }
                    if input.append(sample) {
                        metaCount += 1
                    } else {
                        ok = false
                        break
                    }
                    metaSamples[index] = metaOutputs[index].copyNextSampleBuffer()
                }
            }
        }

        if ok, writer.status == .writing {
            videoIn.markAsFinished()
            audioIn?.markAsFinished()
            for input in metaInputs { input.markAsFinished() }
            if reader.status == .reading { reader.cancelReading() }
            let done = DispatchSemaphore(value: 0)
            writer.finishWriting { done.signal() }
            done.wait()
        } else {
            reader.cancelReading()
            writer.cancelWriting()
        }

        guard ok, writer.status == .completed else { return false }
        // If the source carried metadata tracks, make sure they really made it
        // into the output before trusting the file.
        if !metaTracks.isEmpty, metaCount == 0 {
            try? FileManager.default.removeItem(at: outURL)
            return false
        }
        return true
    }

    private static func waitReady(_ input: AVAssetWriterInput, _ writer: AVAssetWriter) -> Bool {
        var spins = 0
        while !input.isReadyForMoreMediaData {
            if writer.status != .writing { return false }
            usleep(1000)
            spins += 1
            if spins > 60_000 { return false } // 60 s safety valve
        }
        return writer.status == .writing
    }

    private static func render(_ buffer: CVPixelBuffer, look: Look, cubeData: Data?,
                               pool: CVPixelBufferPool,
                               scaleX: CGFloat, scaleY: CGFloat,
                               context: CIContext) -> CVPixelBuffer? {
        var image = CIImage(cvPixelBuffer: buffer)
        if look.hasWhiteBalance, let filter = CIFilter(name: "CIColorMatrix") {
            let g = look.gains
            filter.setValue(image, forKey: kCIInputImageKey)
            filter.setValue(CIVector(x: CGFloat(g.x), y: 0, z: 0, w: 0), forKey: "inputRVector")
            filter.setValue(CIVector(x: 0, y: CGFloat(g.y), z: 0, w: 0), forKey: "inputGVector")
            filter.setValue(CIVector(x: 0, y: 0, z: CGFloat(g.z), w: 0), forKey: "inputBVector")
            filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
            if let out = filter.outputImage { image = out }
        }
        if look.tilt > 0.001 {
            image = PostGrade.tiltShift(image, strength: look.tilt)
        }
        if let cubeData, let filter = CIFilter(name: "CIColorCube") {
            filter.setValue(image, forKey: kCIInputImageKey)
            filter.setValue(look.cubeSize, forKey: "inputCubeDimension")
            filter.setValue(cubeData, forKey: "inputCubeData")
            if let out = filter.outputImage { image = out }
        }
        if abs(scaleX - 1) > 0.001 || abs(scaleY - 1) > 0.001 {
            image = image.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        }
        var pixel: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == kCVReturnSuccess,
              let pixel else { return nil }
        let bounds = CGRect(x: 0, y: 0,
                            width: CVPixelBufferGetWidth(pixel),
                            height: CVPixelBufferGetHeight(pixel))
        context.render(image, to: pixel, bounds: bounds,
                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return pixel
    }

    /// Half-float RGBA cube → the float32 RGBA data `CIColorCube` expects.
    private static func rgbaCubeData(_ half: [Float16], size: Int) -> Data? {
        let count = size * size * size * 4
        guard size > 0, half.count >= count else { return nil }
        var rgba = [Float32](repeating: 1, count: count)
        for i in 0..<count { rgba[i] = Float32(half[i]) }
        return rgba.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
