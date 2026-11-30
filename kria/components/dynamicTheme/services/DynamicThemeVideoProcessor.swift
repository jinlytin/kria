import AVFoundation
import Foundation

// Offline color keying: retain all animations, not just instances recognized as people.
nonisolated enum DynamicThemeVideoProcessor {
    enum ProcessingError: LocalizedError {
        case invalidVideo, invalidBackground, cannotAllocateFrame, exportFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidVideo: return "视频没有可读取的画面"
            case .invalidBackground: return "无法从视频边缘确定纯色背景，已停止导出"
            case .cannotAllocateFrame: return "无法创建透明视频帧"
            case .exportFailed(let message): return "透明视频导出失败：\(message)"
            }
        }
    }

    struct BackgroundColor: Equatable, Sendable {
        let red: Double
        let green: Double
        let blue: Double
    }

    // Euclidean distance in decoded RGB (not hue alone: bright blue butterflies must survive).
    static let backgroundTolerance = 0.045
    static let foregroundThreshold = 0.17

    // Measured in this theme's 704 x 1248 source, using a top-left origin.
    // Opt-in only; generic conversion must not erase a corner of unrelated videos.
    static let workbenchGenerationLabelRegion = CGRect(x: 40.0 / 704, y: 28.0 / 1248,
                                                       width: 106.0 / 704, height: 50.0 / 1248)

    static func opacity(red: Double, green: Double, blue: Double, background: BackgroundColor) -> Double {
        let distance = sqrt(pow(red - background.red, 2) + pow(green - background.green, 2)
                            + pow(blue - background.blue, 2))
        if distance <= backgroundTolerance { return 0 }
        if distance >= foregroundThreshold { return 1 }
        let t = (distance - backgroundTolerance) / (foregroundThreshold - backgroundTolerance)
        return t * t * (3 - 2 * t)
    }

    static func estimateBackground(in buffer: CVPixelBuffer, reference: BackgroundColor? = nil) throws -> BackgroundColor {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
            throw ProcessingError.cannotAllocateFrame
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let address = CVPixelBufferGetBaseAddress(buffer) else { throw ProcessingError.cannotAllocateFrame }
        let bytes = address.assumingMemoryBound(to: UInt8.self)
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var reds: [Double] = [], greens: [Double] = [], blues: [Double] = []
        guard width > 0, height > 0 else { throw ProcessingError.cannotAllocateFrame }
        let margin = min(width - 1, min(24, max(1, width / 16)))
        for y in Swift.stride(from: 0, to: height, by: max(1, height / 120)) {
            for x in [margin / 4, margin / 2, margin, width - 1 - margin,
                      width - 1 - margin / 2, width - 1 - margin / 4] {
                let offset = y * stride + x * 4
                let r = Double(bytes[offset + 2]) / 255
                let g = Double(bytes[offset + 1]) / 255
                let b = Double(bytes[offset]) / 255
                // Reject an animation crossing the border instead of letting it change the key color.
                if let reference, opacity(red: r, green: g, blue: b, background: reference) > 0.2 { continue }
                reds.append(r); greens.append(g); blues.append(b)
            }
        }
        guard !reds.isEmpty else {
            if let reference { return reference }
            throw ProcessingError.invalidBackground
        }
        let result = BackgroundColor(red: reds.sorted()[reds.count / 2],
                                     green: greens.sorted()[greens.count / 2],
                                     blue: blues.sorted()[blues.count / 2])
        if reference == nil {
            let matching = reds.indices.filter {
                opacity(red: reds[$0], green: greens[$0], blue: blues[$0], background: result) == 0
            }.count
            guard matching * 2 >= reds.count else { throw ProcessingError.invalidBackground }
        }
        return result
    }

    static func removeBackground(from source: CVPixelBuffer, to destination: CVPixelBuffer,
                                 background: BackgroundColor, transparentRegions: [CGRect] = []) throws {
        guard source !== destination,
              CVPixelBufferGetWidth(source) == CVPixelBufferGetWidth(destination),
              CVPixelBufferGetHeight(source) == CVPixelBufferGetHeight(destination),
              CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA,
              CVPixelBufferGetPixelFormatType(destination) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else {
            throw ProcessingError.cannotAllocateFrame
        }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard CVPixelBufferLockBaseAddress(destination, []) == kCVReturnSuccess else {
            throw ProcessingError.cannotAllocateFrame
        }
        defer { CVPixelBufferUnlockBaseAddress(destination, []) }
        guard let sourceAddress = CVPixelBufferGetBaseAddress(source),
              let destinationAddress = CVPixelBufferGetBaseAddress(destination) else {
            throw ProcessingError.cannotAllocateFrame
        }
        let input = sourceAddress.assumingMemoryBound(to: UInt8.self)
        let output = destinationAddress.assumingMemoryBound(to: UInt8.self)
        let inputStride = CVPixelBufferGetBytesPerRow(source)
        let outputStride = CVPixelBufferGetBytesPerRow(destination)
        let width = CVPixelBufferGetWidth(source), height = CVPixelBufferGetHeight(source)
        let regions = transparentRegions.map {
            CGRect(x: $0.minX * Double(width), y: $0.minY * Double(height),
                   width: $0.width * Double(width), height: $0.height * Double(height))
        }
        for y in 0..<height {
            for x in 0..<CVPixelBufferGetWidth(source) {
                let i = y * inputStride + x * 4, o = y * outputStride + x * 4
                if regions.contains(where: { $0.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) }) {
                    output[o] = 0; output[o + 1] = 0; output[o + 2] = 0; output[o + 3] = 0
                    continue
                }
                let b = Double(input[i]) / 255, g = Double(input[i + 1]) / 255, r = Double(input[i + 2]) / 255
                let alpha = opacity(red: r, green: g, blue: b, background: background)
                // Unmix the old screen color: C = alpha * foreground + (1-alpha) * screen.
                // Write premultiplied BGRA, not the original contaminated edge RGB.
                func channel(_ value: Double, screen: Double) -> UInt8 {
                    UInt8((min(alpha, max(0, value - (1 - alpha) * screen)) * 255).rounded())
                }
                output[o] = channel(b, screen: background.blue)
                output[o + 1] = channel(g, screen: background.green)
                output[o + 2] = channel(r, screen: background.red)
                output[o + 3] = UInt8((alpha * 255).rounded())
            }
        }
    }

    static func export(source: URL, destination: URL, transparentRegions: [CGRect] = []) async throws {
        // AVAssetWriter refuses existing destinations; never overwrite the user's source.
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ProcessingError.invalidVideo
        }
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let fps = try await track.load(.nominalFrameRate)
        let conversion = Task.detached(priority: .utility) {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            output.alwaysCopiesSampleData = false
            reader.add(output)
            let writer = try AVAssetWriter(outputURL: destination, fileType: .mov)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.hevcWithAlpha,
                AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: [
                    AVVideoQualityKey: 0.9, AVVideoExpectedSourceFrameRateKey: max(1, Int(fps))
                ]
            ])
            input.transform = transform
            input.expectsMediaDataInRealTime = false
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: Int(size.width),
                    kCVPixelBufferHeightKey as String: Int(size.height),
                    kCVPixelBufferIOSurfacePropertiesKey as String: [:]
                ])
            writer.add(input)
            guard writer.startWriting(), reader.startReading() else {
                throw ProcessingError.exportFailed((writer.error ?? reader.error)?.localizedDescription ?? "无法启动")
            }
            writer.startSession(atSourceTime: .zero)
            var referenceBackground: BackgroundColor?
            var count = 0
            do {
                while let sample = output.copyNextSampleBuffer() {
                    try Task.checkCancellation()
                    while !input.isReadyForMoreMediaData {
                        guard writer.status == .writing else {
                            throw ProcessingError.exportFailed(writer.error?.localizedDescription ?? "编码已停止")
                        }
                        try Task.checkCancellation()
                        try await Task.sleep(for: .milliseconds(2))
                    }
                    try autoreleasepool {
                        guard let sourceBuffer = CMSampleBufferGetImageBuffer(sample),
                              let pool = adaptor.pixelBufferPool else { throw ProcessingError.cannotAllocateFrame }
                        let background = try estimateBackground(in: sourceBuffer, reference: referenceBackground)
                        if referenceBackground == nil { referenceBackground = background }
                        var buffer: CVPixelBuffer?
                        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                              let buffer else { throw ProcessingError.cannotAllocateFrame }
                        try removeBackground(from: sourceBuffer, to: buffer, background: background,
                                             transparentRegions: transparentRegions)
                        guard adaptor.append(buffer, withPresentationTime: CMSampleBufferGetPresentationTimeStamp(sample)) else {
                            throw ProcessingError.exportFailed(writer.error?.localizedDescription ?? "无法写入画面")
                        }
                        count += 1
                    }
                }
                guard reader.status == .completed, count > 0 else {
                    throw ProcessingError.exportFailed(reader.error?.localizedDescription ?? "没有完整的视频帧")
                }
                try Task.checkCancellation()
                input.markAsFinished()
                await writer.finishWriting()
                try Task.checkCancellation()
                guard writer.status == .completed else {
                    throw ProcessingError.exportFailed(writer.error?.localizedDescription ?? "未完成编码")
                }
            } catch {
                reader.cancelReading()
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
        }
        try await withTaskCancellationHandler {
            try await conversion.value
        } onCancel: {
            conversion.cancel()
        }
    }
}

#if DYNAMIC_THEME_EXPORT
@main
private enum DynamicThemeExportCommand {
    static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 3 || (arguments.count == 4 && arguments[3] == "--remove-generation-label") else {
            throw DynamicThemeVideoProcessor.ProcessingError.exportFailed(
                "需要输入视频与输出 MOV 路径，可选 --remove-generation-label 清除工作台素材左上角标识")
        }
        let regions = arguments.count == 4 ? [DynamicThemeVideoProcessor.workbenchGenerationLabelRegion] : []
        try await DynamicThemeVideoProcessor.export(
            source: URL(fileURLWithPath: arguments[1]),
            destination: URL(fileURLWithPath: arguments[2]), transparentRegions: regions)
        print("透明主题视频已导出")
    }
}
#endif
