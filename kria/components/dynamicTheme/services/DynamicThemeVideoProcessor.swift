import AVFoundation
import Foundation
import simd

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

    enum BackgroundKey: Sendable {
        case standard
        case alternatePet

        // The second clip has a near-neutral backdrop that changes brightness at the start.
        var tolerance: Double {
            switch self {
            case .standard: DynamicThemeVideoProcessor.backgroundTolerance
            case .alternatePet: 0.065
            }
        }

        // The second source has a flickering strip across the top; don't extend any edge pixels.
        var clearTopFraction: Double { self == .alternatePet ? 24.0 / 970 : 0 }
    }

    // Measured in this theme's 704 x 1248 source, using a top-left origin.
    // Opt-in only; generic conversion must not erase a corner of unrelated videos.
    static let workbenchGenerationLabelRegion = CGRect(x: 40.0 / 704, y: 28.0 / 1248,
                                                       width: 106.0 / 704, height: 50.0 / 1248)

    struct RegionFadeOut: Sendable {
        let region: CGRect
        let startTime: Double
        let endTime: Double

        func opacity(at time: Double) -> Double {
            guard time.isFinite, startTime.isFinite, endTime.isFinite, endTime > startTime else { return 1 }
            if time <= startTime { return 1 }
            if time >= endTime { return 0 }
            let t = (time - startTime) / (endTime - startTime)
            return 1 - t * t * (3 - 2 * t)
        }
    }

    // Verified against frames 114...120: these edge regions contain butterflies, never the person.
    // Fade during the final seven frames and keep the final three frames completely clean (24 fps).
    static func workbenchButterflyFadeOuts(duration: Double) -> [RegionFadeOut] {
        guard duration.isFinite, duration > 7.0 / 24 else { return [] }
        let regions = [
            CGRect(x: 0, y: 360.0 / 1248, width: 120.0 / 704, height: 215.0 / 1248),
            CGRect(x: 638.0 / 704, y: 480.0 / 1248, width: 66.0 / 704, height: 280.0 / 1248)
        ]
        return regions.map { RegionFadeOut(region: $0, startTime: duration - 7.0 / 24,
                                           endTime: duration - 3.0 / 24) }
    }

    // Scale all premultiplied BGRA channels together; alpha-only fading would leave colored fringes.
    static func fadeOutRegions(in buffer: CVPixelBuffer, at time: Double, fades: [RegionFadeOut]) throws {
        let active = fades.filter { $0.opacity(at: time) < 1 }
        guard !active.isEmpty else { return }
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
            throw ProcessingError.cannotAllocateFrame
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let address = CVPixelBufferGetBaseAddress(buffer) else { throw ProcessingError.cannotAllocateFrame }
        let bytes = address.assumingMemoryBound(to: UInt8.self)
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for fade in active {
            let region = fade.region.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !region.isNull, region.width > 0, region.height > 0 else { continue }
            let x0 = max(0, Int(ceil(region.minX * Double(width) - 0.5)))
            let y0 = max(0, Int(ceil(region.minY * Double(height) - 0.5)))
            let x1 = min(width, Int(ceil(region.maxX * Double(width) - 0.5)))
            let y1 = min(height, Int(ceil(region.maxY * Double(height) - 0.5)))
            let opacity = fade.opacity(at: time)
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let offset = y * stride + x * 4
                    for channel in 0..<4 {
                        bytes[offset + channel] = UInt8((Double(bytes[offset + channel]) * opacity).rounded())
                    }
                }
            }
        }
    }

    static func opacity(red: Double, green: Double, blue: Double, background: BackgroundColor,
                        key: BackgroundKey = .standard) -> Double {
        let distance = sqrt(pow(red - background.red, 2) + pow(green - background.green, 2)
                            + pow(blue - background.blue, 2))
        let tolerance = key.tolerance
        if distance <= tolerance { return 0 }
        if distance >= foregroundThreshold { return 1 }
        let t = (distance - tolerance) / (foregroundThreshold - tolerance)
        return t * t * (3 - 2 * t)
    }

    static func estimateBackground(in buffer: CVPixelBuffer, reference: BackgroundColor? = nil,
                                   key: BackgroundKey = .standard) throws -> BackgroundColor {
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
        let top = Int((Double(height) * key.clearTopFraction).rounded())
        guard width > 0, height > top else { throw ProcessingError.cannotAllocateFrame }
        let margin = min(width - 1, min(24, max(1, width / 16)))
        for y in Swift.stride(from: top, to: height, by: max(1, height / 120)) {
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
                opacity(red: reds[$0], green: greens[$0], blue: blues[$0], background: result, key: key) == 0
            }.count
            guard matching * 2 >= reds.count else { throw ProcessingError.invalidBackground }
        }
        return result
    }

    static func removeBackground(from source: CVPixelBuffer, to destination: CVPixelBuffer,
                                 background: BackgroundColor, transparentRegions: [CGRect] = [],
                                 key: BackgroundKey = .standard) throws {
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
        if key == .alternatePet {
            matteAlternatePet(input: input, output: output, inputStride: inputStride, outputStride: outputStride,
                             width: width, height: height, background: background, clearRegions: regions)
            return
        }
        for y in 0..<height {
            for x in 0..<width {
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

    private static func matteAlternatePet(input: UnsafePointer<UInt8>, output: UnsafeMutablePointer<UInt8>,
                                         inputStride: Int, outputStride: Int, width: Int, height: Int,
                                         background: BackgroundColor, clearRegions: [CGRect]) {
        let pixelCount = width * height
        let top = Int((Double(height) * BackgroundKey.alternatePet.clearTopFraction).rounded())
        // A tiny, fixed mark at the upper left is outside the character's motion for the whole clip.
        let markWidth = 112 * width / 720, markHeight = 100 * height / 970
        let screen = SIMD3(Float(background.blue * 255), Float(background.green * 255), Float(background.red * 255))
        var delta = [SIMD3<Float>](repeating: .zero, count: pixelCount)
        var matte = [MattePixel](repeating: .foreground, count: pixelCount)
        var neutral = [Bool](repeating: false, count: pixelCount)
        for y in 0..<height {
            for x in 0..<width {
                let p = y * width + x, i = y * inputStride + x * 4
                let color = SIMD3(Float(input[i]), Float(input[i + 1]), Float(input[i + 2])) - screen
                delta[p] = color
                if y < top || (x < markWidth && y < markHeight)
                    || (!clearRegions.isEmpty && clearRegions.contains(where: {
                        $0.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))
                    })) {
                    matte[p] = .clear
                    continue
                }
                let distance = squaredLength(color)
                let warmth = color.z - color.x, redTint = color.z - color.y
                if distance < 29 * 29 && !(warmth >= 18 && redTint >= 5) {
                    matte[p] = .candidate
                    neutral[p] = distance < 13 * 13 && warmth < 10 && redTint < 9
                }
            }
        }

        // A border connection or a patch of genuinely neutral pixels identifies a background region.
        // The latter also works for enclosed hair and strap gaps without punching holes in skin highlights.
        let horizontal = neutralWindows(neutral, width: width, height: height, radius: 2, vertical: false)
        let seeds = neutralWindows(horizontal, width: width, height: height, radius: 2, vertical: true)
        var component = [Int]()
        for start in 0..<pixelCount where matte[start] == .candidate {
            component.removeAll(keepingCapacity: true)
            component.append(start)
            matte[start] = .visited
            var cursor = 0, hasBackgroundSeed = false
            while cursor < component.count {
                let p = component[cursor], x = p % width, y = p / width
                cursor += 1
                if seeds[p] || x == 0 || x == width - 1 || y == height - 1 { hasBackgroundSeed = true }
                func enqueue(_ q: Int) {
                    if matte[q] == .candidate { matte[q] = .visited; component.append(q) }
                }
                if x > 0 { enqueue(p - 1) }
                if x + 1 < width { enqueue(p + 1) }
                if y > 0 { enqueue(p - width) }
                if y + 1 < height { enqueue(p + width) }
            }
            let fill: MattePixel = hasBackgroundSeed ? .clear : .foreground
            for p in component { matte[p] = fill }
        }

        // Recover narrow gaps before applying the skin holdout. In these parts of the source,
        // the backdrop is tinted by the neighboring strands and may lack a 5×5 neutral core.
        refineAlternatePetGaps(&matte, delta: delta, width: width, height: height)

        // Source-specific holdout: the light neck and chest are inside this tracked part of the figure.
        // Do not paint over strands of verified backdrop entering from either side of the holdout.
        var holdout = [Bool](repeating: false, count: pixelCount)
        let skinRows = Int(234.0 * Double(height) / 970)..<Int(425.0 * Double(height) / 970)
        let skinColumns = Int(382.0 * Double(width) / 720)..<Int(493.0 * Double(width) / 720)
        let margin = max(1, Int(28.0 * Double(width) / 720))
        for y in skinRows {
            let row = y * width
            let right = (skinColumns.lowerBound..<width).last { x in
                let c = delta[row + x]
                return c.z - c.x > 33 || squaredLength(c) > 70 * 70
            } ?? 0
            let lower = skinColumns.lowerBound
            let upper = min(skinColumns.upperBound, right - margin + 1)
            guard lower < upper else { continue }
            func isBackdrop(_ x: Int) -> Bool {
                let c = delta[row + x]
                return squaredLength(c) < 24 * 24 && c.z - c.x <= 10 && c.z - c.y <= 8
            }
            func isClearBackdrop(_ x: Int) -> Bool {
                matte[row + x] == .clear && isBackdrop(x)
            }
            var first = lower, end = upper
            let leftLimit = min(upper, 416 * width / 720)
            let rightLimit = max(lower, 455 * width / 720)
            // Follow only a continuous, nearly neutral run from an already transparent opening.
            if lower >= 2 && isClearBackdrop(lower - 1) && isClearBackdrop(lower - 2) {
                while first < leftLimit && isBackdrop(first) { first += 1 }
            }
            if upper + 1 < width && isClearBackdrop(upper) && isClearBackdrop(upper + 1) {
                while end > max(first, rightLimit) && isBackdrop(end - 1) { end -= 1 }
            }
            for x in first..<end {
                let p = row + x
                if y >= top && (clearRegions.isEmpty || !clearRegions.contains(where: {
                    $0.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))
                })) {
                    matte[p] = .foreground
                    holdout[p] = true
                }
            }
        }

        // The front lock can enclose a whole pocket of backdrop inside the skin holdout.
        // Classify the pocket as a region, not just the runs that reach a holdout boundary.
        for pass in FrontPocketPass.allCases {
            clearAlternatePetFrontPocket(&matte, holdout: &holdout, delta: delta, width: width, height: height,
                                         pass: pass)
        }

        // Only decontaminate the contour. A light pixel surrounded by foreground is solid, regardless of RGB.
        let solid = matte.map { $0 == .foreground }
        let solidRows = neutralWindows(solid, width: width, height: height, radius: 3, vertical: false)
        let interior = neutralWindows(solidRows, width: width, height: height, radius: 3, vertical: true)
        for y in 0..<height {
            for x in 0..<width {
                let p = y * width + x, o = y * outputStride + x * 4
                var premultiplied = SIMD3<Float>.zero
                var alpha: Float = 0
                if solid[p] {
                    let color = delta[p]
                    if interior[p] || holdout[p] {
                        alpha = 1
                        premultiplied = screen + color
                    } else {
                        let foreground = contourColor(at: p, x: x, y: y, width: width, height: height,
                                                      delta: delta, solid: solid, interior: interior)
                        let coverage = dot(color, foreground) / max(1, squaredLength(foreground))
                        // Choke only the brightest spill and re-color mixed pixels from the inward sample.
                        // Dark strands without an opaque neighbor still have coverage close to one.
                        let t = min(1, max(0, (coverage - 0.26) / 0.70))
                        alpha = t * t * (3 - 2 * t)
                        let spill = min(1, max(0, (1 - coverage) * 5))
                        let edgeColor = screen + color + (foreground - color) * spill
                        premultiplied = edgeColor * alpha
                    }
                }
                output[o] = UInt8(min(255, max(0, premultiplied.x.rounded())))
                output[o + 1] = UInt8(min(255, max(0, premultiplied.y.rounded())))
                output[o + 2] = UInt8(min(255, max(0, premultiplied.z.rounded())))
                output[o + 3] = UInt8((alpha * 255).rounded())
            }
        }
    }

    private static func refineAlternatePetGaps(_ matte: inout [MattePixel], delta: [SIMD3<Float>],
                                               width: Int, height: Int) {
        // Reference coordinates follow the moving hair, not an opaque rectangular cutout.
        // The cool back strands need more tolerance than the warm bangs and front strands.
        let hairBands: [(x: Range<Int>, y: Range<Int>, distance: Float, warmth: Float, allowsEnclosed: Bool)] = [
            (280..<380, 24..<65, 33, 14, false),
            (0..<190, 270..<620, 58, 12, true),
            (491..<583, 120..<223, 32, 14, true),
            (493..<595, 235..<565, 33, 14, true)
        ]
        for band in hairBands {
            let columns = (band.x.lowerBound * width / 720)..<(band.x.upperBound * width / 720)
            let rows = (band.y.lowerBound * height / 970)..<(band.y.upperBound * height / 970)
            let limit = band.distance * band.distance
            func matches(_ p: Int, limit: Float, warmth: Float) -> Bool {
                let c = delta[p]
                return squaredLength(c) < limit && c.z - c.x <= warmth && c.z - c.y <= 9
            }
            var component = [Int]()
            for y in rows {
                for x in columns {
                    let start = y * width + x
                    guard matte[start] == .foreground,
                          matches(start, limit: limit, warmth: band.warmth) else { continue }
                    matte[start] = .candidate
                }
            }
            for y in rows {
                for x in columns {
                    let start = y * width + x
                    guard matte[start] == .candidate else { continue }
                    component.removeAll(keepingCapacity: true)
                    component.append(start)
                    matte[start] = .visited
                    var cursor = 0, hasClearNeighbor = false, corePixels = 0
                    while cursor < component.count {
                        let p = component[cursor], px = p % width, py = p / width
                        cursor += 1
                        if matches(p, limit: 24 * 24, warmth: 10) { corePixels += 1 }
                        func inspect(_ q: Int) {
                            if matte[q] == .candidate { matte[q] = .visited; component.append(q) }
                            if matte[q] == .clear && matches(q, limit: 24 * 24, warmth: 10) {
                                hasClearNeighbor = true
                            }
                        }
                        if px > 0 { inspect(p - 1) }
                        if px + 1 < width { inspect(p + 1) }
                        if py > 0 { inspect(p - width) }
                        if py + 1 < height { inspect(p + width) }
                    }
                    // A detached glint is not enough evidence of background on its own.
                    let clear = hasClearNeighbor || (band.allowsEnclosed && corePixels >= 6)
                    // Keep the first pass's visibility distinct from newly cleared pixels while scanning.
                    for p in component { matte[p] = clear ? .gap : .foreground }
                }
            }
            for y in rows {
                for x in columns where matte[y * width + x] == .gap { matte[y * width + x] = .clear }
            }
        }
    }

    private enum FrontPocketPass: CaseIterable { case main, narrow, lowerTip }

    private static func clearAlternatePetFrontPocket(_ matte: inout [MattePixel], holdout: inout [Bool],
                                                    delta: [SIMD3<Float>], width: Int, height: Int,
                                                    pass: FrontPocketPass) {
        // The front lock sometimes leaves a thin upper seam or a separate opening at its lower tip.
        // Each pass is restricted to its part of the original clip, outside the chest highlight.
        let bounds: (x: Range<Int>, y: Range<Int>)
        let shape: (radius: Int, firstRowLimit: Int, span: Int, area: Int)
        let edge: (distance: Float, warmth: Float, tint: Float)
        let coreColor: (distance: Float, warmth: Float, tint: Float, variation: Float)
        switch pass {
        case .main:
            bounds = (425..<585, 232..<418)
            shape = (2, 326, 12, 30)
            edge = (32, 14, 8)
            coreColor = (18, 9, 6, 7)
        case .narrow:
            bounds = (420..<525, 232..<369)
            shape = (1, 335, 18, 45)
            edge = (34, 16, 8)
            coreColor = (23, 13, 7, 8)
        case .lowerTip:
            bounds = (467..<523, 312..<357)
            shape = (1, 335, 14, 45)
            edge = (34, 19, 13)
            coreColor = (24, 16, 12, 12)
        }
        let columns = (bounds.x.lowerBound * width / 720)..<(bounds.x.upperBound * width / 720)
        let rows = (bounds.y.lowerBound * height / 970)..<(bounds.y.upperBound * height / 970)
        guard columns.count >= 5, rows.count >= 5 else { return }
        let radius = max(1, min(shape.radius * width / 720, shape.radius * height / 970))
        let firstPocketRowLimit = shape.firstRowLimit * height / 970
        let minimumCoreSpan = max(1, shape.span * height / 970)
        let minimumCoreArea = max(4, (shape.area * width / 720) * height / 970)
        let minimumClearPixels = max(1, (14 * width / 720) * height / 970)
        // The neck highlight approaches the narrow seam from the left as the character turns.
        let neckBoundary = 450 * width / 720
        let neckStartRow = 285 * height / 970
        let lowerHighlightRow = 347 * height / 970
        let stride = columns.count
        var eligible = [Bool](repeating: false, count: stride * rows.count)
        var core = eligible
        func pixelIndex(_ i: Int) -> Int {
            (rows.lowerBound + i / stride) * width + columns.lowerBound + i % stride
        }
        for y in rows {
            for x in columns {
                guard pass != .narrow || y < neckStartRow || x >= neckBoundary else { continue }
                let p = y * width + x
                let i = (y - rows.lowerBound) * stride + x - columns.lowerBound
                let c = delta[p]
                let distance = squaredLength(c)
                let warmth = c.z - c.x, redTint = c.z - c.y
                // At the bottom of the gap, warm pixels in the holdout are the neck edge.
                if pass == .lowerTip && y >= lowerHighlightRow && holdout[p] && warmth > 14 { continue }
                eligible[i] = distance < edge.distance * edge.distance && warmth <= edge.warmth && redTint <= edge.tint
                guard eligible[i], distance < coreColor.distance * coreColor.distance,
                      warmth <= coreColor.warmth, redTint <= coreColor.tint,
                      x - radius >= columns.lowerBound, x + radius < columns.upperBound,
                      y - radius >= rows.lowerBound, y + radius < rows.upperBound else { continue }
                var low = c, high = c
                for dy in -radius...radius {
                    for dx in -radius...radius {
                        let neighbor = delta[p + dy * width + dx]
                        low = simd_min(low, neighbor)
                        high = simd_max(high, neighbor)
                    }
                }
                let variation = high - low
                core[i] = max(variation.x, variation.y, variation.z) <= coreColor.variation
            }
        }
        var pocket = [Int]()
        for start in core.indices where core[start] && eligible[start] {
            pocket.removeAll(keepingCapacity: true)
            pocket.append(start)
            eligible[start] = false
            var cursor = 0, coreArea = 0, neutralCoreArea = 0, clearPixels = 0
            var firstCoreRow = rows.upperBound, lastCoreRow = 0
            while cursor < pocket.count {
                let i = pocket[cursor], x = i % stride, y = i / stride
                cursor += 1
                let p = pixelIndex(i)
                if pass == .lowerTip && matte[p] == .clear { clearPixels += 1 }
                if core[i] {
                    coreArea += 1
                    let color = delta[p]
                    if color.z - color.y <= (pass == .lowerTip ? 6 : 5) { neutralCoreArea += 1 }
                    firstCoreRow = min(firstCoreRow, rows.lowerBound + y)
                    lastCoreRow = max(lastCoreRow, rows.lowerBound + y)
                }
                func enqueue(_ j: Int) {
                    if eligible[j] { eligible[j] = false; pocket.append(j) }
                }
                if x > 0 { enqueue(i - 1) }
                if x + 1 < stride { enqueue(i + 1) }
                if y > 0 { enqueue(i - stride) }
                if y + 1 < rows.count { enqueue(i + stride) }
            }
            // A real opening has a tall, flat core starting beneath the chin. Small glints
            // and the pale chest lower in the frame must not override the holdout.
            guard firstCoreRow < firstPocketRowLimit, lastCoreRow - firstCoreRow >= minimumCoreSpan,
                  coreArea >= minimumCoreArea else { continue }
            let hasNeutralCore = neutralCoreArea * 3 >= coreArea
            let joinsClearBackground = pass == .lowerTip && clearPixels >= minimumClearPixels
            guard pass == .main || hasNeutralCore || joinsClearBackground else { continue }
            for i in pocket {
                let p = pixelIndex(i)
                matte[p] = .clear
                holdout[p] = false
            }
        }
    }

    private enum MattePixel: UInt8 { case foreground, candidate, visited, clear, gap }

    // Two separable passes are enough to find a solid square without scanning every square in full.
    private static func neutralWindows(_ mask: [Bool], width: Int, height: Int, radius: Int, vertical: Bool) -> [Bool] {
        var result = [Bool](repeating: false, count: mask.count)
        for y in 0..<height {
            for x in 0..<width {
                let axis = vertical ? y : x, end = vertical ? height : width
                guard axis >= radius, axis < end - radius else { continue }
                let p = y * width + x, step = vertical ? width : 1
                result[p] = (-radius...radius).allSatisfy { mask[p + $0 * step] }
            }
        }
        return result
    }

    private static func contourColor(at p: Int, x: Int, y: Int, width: Int, height: Int,
                                     delta: [SIMD3<Float>], solid: [Bool], interior: [Bool]) -> SIMD3<Float> {
        let color = delta[p]
        let length = squaredLength(color)
        var bestScore: Float = 0
        var foreground = color
        for dy in -4...4 where (0..<height).contains(y + dy) {
            for dx in -4...4 where (0..<width).contains(x + dx) {
                let q = p + dy * width + dx
                guard solid[q], q != p else { continue }
                let candidate = delta[q], strength = squaredLength(candidate)
                let projection = dot(color, candidate)
                guard strength > length, projection > 0 else { continue }
                let aligned = projection * projection >= 0.72 * strength * length
                let nearNeutralSpill = length < 95 * 95 && abs(color.z - color.x) < 18
                    && dx * dx + dy * dy <= 9 && interior[q] && strength > length * 4
                guard aligned || nearNeutralSpill else { continue }
                let score = projection / Float(5 + dx * dx + dy * dy) * (interior[q] ? 1.6 : 1)
                if score > bestScore { bestScore = score; foreground = candidate }
            }
        }
        // A very pale isolated pixel at the contour is more likely compression spill than a strand.
        if bestScore == 0, length < 45 * 45 { return color * 3 }
        return foreground
    }

    private static func squaredLength(_ value: SIMD3<Float>) -> Float { dot(value, value) }

    private static func dot(_ lhs: SIMD3<Float>, _ rhs: SIMD3<Float>) -> Float {
        let product = lhs * rhs
        return product.x + product.y + product.z
    }

    static func export(source: URL, destination: URL, transparentRegions: [CGRect] = [],
                       fadeOuts: [RegionFadeOut] = [], key: BackgroundKey = .standard) async throws {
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
                        let background = try estimateBackground(in: sourceBuffer, reference: referenceBackground, key: key)
                        // The neutral backdrop of the alternate pet must be estimated independently per frame.
                        if key == .standard && referenceBackground == nil { referenceBackground = background }
                        var buffer: CVPixelBuffer?
                        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                              let buffer else { throw ProcessingError.cannotAllocateFrame }
                        try removeBackground(from: sourceBuffer, to: buffer, background: background,
                                             transparentRegions: transparentRegions, key: key)
                        let time = CMSampleBufferGetPresentationTimeStamp(sample)
                        try fadeOutRegions(in: buffer, at: CMTimeGetSeconds(time), fades: fadeOuts)
                        guard adaptor.append(buffer, withPresentationTime: time) else {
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
        let flags = Set(arguments.dropFirst(3))
        guard arguments.count >= 3,
              flags.isSubset(of: ["--remove-generation-label", "--fade-ending-butterflies", "--alternate-pet"]) else {
            throw DynamicThemeVideoProcessor.ProcessingError.exportFailed(
                "需要输入视频与输出 MOV 路径，可选 --remove-generation-label、--fade-ending-butterflies 或 --alternate-pet")
        }
        let source = URL(fileURLWithPath: arguments[1])
        let isAlternatePet = flags.contains("--alternate-pet")
        let regions = flags.contains("--remove-generation-label")
            ? [DynamicThemeVideoProcessor.workbenchGenerationLabelRegion] : []
        var fades: [DynamicThemeVideoProcessor.RegionFadeOut] = []
        if flags.contains("--fade-ending-butterflies") {
            let duration = try await AVURLAsset(url: source).load(.duration)
            fades = DynamicThemeVideoProcessor.workbenchButterflyFadeOuts(duration: CMTimeGetSeconds(duration))
        }
        try await DynamicThemeVideoProcessor.export(
            source: source, destination: URL(fileURLWithPath: arguments[2]),
            transparentRegions: regions, fadeOuts: fades,
            key: isAlternatePet ? .alternatePet : .standard)
        print("透明主题视频已导出")
    }
}
#endif
