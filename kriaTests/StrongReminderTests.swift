import AppKit
import AVFoundation
import Foundation
import SwiftUI
import XCTest
@testable import kria

final class StrongReminderTests: XCTestCase {
    func testColorKeyRemovesBackgroundNoiseButKeepsBlueButterfliesAndDarkHair() {
        let key = DynamicThemeVideoProcessor.BackgroundColor(red: 65.0 / 255, green: 109.0 / 255, blue: 115.0 / 255)
        func alpha(_ r: Double, _ g: Double, _ b: Double) -> Double {
            DynamicThemeVideoProcessor.opacity(red: r, green: g, blue: b, background: key)
        }
        XCTAssertEqual(alpha(key.red, key.green, key.blue), 0)
        XCTAssertEqual(alpha(key.red + 0.015, key.green - 0.012, key.blue + 0.01), 0,
                       "压缩噪声不能留下背景色斑")
        XCTAssertEqual(alpha(0.25, 0.65, 0.95), 1, "相似蓝色色相的蝴蝶不能一起被扣掉")
        XCTAssertEqual(alpha(0.85, 0.7, 0.25), 1, "独立动画不依赖人物实例识别")
        XCTAssertEqual(alpha(0.04, 0.03, 0.04), 1, "深色发丝应保留")
        XCTAssertEqual(alpha(0.85, 0.68, 0.60), 1, "肤色应保留")
        let partial = alpha(key.red, key.green + 0.10, key.blue)
        XCTAssertGreaterThan(partial, 0)
        XCTAssertLessThan(partial, 1, "边缘使用连续透明度，不是硬切边")
    }

    func testColorKeyClearsEnclosedHairGapsAndUnmixesScreenColorAtEdges() throws {
        func buffer() throws -> CVPixelBuffer {
            var result: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferCreate(nil, 8, 8, kCVPixelFormatType_32BGRA, nil, &result), kCVReturnSuccess)
            return try XCTUnwrap(result)
        }
        let source = try buffer(), destination = try buffer()
        let key = DynamicThemeVideoProcessor.BackgroundColor(red: 65.0 / 255, green: 109.0 / 255, blue: 115.0 / 255)
        CVPixelBufferLockBaseAddress(source, [])
        let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(source)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(source)
        for y in 0..<8 {
            for x in 0..<8 {
                let i = y * stride + x * 4
                let hole = x == 3 && y == 3
                bytes[i] = hole ? 115 : 10
                bytes[i + 1] = hole ? 109 : 8
                bytes[i + 2] = hole ? 65 : 10
                bytes[i + 3] = 255
            }
        }
        // A tiny blue butterfly detached from any person still survives.
        bytes[0] = 242; bytes[1] = 166; bytes[2] = 64
        // Mixed edge adjacent to the key color, with fractional opacity.
        bytes[4] = 115; bytes[5] = 135; bytes[6] = 65
        CVPixelBufferUnlockBaseAddress(source, [])
        try DynamicThemeVideoProcessor.removeBackground(from: source, to: destination, background: key)
        CVPixelBufferLockBaseAddress(destination, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(destination, .readOnly) }
        let output = try XCTUnwrap(CVPixelBufferGetBaseAddress(destination)).assumingMemoryBound(to: UInt8.self)
        let outStride = CVPixelBufferGetBytesPerRow(destination)
        XCTAssertEqual(output[3], 255, "蝴蝶不依赖连通性或人物轮廓")
        XCTAssertEqual(output[outStride * 3 + 3 * 4 + 3], 0, "被头发包围的背景孔洞也必须完全透明")
        XCTAssertEqual(output[outStride * 4 + 4 * 4 + 3], 255, "孔洞旁的发丝保持不透明")
        let edgeAlpha = DynamicThemeVideoProcessor.opacity(red: 65.0 / 255, green: 135.0 / 255,
                                                          blue: 115.0 / 255, background: key)
        XCTAssertGreaterThan(edgeAlpha, 0)
        XCTAssertLessThan(edgeAlpha, 1)
        XCTAssertEqual(Double(output[7]) / 255, edgeAlpha, accuracy: 1.0 / 255)
        XCTAssertEqual(Double(output[4]) / 255, key.blue * edgeAlpha, accuracy: 1.0 / 255,
                       "边缘必须减去原背景分量，而非保留脏 RGB")
        for channel in 4..<7 { XCTAssertLessThanOrEqual(output[channel], output[7], "输出为预乘 alpha") }
    }

    func testColorKeyOnlyClearsExplicitLabelRegionWithoutCroppingFrame() throws {
        func buffer() throws -> CVPixelBuffer {
            var result: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferCreate(nil, 8, 8, kCVPixelFormatType_32BGRA, nil, &result), kCVReturnSuccess)
            return try XCTUnwrap(result)
        }
        let source = try buffer(), destination = try buffer()
        CVPixelBufferLockBaseAddress(source, [])
        let input = try XCTUnwrap(CVPixelBufferGetBaseAddress(source)).assumingMemoryBound(to: UInt8.self)
        let sourceStride = CVPixelBufferGetBytesPerRow(source)
        for y in 0..<8 {
            for x in 0..<8 {
                let i = y * sourceStride + x * 4
                input[i] = 242; input[i + 1] = 166; input[i + 2] = 64; input[i + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(source, [])
        let key = DynamicThemeVideoProcessor.BackgroundColor(red: 65.0 / 255, green: 109.0 / 255, blue: 115.0 / 255)
        try DynamicThemeVideoProcessor.removeBackground(from: source, to: destination, background: key,
            transparentRegions: [CGRect(x: 1.0 / 8, y: 1.0 / 8, width: 2.0 / 8, height: 2.0 / 8)])
        CVPixelBufferLockBaseAddress(destination, .readOnly)
        let output = try XCTUnwrap(CVPixelBufferGetBaseAddress(destination)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(destination)
        for y in 0..<8 {
            for x in 0..<8 {
                let i = y * stride + x * 4
                if (1..<3).contains(x) && (1..<3).contains(y) {
                    for channel in 0..<4 { XCTAssertEqual(output[i + channel], 0) }
                } else {
                    XCTAssertEqual(output[i + 3], 255, "标识范围外的人物与动画不得被清除")
                    XCTAssertEqual(output[i], 242)
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(destination, .readOnly)
        try DynamicThemeVideoProcessor.removeBackground(from: source, to: destination, background: key)
        CVPixelBufferLockBaseAddress(destination, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(destination, .readOnly) }
        XCTAssertEqual(output[stride + 4 + 3], 255, "通用转换默认不得清除标识区域")
    }

    func testRegionFadeOutKeepsEarlierAnimationAndClearsOnlyItsPremultipliedPixels() throws {
        let fade = DynamicThemeVideoProcessor.RegionFadeOut(
            region: CGRect(x: -0.25, y: 0.25, width: 0.75, height: 0.5), startTime: 4, endTime: 5)
        XCTAssertEqual(fade.opacity(at: 3), 1)
        XCTAssertEqual(fade.opacity(at: 4), 1)
        XCTAssertEqual(fade.opacity(at: 4.5), 0.5)
        XCTAssertEqual(fade.opacity(at: 5), 0)
        XCTAssertEqual(fade.opacity(at: 6), 0)
        XCTAssertEqual(fade.opacity(at: .nan), 1)
        var buffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 8, 8, kCVPixelFormatType_32BGRA, nil, &buffer), kCVReturnSuccess)
        let pixels = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        for y in 0..<8 {
            for x in 0..<8 {
                let i = y * stride + x * 4
                bytes[i] = 120; bytes[i + 1] = 80; bytes[i + 2] = 40; bytes[i + 3] = 200
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        try DynamicThemeVideoProcessor.fadeOutRegions(in: pixels, at: 4, fades: [fade])
        try DynamicThemeVideoProcessor.fadeOutRegions(in: pixels, at: 4.5, fades: [fade])
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        let inside = 2 * stride
        XCTAssertEqual(Array(UnsafeBufferPointer(start: bytes + inside, count: 4)), [60, 40, 20, 100])
        XCTAssertEqual(bytes[3], 200, "渐隐区域外的头发、身体和动画透明度保持原样")
        XCTAssertEqual(bytes[2 * stride + 4 * 4 + 3], 200)
        CVPixelBufferUnlockBaseAddress(pixels, .readOnly)
        try DynamicThemeVideoProcessor.fadeOutRegions(in: pixels, at: 5, fades: [fade])
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        XCTAssertEqual(Array(UnsafeBufferPointer(start: bytes + inside, count: 4)), [0, 0, 0, 0])
        XCTAssertEqual(bytes[3], 200)
        CVPixelBufferUnlockBaseAddress(pixels, .readOnly)
        let fades = DynamicThemeVideoProcessor.workbenchButterflyFadeOuts(duration: 121.0 / 24)
        XCTAssertEqual(fades.count, 2)
        XCTAssertEqual(fades[0].opacity(at: 114.0 / 24), 1, accuracy: 0.0001)
        XCTAssertEqual(fades[0].opacity(at: 118.0 / 24), 0, accuracy: 0.0001)
        XCTAssertTrue(DynamicThemeVideoProcessor.workbenchButterflyFadeOuts(duration: 0).isEmpty)
    }

    @MainActor
    func testDynamicThemeAssetIsBundledSilentAndHasTransparentFrames() async throws {
        let url = try XCTUnwrap(DynamicThemeAsset.original.url, "人物主题必须内置，不依赖下载目录")
        let asset = AVURLAsset(url: url)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(videoTracks.first)
        let size = try await track.load(.naturalSize)
        let fps = try await track.load(.nominalFrameRate)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(size, CGSize(width: 704, height: 1248))
        XCTAssertEqual(fps, 24)
        XCTAssertEqual(CMTimeGetSeconds(duration), 121.0 / 24, accuracy: 0.01)
        XCTAssertTrue(audioTracks.isEmpty)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var frames = 0
        while let sample = output.copyNextSampleBuffer() {
            let buffer = try XCTUnwrap(CMSampleBufferGetImageBuffer(sample))
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
            let width = CVPixelBufferGetWidth(buffer)
            let height = CVPixelBufferGetHeight(buffer)
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            XCTAssertEqual(bytes[3], 0, "每一帧的背景角落必须透明")
            XCTAssertEqual(bytes[(width - 1) * 4 + 3], 0)
            var labelAlpha: UInt8 = 0
            for y in 28..<78 {
                for x in 40..<146 { labelAlpha = max(labelAlpha, bytes[y * stride + x * 4 + 3]) }
            }
            XCTAssertEqual(labelAlpha, 0, "每一帧左上角的 AI生成 文字、边框与压缩残影必须全部透明")
            // Coordinates refer to exact decoded frames, not a fixed point throughout the animation.
            if frames == 72 {
                XCTAssertGreaterThan(bytes[626 * stride + 580 * 4 + 3], 240,
                                     "原先漏掉的独立蓝色动画细节必须保留")
            }
            if frames == 96 {
                XCTAssertEqual(bytes[511 * stride + 548 * 4 + 3], 0,
                               "头发与身体之间的原背景孔洞必须扣掉")
            }
            if frames >= 118 {
                var butterflyAlpha: UInt8 = 0
                for region in [CGRect(x: 0, y: 360, width: 120, height: 215),
                               CGRect(x: 638, y: 480, width: 66, height: 280)] {
                    for y in Int(region.minY)..<Int(region.maxY) {
                        for x in Int(region.minX)..<Int(region.maxX) {
                            butterflyAlpha = max(butterflyAlpha, bytes[y * stride + x * 4 + 3])
                        }
                    }
                }
                XCTAssertEqual(butterflyAlpha, 0, "最后三帧必须清除两侧残缺蝴蝶，停止画面应干净")
            }
            if frames == 120 {
                XCTAssertEqual(bytes[516 * stride + 536 * 4 + 3], 0,
                               "人物移动后发丝孔洞仍必须透明")
            }
            // The person moves across the frame; a fixed center pixel can become background.
            var opaqueSamples = 0
            var transparentSamples = 0
            for y in Swift.stride(from: 0, to: height, by: 8) {
                for x in Swift.stride(from: 0, to: width, by: 8) {
                    let alpha = bytes[y * stride + x * 4 + 3]
                    if alpha > 240 { opaqueSamples += 1 }
                    if alpha == 0 { transparentSamples += 1 }
                }
            }
            let totalSamples = (width / 8) * (height / 8)
            XCTAssertGreaterThan(opaqueSamples, totalSamples / 5, "每一帧都应保留实体人物")
            XCTAssertGreaterThan(transparentSamples, totalSamples / 3, "背景应占有足够的完全透明区域")
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
            frames += 1
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertEqual(frames, 121)
    }

    @MainActor
    func testAlternateDesktopPetMattePreservesSkinAndRemovesBackgroundAndSpill() async throws {
        let url = try XCTUnwrap(DynamicThemeAsset.alternate.url)
        let asset = AVURLAsset(url: url)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(videoTracks.first)
        let size = try await track.load(.naturalSize)
        let fps = try await track.load(.nominalFrameRate)
        XCTAssertEqual(size, CGSize(width: 720, height: 970))
        XCTAssertEqual(fps, 24)
        XCTAssertTrue(audioTracks.isEmpty)

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        // The narrow gaps move between strands, behind the shoulder and beside the neck holdout.
        let gaps = [0: [(525, 420), (107, 325), (461, 894), (67, 419), (509, 512)],
                    38: [(525, 197)], 48: [(528, 490), (125, 347), (518, 550), (84, 450)],
                    52: [(508, 377)], 60: [(483, 330)], 84: [(546, 350)],
                    96: [(537, 473), (128, 358), (518, 550)], 106: [(479, 329)],
                    108: [(548, 353)], 120: [(537, 548), (57, 474), (89, 475)]]
        // Thin seams and lower-tip gaps can acquire slight alpha noise during HEVC encoding.
        let frontSeams = [8: [(472, 344)], 18: [(467, 303), (483, 338)], 19: [(462, 296)],
                          43: [(460, 318)], 54: [(474, 300)], 66: [(466, 270), (490, 331)],
                          78: [(462, 324)], 90: [(479, 329), (484, 334), (485, 343)],
                          91: [(480, 334)], 96: [(458, 262)], 103: [(472, 324)],
                          113: [(482, 334)], 115: [(480, 334), (483, 338), (487, 351)]]
        // The previous matte left these entire under-chin patches opaque, not just isolated pixels.
        let frontPockets: [Int: (x: Range<Int>, y: Range<Int>)] = [
            12: (478..<487, 306..<322), 38: (468..<475, 277..<314), 60: (478..<488, 266..<281),
            84: (475..<481, 261..<280), 90: (483..<490, 339..<346), 91: (480..<484, 338..<344),
            103: (468..<479, 312..<339), 108: (479..<485, 264..<276)
        ]
        let skin = [0: [(424, 381), (438, 395), (445, 367)], 12: [(423, 345), (443, 350), (447, 376)],
                    30: [(459, 304), (445, 311)], 38: [(423, 345), (443, 350)],
                    60: [(473, 360), (487, 353)], 61: [(473, 360), (487, 353)],
                    84: [(452, 360), (447, 376), (456, 384)],
                    96: [(446, 296)], 103: [(447, 376), (456, 384), (465, 394)],
                    120: [(487, 353), (452, 339)]]
        let spill = [0: [(180, 215), (20, 431), (545, 689), (471, 876)],
                     48: [(552, 164), (127, 354), (550, 538)], 120: [(569, 143), (554, 870)]]
        var frame = 0
        while let sample = output.copyNextSampleBuffer() {
            let buffer = try XCTUnwrap(CMSampleBufferGetImageBuffer(sample))
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            func alpha(_ x: Int, _ y: Int) -> UInt8 { bytes[y * stride + x * 4 + 3] }
            for (x, y) in [(0, 0), (719, 0), (0, 969), (719, 969)] + (gaps[frame] ?? []) {
                XCTAssertEqual(alpha(x, y), 0, "第 \(frame) 帧的 (\(x), \(y)) 应完全透明")
            }
            for (x, y) in frontSeams[frame] ?? [] {
                XCTAssertLessThanOrEqual(alpha(x, y), 2, "第 \(frame) 帧的前发束缝隙 (\(x), \(y)) 应透明")
            }
            if let pocket = frontPockets[frame] {
                let peak = pocket.y.reduce(UInt8(0)) { current, y in
                    max(current, pocket.x.reduce(UInt8(0)) { max($0, alpha($1, y)) })
                }
                XCTAssertLessThanOrEqual(peak, 2, "第 \(frame) 帧下巴与前发束间的整块背景应透明")
            }
            let topStripAlpha = (0..<24).reduce(UInt8(0)) { current, y in
                max(current, (0..<720).reduce(UInt8(0)) { max($0, alpha($1, y)) })
            }
            XCTAssertEqual(topStripAlpha, 0, "第 \(frame) 帧的闪烁顶边必须整条透明")
            let cornerAlpha = (24..<100).reduce(UInt8(0)) { current, y in
                max(current, (0..<112).reduce(UInt8(0)) { max($0, alpha($1, y)) })
            }
            XCTAssertEqual(cornerAlpha, 0, "第 \(frame) 帧左上角不应残留亮点")
            XCTAssertGreaterThan(alpha(310, 170), 240, "去白底不能移除人物主体")
            for (x, y) in skin[frame] ?? [] {
                XCTAssertEqual(alpha(x, y), 255, "第 \(frame) 帧的颈胸肤色不能被误抠")
            }
            for (x, y) in spill[frame] ?? [] {
                let offset = y * stride + x * 4
                XCTAssertLessThanOrEqual(alpha(x, y), 35, "不能保留原白边的覆盖率")
                XCTAssertLessThanOrEqual(max(bytes[offset], bytes[offset + 1], bytes[offset + 2]), 40,
                                         "不能把原白边混入深色桌面")
            }
            frame += 1
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertEqual(frame, 121)
    }

    @MainActor
    func testDesktopPetRoutesTransparentPixelsToTheWindowBehindIt() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let backdrop = NSWindow(contentRect: screen.insetBy(dx: 40, dy: 40),
                                styleMask: .borderless, backing: .buffered, defer: false)
        backdrop.isReleasedWhenClosed = false
        backdrop.backgroundColor = .white
        defer { backdrop.close() }
        backdrop.orderFrontRegardless()

        for skin in DynamicThemeAsset.allCases {
            let url = try XCTUnwrap(skin.url)
            let controller = DynamicThemeWindowController(assetURLs: [url])
            defer { controller.close() }
            controller.attach(to: backdrop)
            let window = try XCTUnwrap(controller.themeWindow)
            let view = try XCTUnwrap(window.contentView as? DynamicThemePlayerView)
            window.setFrame(NSRect(x: screen.midX - 120, y: screen.midY - 190, width: 240, height: 380), display: true)
            for _ in 0..<60 {
                if view.isReadyForDisplay, !view.videoRect.isEmpty { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTAssertTrue(view.isReadyForDisplay, skin.rawValue)
            let video = view.videoRect
            XCTAssertFalse(video.isEmpty)
            func hit(at point: NSPoint) -> Int {
                NSWindow.windowNumber(at: window.convertPoint(toScreen: point), belowWindowWithWindowNumber: 0)
            }
            let background = NSPoint(x: video.minX + video.width * 0.04, y: video.maxY - video.height * 0.04)
            let character = NSPoint(x: video.midX, y: video.maxY - video.height * 0.43)
            XCTAssertEqual(hit(at: NSPoint(x: 2, y: view.bounds.midY)), backdrop.windowNumber,
                           "\(skin.rawValue)：视频外留白也应穿透")
            XCTAssertEqual(hit(at: background), backdrop.windowNumber, "\(skin.rawValue)：视频背景不应遮挡下方窗口")
            XCTAssertEqual(hit(at: character), window.windowNumber, "\(skin.rawValue)：人物主体应可交互")
            // Ordering changes are committed asynchronously by WindowServer.
            controller.setPetEnabled(false)
            for _ in 0..<30 {
                if hit(at: character) == backdrop.windowNumber { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(hit(at: character), backdrop.windowNumber, "隐藏桌宠后不应再命中人物")
            controller.setPetEnabled(true)
            for _ in 0..<30 {
                if hit(at: character) == window.windowNumber { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(hit(at: character), window.windowNumber, "恢复桌宠后应重新启用人物命中")

            for _ in 0..<70 {
                if !controller.isPlayingAnimation { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertFalse(controller.isPlayingAnimation, "动画应播放一次并停在片尾")
            XCTAssertEqual(hit(at: background), backdrop.windowNumber, "停帧后的透明区域仍应穿透")
            XCTAssertEqual(hit(at: character), window.windowNumber, "停帧后仍应能点击人物重新播放")
        }
    }

    @MainActor
    func testDesktopPetUsesSmallerIndependentWindowWithoutTrackingWorkbench() throws {
        _ = NSApplication.shared
        let controller = DynamicThemeWindowController()
        let parent = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 920, height: 720),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer { controller.close(); parent.close() }
        parent.makeKeyAndOrderFront(nil)
        controller.attach(to: parent)
        let theme = try XCTUnwrap(controller.themeWindow)
        XCTAssertTrue(theme.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(theme.styleMask.contains(.titled))
        XCTAssertEqual(theme.title, "桌宠")
        XCTAssertFalse(theme.canBecomeKey)
        XCTAssertFalse(theme.canBecomeMain)
        XCTAssertFalse(theme.isOpaque)
        XCTAssertEqual(theme.backgroundColor, .clear)
        XCTAssertFalse(theme.hasShadow)
        XCTAssertFalse(theme.ignoresMouseEvents)
        XCTAssertNil(theme.parent, "桌宠始终是独立窗口")
        let previousScale: CGFloat = sqrt(0.5)
        let baseWidth = min(440, max(360, (parent.screen?.visibleFrame.width ?? 1360) - 920))
        let previousWidth = (baseWidth * previousScale).rounded()
        let previousHeight = (parent.frame.height * previousScale).rounded()
        XCTAssertEqual(theme.frame.width, previousWidth * 2 / 3, accuracy: 1)
        XCTAssertEqual(theme.frame.height, previousHeight * 2 / 3, accuracy: 1)
        XCTAssertEqual(theme.frame.minY, parent.frame.minY)
        XCTAssertTrue(try XCTUnwrap(controller.player).isMuted)
        let view = try XCTUnwrap(theme.contentView as? DynamicThemePlayerView)
        XCTAssertFalse(view.isOpaque)
        XCTAssertEqual(view.contentScale, previousScale * 2 / 3, accuracy: 0.0001)
        XCTAssertEqual(view.accessibilityRole(), .button)
        XCTAssertEqual(view.accessibilityLabel(), "桌宠")
        XCTAssertTrue(view.acceptsFirstMouse(for: nil))
        controller.attach(to: parent)
        XCTAssertTrue(controller.themeWindow === theme, "重复配置不得创建重复播放器/窗口")
        let petFrame = theme.frame
        parent.setFrameOrigin(NSPoint(x: parent.frame.minX - 20, y: parent.frame.minY + 10))
        XCTAssertEqual(theme.frame, petFrame, "移动主面板不改变桌宠位置")
        parent.setContentSize(NSSize(width: 940, height: 760))
        XCTAssertEqual(theme.frame, petFrame, "缩放主面板不改变桌宠尺寸")
        parent.close()
        XCTAssertTrue(controller.themeWindow === theme)
        XCTAssertTrue(theme.isVisible, "关闭工作台也应保留桌宠")
        XCTAssertNotNil(controller.player)
    }

    @MainActor
    func testReminderOpeningDetailsAndClosingDoNotAffectDesktopPet() async throws {
        _ = NSApplication.shared
        let (store, defaults, suite) = try makeStore(alertCoordinator: AlertSpy())
        let launcher = StrongReminderWindowLauncher(store: store)
        let controller = DynamicThemeWindowController()
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let parent = NSWindow(contentRect: NSRect(x: screen.maxX - 940, y: screen.minY + 50, width: 920, height: 720),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer {
            controller.close(); launcher.closeWindow(); parent.close(); store.stop()
            defaults.removePersistentDomain(forName: suite)
        }
        parent.makeKeyAndOrderFront(nil)
        controller.attach(to: parent)
        let theme = try XCTUnwrap(controller.themeWindow), player = try XCTUnwrap(controller.player)
        for _ in 0..<30 {
            if CMTimeGetSeconds(player.currentTime()) >= 0.3 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(player.rate, 1)
        let petFrame = theme.frame, item = player.currentItem
        let positionBeforeReminder = CMTimeGetSeconds(player.currentTime())
        func assertIndependentPet() {
            XCTAssertTrue(theme.isVisible, "提醒面板开关不能隐藏桌宠")
            XCTAssertNil(theme.parent)
            XCTAssertEqual(theme.level, .floating)
            XCTAssertEqual(theme.frame, petFrame, "提醒引起主窗口移动时，桌宠位置和尺寸不变")
            XCTAssertTrue(controller.themeWindow === theme)
            XCTAssertTrue(controller.player === player)
            XCTAssertTrue(player.currentItem === item)
            XCTAssertTrue(controller.isPlayingAnimation)
            XCTAssertEqual(player.rate, 1, "提醒不能暂停或重启正在播放的桌宠")
        }
        launcher.showWindow(attachedTo: parent)
        XCTAssertTrue(launcher.isShowing(attachedTo: parent))
        assertIndependentPet()
        let id = store.add()
        launcher.detailsSession.select(try XCTUnwrap(store.item(id: id)))
        launcher.showWindow(attachedTo: parent)
        assertIndependentPet()
        launcher.detailsSession.close()
        launcher.showWindow(attachedTo: parent)
        assertIndependentPet()
        launcher.closeWindow()
        XCTAssertFalse(launcher.isShowing(attachedTo: parent))
        assertIndependentPet()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertGreaterThan(CMTimeGetSeconds(player.currentTime()), positionBeforeReminder,
                             "提醒切换期间动画应持续向前播放，不 seek 回起点")
        launcher.showWindow(attachedTo: parent)
        parent.close()
        XCTAssertTrue(controller.player === player)
        XCTAssertTrue(controller.themeWindow === theme)
        XCTAssertTrue(theme.isVisible)
        XCTAssertNil(launcher.editorWindow)
    }

    @MainActor
    func testDesktopPetAttachesWhileReminderAlreadyOpenWithoutHidingOrPausing() async throws {
        _ = NSApplication.shared
        let parent = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 920, height: 720),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        let launcher = StrongReminderWindowLauncher.shared
        let controller = DynamicThemeWindowController()
        defer { controller.close(); launcher.closeWindow(); parent.close() }
        parent.makeKeyAndOrderFront(nil)
        launcher.showWindow(attachedTo: parent)
        controller.attach(to: parent)
        let theme = try XCTUnwrap(controller.themeWindow), player = try XCTUnwrap(controller.player)
        XCTAssertTrue(theme.isVisible, "即使提醒先打开，桌宠也应独立展示")
        XCTAssertNil(theme.parent)
        for _ in 0..<30 {
            if CMTimeGetSeconds(player.currentTime()) >= 0.1 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(player.rate, 1, "首次动画不受已有提醒状态影响")
        let petFrame = theme.frame
        launcher.closeWindow()
        XCTAssertTrue(theme.isVisible)
        XCTAssertEqual(theme.frame, petFrame)
        XCTAssertEqual(player.rate, 1)
    }

    @MainActor
    func testDesktopPetPlaysOnceStaysWhenMinimizedAndDoubleClickWakesWorkbenchAndReplays() async throws {
        _ = NSApplication.shared
        let controller = DynamicThemeWindowController()
        let host = NSHostingController(rootView: WorkbenchView(desktopPet: controller))
        let parent = NSWindow(contentViewController: host)
        parent.isReleasedWhenClosed = false
        parent.setContentSize(NSSize(width: 920, height: 720))
        defer { controller.close(); parent.close() }
        parent.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        var theme: NSWindow?
        for _ in 0..<30 {
            theme = controller.themeWindow
            if theme?.isVisible == true { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let window = try XCTUnwrap(theme, "打开工作台就必须创建桌宠，不需要点击使用")
        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(StrongReminderWindowLauncher.shared.isShowing(attachedTo: parent))
        let view = try XCTUnwrap(window.contentView as? DynamicThemePlayerView)
        let player = try XCTUnwrap(controller.player)
        for _ in 0..<40 {
            if view.isReadyForDisplay { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(view.isReadyForDisplay, "透明视频必须真实解码出画面")
        XCTAssertEqual(player.rate, 1)
        let firstItem = player.currentItem
        try await Task.sleep(for: .seconds(6))
        XCTAssertEqual(player.rate, 0, "首次动画播完停止，不得自动循环")
        XCTAssertTrue(player.currentItem === firstItem, "单次播放保留原视频实例和最后一帧")
        let stoppedTime = player.currentTime()
        XCTAssertGreaterThan(CMTimeGetSeconds(stoppedTime), 4.8)
        let petFrame = window.frame
        parent.miniaturize(nil)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(parent.isMiniaturized)
        XCTAssertTrue(window.isVisible, "主面板最小化后桌宠仍在桌面")
        XCTAssertNil(window.parent, "最小化时必须独立于主窗口，不能跟着隐藏")
        XCTAssertEqual(window.level, .floating)
        XCTAssertEqual(window.frame, petFrame, "最小化保留桌宠最后的桌面位置与大小")
        XCTAssertTrue(window.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertEqual(player.rate, 0, "最小化不能重新启动已结束的动画")
        XCTAssertEqual(player.currentTime(), stoppedTime)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown,
            location: CGPoint(x: window.frame.width / 2, y: window.frame.height / 2),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 2, pressure: 1))
        view.mouseDown(with: event)
        XCTAssertTrue(parent.isMiniaturized, "按下不能先唤醒，必须等松开确定不是拖动")
        view.mouseUp(with: try petMouseEvent(window, type: .leftMouseUp, clickCount: 2))
        for _ in 0..<40 {
            if !parent.isMiniaturized && player.rate == 1 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertFalse(parent.isMiniaturized, "双击桌宠必须唤醒最小化的主面板")
        XCTAssertTrue(parent.isVisible)
        // The XCTest host may not own foreground activation; key status is only authoritative when active.
        if NSApplication.shared.isActive { XCTAssertTrue(parent.isKeyWindow) }
        XCTAssertFalse(window.canBecomeKey, "桌宠不能抢占工作台焦点")
        XCTAssertTrue(window.isVisible)
        XCTAssertNil(window.parent, "恢复主面板也不重新吸附桌宠")
        XCTAssertEqual(window.level, .floating)
        XCTAssertEqual(player.rate, 1, "点击从头播放一次动画")
        XCTAssertLessThan(CMTimeGetSeconds(player.currentTime()), 1)
        let item = try XCTUnwrap(player.currentItem)
        await Task.detached {
            NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: item)
        }.value
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(player.rate, 1, "后台迟到的上一轮结束通知不能暂停新的点击播放")
        try await Task.sleep(for: .seconds(6))
        XCTAssertEqual(player.rate, 0, "点击触发的动画也只能播放一次")
        XCTAssertTrue(view.accessibilityPerformPress(), "辅助功能点击也可触发动画")
        for _ in 0..<30 {
            if player.rate == 1 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(player.rate, 1)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertTrue(view.accessibilityPerformPress(), "播放期间再次点击应重播而不是排队循环")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertLessThan(CMTimeGetSeconds(player.currentTime()), 0.7)
        parent.miniaturize(nil)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(window.isVisible, "播放中最小化也应保留桌宠")
        XCTAssertNil(window.parent)
        XCTAssertEqual(player.rate, 1, "最小化不打断本次动画，也不产生新循环")
        parent.close()
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(player.rate, 1, "红叉关闭主面板不打断桌宠动画")
        XCTAssertTrue(controller.player === player)
    }

    @MainActor
    func testDesktopPetCompletedAnimationDoesNotRestartAfterReminderOrWindowChanges() async throws {
        _ = NSApplication.shared
        let (store, defaults, suite) = try makeStore(alertCoordinator: AlertSpy())
        let launcher = StrongReminderWindowLauncher(store: store)
        let controller = DynamicThemeWindowController()
        let parent = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 920, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer {
            controller.close(); launcher.closeWindow(); parent.close(); store.stop()
            defaults.removePersistentDomain(forName: suite)
        }
        parent.makeKeyAndOrderFront(nil)
        controller.attach(to: parent)
        let window = try XCTUnwrap(controller.themeWindow), player = try XCTUnwrap(controller.player)
        try await Task.sleep(for: .seconds(7))
        XCTAssertFalse(controller.isPlayingAnimation)
        XCTAssertEqual(player.rate, 0)
        let stoppedFrame = window.frame, stoppedTime = player.currentTime()
        launcher.showWindow(attachedTo: parent)
        XCTAssertTrue(window.isVisible, "提醒打开不能隐藏桌宠")
        XCTAssertEqual(window.frame, stoppedFrame)
        XCTAssertEqual(player.currentTime(), stoppedTime)
        launcher.closeWindow()
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.frame, stoppedFrame)
        XCTAssertEqual(player.currentTime(), stoppedTime)
        XCTAssertEqual(player.rate, 0, "提醒关闭不能重播已结束的桌宠动画")
        parent.setFrameOrigin(NSPoint(x: parent.frame.minX - 10, y: parent.frame.minY + 10))
        XCTAssertEqual(player.rate, 0, "移动、缩放、重新获取焦点不能触发自动播放")
        launcher.showWindow(attachedTo: parent)
        parent.miniaturize(nil)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(window.isVisible, "主面板最小化后，即使提醒此前打开，桌宠也应独立显示")
        XCTAssertNil(window.parent)
        XCTAssertEqual(player.rate, 0)
        launcher.closeWindow()
        parent.deminiaturize(nil)
        parent.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(window.isVisible)
        XCTAssertNil(window.parent, "恢复主面板也不重新吸附桌宠")
        XCTAssertEqual(player.rate, 0, "系统恢复主窗口不能被当成桌宠点击")
    }

    @MainActor
    private func petMouseEvent(_ window: NSWindow, type: NSEvent.EventType, screenPoint: NSPoint? = nil,
                               clickCount: Int = 1) throws -> NSEvent {
        let point = screenPoint.map { window.convertPoint(fromScreen: $0) }
            ?? NSPoint(x: window.frame.width / 2, y: window.frame.height / 2)
        return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1))
    }

    @MainActor
    func testDesktopPetDragBoundsChooseNearestScreenAndFitSmallerDisplays() {
        let left = NSRect(x: -1200, y: 0, width: 1200, height: 900)
        let right = NSRect(x: 0, y: 0, width: 1600, height: 1200)
        let offscreen = NSRect(x: 1800, y: 100, width: 300, height: 500)
        let constrained = DynamicThemeWindowController.constrainedDesktopFrame(offscreen, visibleFrames: [left, right])
        XCTAssertEqual(constrained.origin, NSPoint(x: 1300, y: 100), "越界拖动选择邻近屏幕，不跳回另一块屏幕")
        XCTAssertEqual(constrained, DynamicThemeWindowController.constrainedDesktopFrame(offscreen, visibleFrames: [right, left]),
                       "选屏不受 NSScreen 数组顺序影响")
        let tall = NSRect(x: -1000, y: 80, width: 400, height: 1100)
        let fitted = DynamicThemeWindowController.constrainedDesktopFrame(tall, visibleFrames: [left, right])
        XCTAssertTrue(left.contains(fitted), "拖到更小屏幕或移除大屏后窗口仍完全可见")
        XCTAssertEqual(fitted.height, 900)
        XCTAssertEqual(fitted.width / fitted.height, tall.width / tall.height, accuracy: 0.002)
        XCTAssertEqual(DynamicThemeWindowController.constrainedDesktopFrame(offscreen, visibleFrames: []), offscreen)
        let crossing = NSRect(x: -50, y: 200, width: 300, height: 500)
        XCTAssertEqual(DynamicThemeWindowController.constrainedDesktopFrame(crossing, visibleFrames: [left, right]).minX, 0,
                       "跨屏以窗口中心所在屏幕约束")
    }

    @MainActor
    func testDesktopPetContextMenuRoutesSwitchHideAndQuitWithoutOtherGestures() throws {
        _ = NSApplication.shared
        var switches = 0, hides = 0, quits = 0, plays = 0, activations = 0, moves = 0
        let view = DynamicThemePlayerView(player: AVPlayer(), onQuit: { quits += 1 })
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 200, height: 200),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        view.onPlay = { plays += 1 }
        view.onActivate = { activations += 1 }
        view.onMove = { _ in moves += 1 }
        view.onHide = { hides += 1 }
        view.onSwitch = { switches += 1 }
        let originalFrame = window.frame
        let rightClick = try petMouseEvent(window, type: .rightMouseDown)
        let menu = try XCTUnwrap(view.menu(for: rightClick))
        XCTAssertTrue(menu === view.menu, "原生右键事件应返回桌宠菜单")
        XCTAssertEqual(menu.items.map(\.title), ["切换桌宠", "隐藏桌宠", "退出 Kria 工作台"])
        XCTAssertEqual(switches, 0, "打开菜单不得切换桌宠")
        let quit = try XCTUnwrap(menu.items.last)
        XCTAssertFalse(quit.isSeparatorItem)
        XCTAssertTrue(quit.isEnabled)
        XCTAssertTrue(quit.target === view)
        XCTAssertNotNil(quit.action)
        XCTAssertEqual(quits, 0, "右键打开或取消菜单不得退出应用")
        XCTAssertTrue(view.toolTip?.contains("右键菜单") == true)
        XCTAssertTrue(view.accessibilityHelp()?.contains("右键") == true)
        XCTAssertEqual(plays, 0)
        XCTAssertEqual(activations, 0)
        XCTAssertEqual(moves, 0)
        XCTAssertEqual(window.frame, originalFrame)
        menu.performActionForItem(at: 0)
        XCTAssertEqual(switches, 1)
        XCTAssertEqual(hides, 0)
        menu.performActionForItem(at: 1)
        XCTAssertEqual(hides, 1)
        XCTAssertEqual(quits, 0, "隐藏桌宠不得退出应用")
        menu.performActionForItem(at: 2)
        XCTAssertEqual(quits, 1, "选择退出应调用退出应用动作，不仅隐藏桌宠")
        XCTAssertEqual(plays, 0)
        XCTAssertEqual(activations, 0)
        XCTAssertEqual(moves, 0)
    }

    @MainActor
    func testDesktopPetSwitchReplacesVideoAndPlaysOnceWithoutMovingWindow() async throws {
        _ = NSApplication.shared
        let controller = DynamicThemeWindowController()
        let parent = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 920, height: 720),
                              styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer { controller.close(); parent.close() }
        controller.attach(to: parent)
        let window = try XCTUnwrap(controller.themeWindow)
        let player = try XCTUnwrap(controller.player)
        let view = try XCTUnwrap(window.contentView as? DynamicThemePlayerView)
        let menu = try XCTUnwrap(view.menu(for: petMouseEvent(window, type: .rightMouseDown)))
        let index = menu.indexOfItem(withTitle: "切换桌宠")
        XCTAssertGreaterThanOrEqual(index, 0)
        let originalFrame = window.frame
        let originalItem = try XCTUnwrap(player.currentItem)
        XCTAssertEqual((originalItem.asset as? AVURLAsset)?.url, try XCTUnwrap(DynamicThemeAsset.original.url))

        controller.playAnimationOnce() // Switch while a seek on the original clip is still pending.
        menu.performActionForItem(at: index)
        let alternateItem = try XCTUnwrap(player.currentItem)
        XCTAssertEqual((alternateItem.asset as? AVURLAsset)?.url, try XCTUnwrap(DynamicThemeAsset.alternate.url))
        XCTAssertTrue(controller.isPlayingAnimation)
        XCTAssertEqual(window.frame, originalFrame)
        XCTAssertTrue(controller.themeWindow === window)
        XCTAssertTrue(controller.player === player)
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: originalItem)
        for _ in 0..<30 {
            if CMTimeGetSeconds(player.currentTime()) > 0.1 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertGreaterThan(CMTimeGetSeconds(player.currentTime()), 0.1)
        XCTAssertTrue(controller.isPlayingAnimation, "旧视频的回调不能中断新动画")
        for _ in 0..<80 {
            if !controller.isPlayingAnimation { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertFalse(controller.isPlayingAnimation)
        XCTAssertEqual(player.rate, 0)
        XCTAssertEqual(CMTimeGetSeconds(player.currentTime()), 121.0 / 24, accuracy: 0.05)
        XCTAssertTrue(player.currentItem === alternateItem)
        XCTAssertTrue(window.isVisible)

        menu.performActionForItem(at: index)
        XCTAssertEqual((player.currentItem?.asset as? AVURLAsset)?.url, try XCTUnwrap(DynamicThemeAsset.original.url))
        XCTAssertTrue(controller.isPlayingAnimation)
        XCTAssertEqual(window.frame, originalFrame)
    }

    @MainActor
    func testDesktopPetContextMenuCancelsPendingClickAndDragButPreservesSubsequentClicks() throws {
        _ = NSApplication.shared
        var plays = 0, activations = 0, moves = 0
        let view = DynamicThemePlayerView(player: AVPlayer(), onQuit: {})
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 200, height: 200),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        view.onPlay = { plays += 1 }
        view.onActivate = { activations += 1 }
        view.onMove = { _ in moves += 1 }
        let start = NSPoint(x: window.frame.midX, y: window.frame.midY)
        let end = NSPoint(x: start.x + 20, y: start.y + 15)
        view.mouseDown(with: try petMouseEvent(window, type: .leftMouseDown))
        _ = view.menu(for: try petMouseEvent(window, type: .rightMouseDown))
        view.mouseUp(with: try petMouseEvent(window, type: .leftMouseUp))
        XCTAssertEqual(plays, 0, "取消右键菜单后遗留松开事件不得误播放")
        view.mouseDown(with: try petMouseEvent(window, type: .leftMouseDown, screenPoint: start, clickCount: 2))
        view.mouseDragged(with: try petMouseEvent(window, type: .leftMouseDragged, screenPoint: end, clickCount: 2))
        XCTAssertEqual(moves, 1)
        _ = view.menu(for: try petMouseEvent(window, type: .rightMouseDown))
        view.mouseDragged(with: try petMouseEvent(window, type: .leftMouseDragged, screenPoint: end))
        view.mouseUp(with: try petMouseEvent(window, type: .leftMouseUp, clickCount: 2))
        XCTAssertEqual(moves, 1, "右键菜单应清除未结束的拖动")
        XCTAssertEqual(activations, 0)
        XCTAssertEqual(plays, 0)
        view.mouseDown(with: try petMouseEvent(window, type: .leftMouseDown))
        view.mouseUp(with: try petMouseEvent(window, type: .leftMouseUp))
        XCTAssertEqual(plays, 1, "菜单关闭后正常单击仍应播放")
        view.mouseDown(with: try petMouseEvent(window, type: .leftMouseDown, clickCount: 2))
        view.mouseUp(with: try petMouseEvent(window, type: .leftMouseUp, clickCount: 2))
        XCTAssertEqual(activations, 1, "菜单关闭后双击仍应唤醒")
    }

    @MainActor
    func testDesktopPetDistinguishesClickDoubleClickAndDragOnMouseRelease() throws {
        _ = NSApplication.shared
        let view = DynamicThemePlayerView(player: AVPlayer())
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 200, height: 200),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        var plays = 0, activations = 0, moves: [NSPoint] = []
        view.onPlay = { plays += 1 }
        view.onActivate = { activations += 1 }
        view.onMove = { moves.append($0); window.setFrameOrigin($0) }
        let start = NSPoint(x: window.frame.midX, y: window.frame.midY)
        view.mouseDown(with: try petMouseEvent(window, type: .leftMouseDown, screenPoint: start))
        XCTAssertEqual(plays, 0, "按住鼠标不应立即触发播放")
        view.mouseDragged(with: try petMouseEvent(window, type: .leftMouseDragged,
            screenPoint: NSPoint(x: start.x + 1, y: start.y + 1)))
        XCTAssertTrue(moves.isEmpty, "轻微鼠标抖动不应被误判为拖动")
        view.mouseUp(with: try petMouseEvent(window, type: .leftMouseUp))
        XCTAssertEqual(plays, 1)
        XCTAssertEqual(activations, 0, "单击不得唤醒")
        view.mouseDown(with: try petMouseEvent(window, type: .leftMouseDown, clickCount: 2))
        view.mouseUp(with: try petMouseEvent(window, type: .leftMouseUp, clickCount: 2))
        XCTAssertEqual(activations, 1)
        XCTAssertEqual(plays, 1, "双击只走激活路径，不再额外触发单击")
        let origin = window.frame.origin
        view.mouseDown(with: try petMouseEvent(window, type: .leftMouseDown, screenPoint: start, clickCount: 2))
        view.mouseDragged(with: try petMouseEvent(window, type: .leftMouseDragged,
            screenPoint: NSPoint(x: start.x + 20, y: start.y + 15), clickCount: 2))
        view.mouseDragged(with: try petMouseEvent(window, type: .leftMouseDragged,
            screenPoint: NSPoint(x: start.x + 40, y: start.y + 25), clickCount: 2))
        view.mouseUp(with: try petMouseEvent(window, type: .leftMouseUp, clickCount: 2))
        XCTAssertEqual(window.frame.origin, NSPoint(x: origin.x + 40, y: origin.y + 25),
                       "多次移动按全局坐标计算，不因窗口已移动而跳跃")
        XCTAssertEqual(moves.count, 2)
        XCTAssertEqual(plays, 1)
        XCTAssertEqual(activations, 1, "双击第二次按下后拖动也不能误唤醒")
        view.mouseDown(with: try petMouseEvent(window, type: .leftMouseDown))
        window.contentView = nil
        view.mouseUp(with: try petMouseEvent(window, type: .leftMouseUp))
        XCTAssertEqual(plays, 1, "视图拆除后遗留鼠标松开不得触发动作")
    }

    @MainActor
    func testDraggedDesktopPetKeepsPositionAcrossWorkbenchRestoreResizeAndReminders() async throws {
        _ = NSApplication.shared
        let controller = DynamicThemeWindowController()
        let (store, defaults, suite) = try makeStore(alertCoordinator: AlertSpy())
        let launcher = StrongReminderWindowLauncher(store: store)
        let parent = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 920, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer {
            controller.close(); launcher.closeWindow(); parent.close(); store.stop()
            defaults.removePersistentDomain(forName: suite)
        }
        parent.makeKeyAndOrderFront(nil)
        controller.attach(to: parent)
        let window = try XCTUnwrap(controller.themeWindow), player = try XCTUnwrap(controller.player)
        let view = try XCTUnwrap(window.contentView as? DynamicThemePlayerView)
        try await Task.sleep(for: .seconds(7))
        XCTAssertEqual(player.rate, 0)
        let parentFrame = parent.frame
        let screen = try XCTUnwrap(window.screen ?? NSScreen.main).visibleFrame
        let originalFrame = window.frame
        let target = NSPoint(x: screen.minX + 40, y: screen.minY + 60)
        let start = NSPoint(x: window.frame.midX, y: window.frame.midY)
        let end = NSPoint(x: start.x + target.x - originalFrame.minX, y: start.y + target.y - originalFrame.minY)
        view.mouseDown(with: try petMouseEvent(window, type: .leftMouseDown, screenPoint: start))
        view.mouseDragged(with: try petMouseEvent(window, type: .leftMouseDragged, screenPoint: end))
        view.mouseUp(with: try petMouseEvent(window, type: .leftMouseUp, screenPoint: end))
        XCTAssertEqual(window.frame.origin, target)
        XCTAssertEqual(window.frame.size, originalFrame.size)
        XCTAssertEqual(parent.frame, parentFrame, "拖动子窗口必须只移动桌宠，不带动主面板")
        XCTAssertEqual(player.rate, 0, "拖动不得重播已结束的动画")
        XCTAssertNil(window.parent)
        parent.miniaturize(nil)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(parent.isMiniaturized)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.frame.origin, target, "拖动后最小化仍保留位置")
        let minimizedStart = NSPoint(x: window.frame.midX, y: window.frame.midY)
        let minimizedEnd = NSPoint(x: minimizedStart.x + 20, y: minimizedStart.y + 20)
        view.mouseDown(with: try petMouseEvent(window, type: .leftMouseDown, screenPoint: minimizedStart))
        view.mouseDragged(with: try petMouseEvent(window, type: .leftMouseDragged, screenPoint: minimizedEnd))
        view.mouseUp(with: try petMouseEvent(window, type: .leftMouseUp, screenPoint: minimizedEnd))
        let movedTarget = NSPoint(x: target.x + 20, y: target.y + 20)
        XCTAssertEqual(window.frame.origin, movedTarget)
        XCTAssertTrue(parent.isMiniaturized, "最小化时拖动不能唤醒主面板")
        XCTAssertEqual(player.rate, 0)
        view.mouseDown(with: try petMouseEvent(window, type: .leftMouseDown))
        view.mouseUp(with: try petMouseEvent(window, type: .leftMouseUp))
        for _ in 0..<30 {
            if player.rate == 1 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(player.rate, 1, "单击仍仅播放一次")
        XCTAssertTrue(parent.isMiniaturized, "单击播放不能恢复最小化窗口")
        view.mouseDown(with: try petMouseEvent(window, type: .leftMouseDown, clickCount: 2))
        view.mouseUp(with: try petMouseEvent(window, type: .leftMouseUp, clickCount: 2))
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(parent.isMiniaturized)
        XCTAssertEqual(window.frame.origin, movedTarget, "双击唤醒不能把桌宠吸附回原位")
        XCTAssertNil(window.parent, "拖动后不再作为跟随主窗口的子窗口")
        parent.setFrameOrigin(NSPoint(x: parent.frame.minX + 20, y: parent.frame.minY + 20))
        parent.setContentSize(NSSize(width: 940, height: 760))
        XCTAssertEqual(window.frame.origin, movedTarget, "移动/缩放主面板不改变桌宠自主位置")
        XCTAssertEqual(window.frame.size, originalFrame.size)
        let frameBeforeReminder = window.frame, rateBeforeReminder = player.rate
        launcher.showWindow(attachedTo: parent)
        XCTAssertTrue(window.isVisible, "提醒与拖动后的桌宠独立显示")
        XCTAssertEqual(window.frame, frameBeforeReminder)
        XCTAssertEqual(player.rate, rateBeforeReminder)
        launcher.closeWindow()
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.frame, frameBeforeReminder)
        XCTAssertEqual(player.rate, rateBeforeReminder)
        XCTAssertEqual(window.frame.origin, movedTarget, "提醒开关不改变拖动位置")
        let outside = NSPoint(x: screen.maxX + 10_000, y: screen.maxY + 10_000)
        let dragStart = NSPoint(x: window.frame.midX, y: window.frame.midY)
        view.mouseDown(with: try petMouseEvent(window, type: .leftMouseDown, screenPoint: dragStart))
        view.mouseDragged(with: try petMouseEvent(window, type: .leftMouseDragged, screenPoint: outside))
        view.mouseUp(with: try petMouseEvent(window, type: .leftMouseUp, screenPoint: outside))
        XCTAssertTrue(NSScreen.screens.contains { $0.visibleFrame.contains(window.frame) },
                      "拖到屏幕边缘时应约束可见范围，不能丢失桌宠")
        let finalFrame = window.frame
        parent.close()
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.frame, finalFrame, "关闭工作台应保留最后拖动的位置")
        controller.close()
        XCTAssertFalse(window.isVisible)
        XCTAssertNil(view.onActivate)
        XCTAssertNil(view.onPlay)
        XCTAssertNil(view.onMove)
        XCTAssertNil(view.onHide)
    }

    @MainActor
    func testDesktopPetSurvivesClosingAndDoubleClickReopensTheWorkbenchWithoutCreatingAnotherPet() throws {
        _ = NSApplication.shared
        let controller = DynamicThemeWindowController()
        let first = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 920, height: 720),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let reopened = NSWindow(contentRect: NSRect(x: 70, y: 70, width: 920, height: 720),
                                styleMask: [.titled, .closable], backing: .buffered, defer: false)
        first.isReleasedWhenClosed = false
        reopened.isReleasedWhenClosed = false
        defer { controller.close(); first.close(); reopened.close() }
        first.orderFront(nil)
        var reopenCount = 0
        controller.attach(to: first) { [weak controller] in
            reopenCount += 1
            reopened.orderFront(nil)
            controller?.attach(to: reopened)
        }
        let pet = try XCTUnwrap(controller.themeWindow)
        let player = try XCTUnwrap(controller.player)
        let view = try XCTUnwrap(pet.contentView as? DynamicThemePlayerView)
        let frame = pet.frame
        XCTAssertFalse(pet.canHide, "应用隐藏时不应跟随隐藏桌宠")
        first.close()
        XCTAssertTrue(pet.isVisible)
        view.mouseDown(with: try petMouseEvent(pet, type: .leftMouseDown))
        view.mouseUp(with: try petMouseEvent(pet, type: .leftMouseUp))
        XCTAssertEqual(reopenCount, 0, "单击只播放，不应重新打开主面板")
        view.mouseDown(with: try petMouseEvent(pet, type: .leftMouseDown, clickCount: 2))
        view.mouseUp(with: try petMouseEvent(pet, type: .leftMouseUp, clickCount: 2))
        XCTAssertEqual(reopenCount, 1)
        XCTAssertTrue(reopened.isVisible)
        XCTAssertTrue(controller.themeWindow === pet)
        XCTAssertTrue(controller.player === player)
        XCTAssertEqual(pet.frame, frame)
        controller.activatePet()
        XCTAssertEqual(reopenCount, 1, "新工作台已连接时不能再打开重复窗口")
    }

    @MainActor
    func testDesktopPetContextMenuAndWorkbenchToggleShareVisibilityAcrossWindowChanges() throws {
        _ = NSApplication.shared
        let controller = DynamicThemeWindowController()
        let first = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 920, height: 720),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let reopened = NSWindow(contentRect: NSRect(x: 70, y: 70, width: 920, height: 720),
                                styleMask: [.titled, .closable], backing: .buffered, defer: false)
        first.isReleasedWhenClosed = false
        reopened.isReleasedWhenClosed = false
        defer { controller.close(); first.close(); reopened.close() }
        first.orderFront(nil)
        controller.attach(to: first)
        let pet = try XCTUnwrap(controller.themeWindow)
        let view = try XCTUnwrap(pet.contentView as? DynamicThemePlayerView)
        let menu = try XCTUnwrap(view.menu(for: petMouseEvent(pet, type: .rightMouseDown)))
        let frame = pet.frame
        let player = try XCTUnwrap(controller.player)
        XCTAssertEqual(controller.toggleTitle, "隐藏桌宠")
        let hideIndex = menu.indexOfItem(withTitle: "隐藏桌宠")
        XCTAssertGreaterThanOrEqual(hideIndex, 0)
        menu.performActionForItem(at: hideIndex)
        XCTAssertFalse(controller.isPetEnabled)
        XCTAssertFalse(pet.isVisible)
        XCTAssertEqual(player.rate, 0)
        XCTAssertEqual(controller.toggleTitle, "显示桌宠")
        first.close()
        reopened.orderFront(nil)
        controller.attach(to: reopened)
        XCTAssertFalse(pet.isVisible, "重新打开主面板不能覆盖用户的隐藏选择")
        controller.setPetEnabled(true)
        XCTAssertTrue(pet.isVisible)
        XCTAssertTrue(controller.themeWindow === pet)
        XCTAssertTrue(controller.player === player)
        XCTAssertEqual(pet.frame, frame)
        XCTAssertEqual(controller.toggleTitle, "隐藏桌宠")
        controller.setPetEnabled(false)
        XCTAssertFalse(pet.isVisible)
        XCTAssertEqual(controller.toggleTitle, "显示桌宠")
    }

    @MainActor
    func testDynamicThemeHandlesMissingAssetWithoutCreatingBlankSidebar() {
        let controller = DynamicThemeWindowController(assetURLs: [])
        let parent = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer { controller.close(); parent.close() }
        controller.attach(to: parent)
        XCTAssertNil(controller.themeWindow)
        XCTAssertNil(controller.player)
    }

    func testWorkbenchPaletteUsesOneCenterAndSixSeparateOuterHexagons() {
        let tileWidth = WorkbenchPaletteLayout.tileWidth
        let pitch = tileWidth + WorkbenchPaletteLayout.menuGap
        let slots = WorkbenchPaletteLayout.Slot.allCases
        let miniatureWidth = WorkbenchPaletteLayout.miniatureTileWidth
        let miniature = WorkbenchPaletteLayout.size(tileWidth: miniatureWidth, gap: WorkbenchPaletteLayout.miniatureGap)
        XCTAssertGreaterThan(miniatureWidth, 8)
        XCTAssertLessThanOrEqual(max(miniature.width, miniature.height), WorkbenchPaletteLayout.triggerSize)
        XCTAssertEqual(slots.count, 7)
        XCTAssertEqual(WorkbenchPaletteLayout.Slot.center.offset(pitch: pitch), .zero)
        XCTAssertEqual(WorkbenchPaletteLayout.Slot.desktopPet.offset(pitch: pitch), CGSize(width: pitch, height: 0))
        XCTAssertEqual(tileWidth, 36)
        XCTAssertEqual(WorkbenchPaletteLayout.menuSize.width, 118)
        XCTAssertLessThan(WorkbenchPaletteLayout.menuSize.height, 120)

        let offsets = slots.map { $0.offset(pitch: pitch) }
        for (index, offset) in offsets.enumerated() {
            if slots[index] != .center {
                XCTAssertEqual(hypot(offset.width, offset.height), pitch, accuracy: 0.001)
            }
            for other in offsets.dropFirst(index + 1) {
                XCTAssertGreaterThan(hypot(offset.width - other.width, offset.height - other.height), tileWidth)
            }
        }
    }

    func testWorkbenchPaletteExpandsAroundItsTriggerAndClearsFirstCard() {
        let triggerSize = WorkbenchPaletteLayout.triggerSize
        let inset = WorkbenchPaletteLayout.contentInset
        let headerHeight = WorkbenchPaletteLayout.headerMinHeight
        XCTAssertLessThan(headerHeight, WorkbenchPaletteLayout.menuSize.height)

        for width: CGFloat in [872, 1200] {
            let header = CGRect(x: inset, y: inset, width: width, height: headerHeight)
            let menuWidth = WorkbenchPaletteLayout.menuSize.width
            let anchor = CGRect(x: header.maxX - menuWidth, y: header.midY - triggerSize / 2,
                                width: menuWidth, height: triggerSize)
            let menu = WorkbenchPaletteLayout.menuFrame(relativeTo: anchor)
            let firstCardTop = header.maxY + WorkbenchPaletteLayout.sectionSpacing
            XCTAssertGreaterThanOrEqual(menu.minY + 0.001, WorkbenchPaletteLayout.menuClearance)
            XCTAssertGreaterThanOrEqual(firstCardTop - menu.maxY + 0.001, WorkbenchPaletteLayout.menuClearance)
            XCTAssertGreaterThan(WorkbenchPaletteLayout.verticalLift, 0)
            XCTAssertEqual(menu.midY, anchor.midY - WorkbenchPaletteLayout.verticalLift, accuracy: 0.001)
            XCTAssertEqual(menu.midX, anchor.midX, accuracy: 0.001)
            XCTAssertEqual(menu.maxX, header.maxX, accuracy: 0.001)
            let center = WorkbenchPaletteLayout.position(of: .center, isExpanded: false)
            XCTAssertEqual(center, WorkbenchPaletteLayout.position(of: .center, isExpanded: true))
            for slot in WorkbenchPaletteLayout.Slot.allCases where slot != .center {
                let miniature = WorkbenchPaletteLayout.position(of: slot, isExpanded: false)
                let expanded = WorkbenchPaletteLayout.position(of: slot, isExpanded: true)
                XCTAssertLessThan(hypot(miniature.x - center.x, miniature.y - center.y),
                                  hypot(expanded.x - center.x, expanded.y - center.y))
            }
        }
    }

    func testWorkbenchThemeSwatchesMatchThePaletteAndFitToTheLeftOfYellow() {
        let slotThemes = WorkbenchPaletteLayout.Slot.allCases.map(\.theme)
        XCTAssertEqual(WorkbenchTheme.allCases.first, WorkbenchTheme.none)
        XCTAssertEqual(Array(WorkbenchTheme.allCases.dropFirst()), slotThemes)
        XCTAssertEqual(Set(slotThemes).count, 7)
        XCTAssertEqual(WorkbenchPaletteLayout.Slot.themePicker.theme, .creamYellow)
        let manual = WorkbenchPaletteLayout.Slot.manual
        XCTAssertEqual(manual.theme, .mintGreen)
        let manualOffset = manual.offset(pitch: WorkbenchPaletteLayout.tileWidth + WorkbenchPaletteLayout.menuGap)
        XCTAssertGreaterThan(manualOffset.width, 0)
        XCTAssertLessThan(manualOffset.height, 0)

        for width: CGFloat in [872, 1200] {
            let inset = WorkbenchPaletteLayout.contentInset
            let header = CGRect(x: inset, y: inset, width: width, height: WorkbenchPaletteLayout.headerMinHeight)
            let menuSize = WorkbenchPaletteLayout.menuSize
            let anchor = CGRect(x: header.maxX - menuSize.width, y: header.minY, width: menuSize.width, height: header.height)
            let menu = WorkbenchPaletteLayout.menuFrame(relativeTo: anchor)
            let row = WorkbenchPaletteLayout.themeRowFrame(relativeTo: menu)
            XCTAssertEqual(row.midY, menu.midY, accuracy: 0.001)
            XCTAssertEqual(menu.minX - row.maxX, WorkbenchPaletteLayout.themeRowGap, accuracy: 0.001)
            XCTAssertTrue(header.contains(row))
        }
    }

    @MainActor
    func testWorkbenchManualSearchCoversToolsAndMatchesChapterContent() {
        let chapters = WorkbenchManualChapter.matching(" \n ")
        XCTAssertEqual(chapters.map(\.id), [.start, .batch, .customs, .randomClock, .strongReminder, .appearance, .troubleshooting])
        XCTAssertTrue(chapters.allSatisfy { !$0.sections.isEmpty })
        XCTAssertEqual(WorkbenchManualChapter.matching("  pretty  原始不存在的词 ").count, 0)
        XCTAssertEqual(WorkbenchManualChapter.matching("  PRETTY  响应 ").map(\.id), [.batch])
        XCTAssertEqual(WorkbenchManualChapter.matching("iPhone 完全信任").map(\.id), [.customs])
        XCTAssertEqual(WorkbenchManualChapter.matching("持续响铃").map(\.id), [.strongReminder])
    }

    @MainActor
    func testWorkbenchManualReopensTheSameNativeWindow() throws {
        let window = try XCTUnwrap(WorkbenchManualWindow.show())
        defer { window.close() }
        XCTAssertEqual(window.title, "Kria 操作手册")
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(window.styleMask.contains(.resizable))
        XCTAssertTrue(WorkbenchManualWindow.show() === window)
        window.close()
        XCTAssertFalse(window.isVisible)
        XCTAssertTrue(WorkbenchManualWindow.show() === window)
        XCTAssertTrue(window.isVisible)
    }

    @MainActor
    func testWorkbenchThemeSwatchRowRendersEightSquaresAndMarksTheCurrentTheme() throws {
        let side = WorkbenchPaletteLayout.themeSwatchSide
        let spacing = WorkbenchPaletteLayout.themeSwatchSpacing
        let themes = WorkbenchTheme.allCases
        let hexSize = WorkbenchPaletteLayout.tileSize(isExpanded: true)
        for appearance in [ColorScheme.light, .dark] {
            let palette = try renderIcon(WorkbenchPalette(isExpanded: true, petToggleTitle: "收起桌宠", isPetEnabled: true,
                                                        onToggle: {}, onSelect: {})
                .environment(\.colorScheme, appearance))
            let defaultRow = try renderIcon(WorkbenchThemeSwatchRow(selection: .constant(.none))
                .environment(\.colorScheme, appearance))
            let selectedRow = try renderIcon(WorkbenchThemeSwatchRow(selection: .constant(.mintGreen))
                .environment(\.colorScheme, appearance))
            XCTAssertEqual(defaultRow.pixelsWide, Int((side * CGFloat(themes.count) + spacing * CGFloat(themes.count - 1)) * 2))
            XCTAssertEqual(defaultRow.pixelsHigh, Int(side * 2))
            XCTAssertGreaterThan(try XCTUnwrap(defaultRow.colorAt(x: 12, y: 12)).alphaComponent, 0.99)
            let center = Int(side)
            let background = try XCTUnwrap(defaultRow.colorAt(x: 12, y: center)?.usingColorSpace(.sRGB))
            for row in [defaultRow, selectedRow] {
                let slash = try XCTUnwrap(row.colorAt(x: center, y: center)?.usingColorSpace(.sRGB))
                XCTAssertGreaterThan(colorDistance(slash, background), 0.15,
                                     "The reset icon should be visible whether or not it is selected")
                XCTAssertLessThan(abs(slash.redComponent - slash.blueComponent), 0.09,
                                  "The reset icon should stay neutral")
            }
            for (index, theme) in themes.enumerated() where theme != .none {
                let x = Int((CGFloat(index) * (side + spacing) + side / 2) * 2)
                let y = defaultRow.pixelsHigh / 2
                let slot = try XCTUnwrap(WorkbenchPaletteLayout.Slot.allCases.first { $0.theme == theme })
                let hex = WorkbenchPaletteLayout.position(of: slot, isExpanded: true)
                // Compare the same relative positions, clear of the hexagons' glyphs.
                for fraction in [-0.30, 0.30] {
                    let sampleX = x + Int(side * 2 * fraction)
                    let sampleY = y + Int(side * 2 * fraction / 2)
                    let squareColor = try XCTUnwrap(defaultRow.colorAt(x: sampleX, y: sampleY)?.usingColorSpace(.sRGB))
                    let paletteColor = try XCTUnwrap(palette.colorAt(x: Int((hex.x + hexSize.width * fraction) * 2),
                                                                  y: Int((hex.y + hexSize.height * fraction / 2) * 2))?
                        .usingColorSpace(.sRGB))
                    XCTAssertLessThan(colorDistance(squareColor, paletteColor), 0.025, theme.title)
                }
                let tile = try XCTUnwrap(defaultRow.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                if theme == .mintGreen {
                    var markPixels = 0
                    for yy in (y - 10)...(y + 10) {
                        for xx in (x - 12)...(x + 12) {
                            let pixel = try XCTUnwrap(selectedRow.colorAt(x: xx, y: yy)?.usingColorSpace(.sRGB))
                            let unmarked = try XCTUnwrap(defaultRow.colorAt(x: xx, y: yy)?.usingColorSpace(.sRGB))
                            if colorDistance(pixel, unmarked) > 0.30 { markPixels += 1 }
                        }
                    }
                    XCTAssertGreaterThan(markPixels, 12, "选中的色块应显示勾选标记")
                } else {
                    let unselected = try XCTUnwrap(selectedRow.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    XCTAssertLessThan(colorDistance(tile, unselected), 0.015, theme.title)
                }
            }
        }
    }

    @MainActor
    func testWorkbenchPaletteHexagonHasFlatSidesAndRoundedVertices() {
        let size = WorkbenchPaletteLayout.hexagonSize(width: WorkbenchPaletteLayout.tileWidth)
        let path = WorkbenchPaletteHexagon().path(in: CGRect(origin: .zero, size: size))
        XCTAssertTrue(path.contains(CGPoint(x: 0.5, y: size.height * 0.4)))
        XCTAssertTrue(path.contains(CGPoint(x: size.width / 2, y: 1)))
        XCTAssertFalse(path.contains(CGPoint(x: size.width / 2, y: 0.1)))
        XCTAssertFalse(path.contains(CGPoint(x: size.width - 1, y: 1)))
    }

    @MainActor
    func testWorkbenchPaletteRendersAllSevenHexagonsWithoutABackplate() throws {
        let pitch = WorkbenchPaletteLayout.tileWidth + WorkbenchPaletteLayout.menuGap
        for appearance in [ColorScheme.light, .dark] {
            let bitmap = try renderIcon(WorkbenchPalette(isExpanded: true, petToggleTitle: "收起桌宠", isPetEnabled: true,
                                                        onToggle: {}, onSelect: {})
                .environment(\.colorScheme, appearance))
            let miniature = try renderIcon(WorkbenchPalette(isExpanded: false, petToggleTitle: "收起桌宠", isPetEnabled: true,
                                                           onToggle: {}, onSelect: {})
                .environment(\.colorScheme, appearance))
            var expandedColors: [NSColor] = []
            var miniatureColors: [NSColor] = []
            let slots = WorkbenchPaletteLayout.Slot.allCases
            for slot in slots {
                let offset = slot.offset(pitch: pitch)
                // Sample the same relative point in both sizes, away from the interactive glyphs.
                let x = bitmap.pixelsWide / 2 + Int(offset.width * 2) + 20
                let y = bitmap.pixelsHigh / 2 + Int(offset.height * 2) + 14
                let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                XCTAssertGreaterThan(color.alphaComponent, 0.95, "\(slot) should be filled")
                XCTAssertGreaterThan(min(color.redComponent, color.greenComponent, color.blueComponent), 0.50,
                                     "\(slot) should remain a light swatch")
                for other in expandedColors {
                    XCTAssertGreaterThan(colorDistance(color, other), 0.05, "\(slot) should have a distinct tint")
                }
                expandedColors.append(color)

                let small = WorkbenchPaletteLayout.position(of: slot, isExpanded: false)
                let miniatureColor = try XCTUnwrap(miniature.colorAt(x: Int(small.x * 2) + 4, y: Int(small.y * 2) + 3)?
                    .usingColorSpace(.sRGB))
                XCTAssertGreaterThan(miniatureColor.alphaComponent, 0.95, "\(slot) should be visible before opening")
                miniatureColors.append(miniatureColor)
            }
            for (index, color) in miniatureColors.enumerated() {
                // The smaller reflection rasterizes differently; the corresponding tint must still be the closest.
                let distances = expandedColors.map { colorDistance(color, $0) }
                XCTAssertLessThan(distances[index], 0.06)
                XCTAssertEqual(distances.firstIndex(of: try XCTUnwrap(distances.min())), index,
                               "\(slots[index]) should retain its tint when expanded")
            }
            XCTAssertLessThan(bitmap.colorAt(x: 2, y: 2)?.alphaComponent ?? 1, 0.05)
            XCTAssertLessThan(miniature.colorAt(x: miniature.pixelsWide / 2 - 36, y: miniature.pixelsHigh / 2 - 36)?
                .alphaComponent ?? 1, 0.05)
            let gapX = bitmap.pixelsWide / 2 + Int(pitch)
            XCTAssertLessThan(bitmap.colorAt(x: gapX, y: bitmap.pixelsHigh / 2)?.alphaComponent ?? 1, 0.50)
        }
    }

    @MainActor
    func testWorkbenchPaletteCenterUsesAnUnmarkedSwatchDistinctFromTheWorkbench() throws {
        for appearance in [ColorScheme.light, .dark] {
            let backdrop = WorkbenchSurface().frame(width: 240, height: 180)
            let background = try renderIcon(backdrop.environment(\.colorScheme, appearance))
            let bitmap = try renderIcon(backdrop.overlay {
                WorkbenchPalette(isExpanded: true, petToggleTitle: "收起桌宠", isPetEnabled: true,
                                 onToggle: {}, onSelect: {})
            }.environment(\.colorScheme, appearance))
            let x = bitmap.pixelsWide / 2
            let y = bitmap.pixelsHigh / 2
            let center = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            let base = try XCTUnwrap(background.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(colorDistance(center, base), 0.18)
            for dx in [-20, 20] {
                let neighbor = try XCTUnwrap(bitmap.colorAt(x: x + dx, y: y)?.usingColorSpace(.sRGB))
                XCTAssertLessThan(colorDistance(center, neighbor), 0.08,
                                  "The center should only show the swatch and its glass reflection")
            }
        }
    }

    @MainActor
    func testWorkbenchPaletteIdleGlowFadesOutsideTheHexagons() throws {
        let palette = WorkbenchPalette(isExpanded: true, petToggleTitle: "开启桌宠", isPetEnabled: false,
                                       onToggle: {}, onSelect: {})
        let bitmap = try renderIcon(palette.padding(12))
        let y = bitmap.pixelsHigh / 2
        let nearEdge = try XCTUnwrap(bitmap.colorAt(x: 22, y: y)).alphaComponent
        let fartherOut = try XCTUnwrap(bitmap.colorAt(x: 10, y: y)).alphaComponent
        XCTAssertGreaterThan(nearEdge, 0.02)
        XCTAssertLessThan(nearEdge, 0.40)
        XCTAssertLessThan(fartherOut, nearEdge)
    }

    @MainActor
    func testRandomClockCardStaysCompactInBothWorkbenchWidths() throws {
        let model = RandomClockViewModel()
        let reference = try renderIcon(BatchAccessFeatureView().frame(width: 872))
        for (width, showsDetailsOnRight) in [(872.0, false), (1200.0, true)] {
            let card = RandomClockCardView(randomClockViewModel: model, showsDetailsOnRight: showsDetailsOnRight)
            let bitmap = try renderIcon(card.frame(width: width))
            XCTAssertEqual(bitmap.pixelsWide, Int(width * 2))
            XCTAssertEqual(Double(bitmap.pixelsHigh), Double(reference.pixelsHigh), accuracy: 12)
        }
    }

    @MainActor
    func testWorkbenchGlassCardHasTopReflectionAndAnOpaqueAccessibilityFallback() throws {
        for appearance in [ColorScheme.light, .dark] {
            let shape = RoundedRectangle(cornerRadius: 18)
            // ImageRenderer flattens system materials to an opaque placeholder, so sample the reflection on its own.
            let reflection = try renderIcon(shape.fill(WorkbenchGlassSurface<RoundedRectangle>.reflection(in: appearance))
                .frame(width: 300, height: 120))
            let fallback = try renderIcon(WorkbenchGlassSurface(shape: shape, isOpaque: true)
                .frame(width: 300, height: 120).environment(\.colorScheme, appearance))
            let centerX = reflection.pixelsWide / 2
            let highlight = try XCTUnwrap(reflection.colorAt(x: centerX, y: 10))
            let lowerBody = try XCTUnwrap(reflection.colorAt(x: centerX, y: 210))
            XCTAssertGreaterThan(highlight.alphaComponent - lowerBody.alphaComponent, 0.05)
            XCTAssertLessThan(lowerBody.alphaComponent, 0.35)

            let solid = try XCTUnwrap(fallback.colorAt(x: centerX, y: 100)?.usingColorSpace(.sRGB))
            XCTAssertEqual(solid.alphaComponent, 1, accuracy: 0.005)
            XCTAssertLessThan(abs(solid.blueComponent - solid.redComponent), 0.08)
            if appearance == .light {
                XCTAssertGreaterThan(solid.redComponent, 0.90)
            } else {
                XCTAssertLessThan(solid.blueComponent, 0.35)
            }
        }
    }

    @MainActor
    func testWorkbenchActionChromeOnlyColorsTheEdgeOnHover() throws {
        let tones: [WorkbenchAccent] = [.batchAccess, .customs, .randomClock, .strongReminder]
        for appearance in [ColorScheme.light, .dark] {
            let neutral = try renderIcon(WorkbenchActionChrome(tone: .batchAccess)
                .frame(width: 56, height: 28).environment(\.colorScheme, appearance))
            for tone in tones {
                let chrome = WorkbenchActionChrome(tone: tone)
                let idle = try renderIcon(chrome.frame(width: 56, height: 28).environment(\.colorScheme, appearance))
                let hover = try renderIcon(WorkbenchActionChrome(tone: tone, isHighlighted: true)
                    .frame(width: 56, height: 28).environment(\.colorScheme, appearance))
                let edge = try XCTUnwrap(idle.colorAt(x: 56, y: 55)?.usingColorSpace(.sRGB))
                let baseline = try XCTUnwrap(neutral.colorAt(x: 56, y: 55)?.usingColorSpace(.sRGB))
                let highlighted = try XCTUnwrap(hover.colorAt(x: 56, y: 55)?.usingColorSpace(.sRGB))
                XCTAssertLessThan(colorDistance(edge, baseline), 0.01)
                XCTAssertLessThan(abs(edge.blueComponent - edge.redComponent), 0.02)
                XCTAssertGreaterThan(highlighted.alphaComponent - edge.alphaComponent, 0.3)
                let swatch = try renderIcon(tone.color(in: appearance).frame(width: 4, height: 4))
                let theme = try XCTUnwrap(swatch.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
                XCTAssertLessThan(colorDistance(highlighted, theme), 0.08)

                let idleBody = try XCTUnwrap(idle.colorAt(x: 56, y: 42))
                let hoverBody = try XCTUnwrap(hover.colorAt(x: 56, y: 42))
                XCTAssertLessThan(idleBody.alphaComponent, 0.14)
                XCTAssertEqual(hoverBody.alphaComponent, idleBody.alphaComponent, accuracy: 0.005)
            }
        }
    }

    @MainActor
    func testWorkbenchActionHoverGlowFadesOutsideTheCapsuleWithoutTintingItsInterior() throws {
        for appearance in [ColorScheme.light, .dark] {
            for tone in [WorkbenchAccent.batchAccess, .customs, .randomClock, .strongReminder] {
                let edgeOnly = try renderIcon(WorkbenchActionChrome(tone: tone, isHighlighted: true)
                    .frame(width: 56, height: 28).padding(10).environment(\.colorScheme, appearance))
                let hover = try renderIcon(WorkbenchActionChrome(tone: tone, isHighlighted: true, showsHoverGlow: true)
                    .frame(width: 56, height: 28).padding(10).environment(\.colorScheme, appearance))
                XCTAssertEqual(hover.pixelsWide, edgeOnly.pixelsWide)
                XCTAssertEqual(hover.pixelsHigh, edgeOnly.pixelsHigh)
                let x = hover.pixelsWide / 2
                let near = try XCTUnwrap(hover.colorAt(x: x, y: 17)?.usingColorSpace(.sRGB))
                let far = try XCTUnwrap(hover.colorAt(x: x, y: 5))
                XCTAssertLessThan(try XCTUnwrap(edgeOnly.colorAt(x: x, y: 17)).alphaComponent, 0.01)
                XCTAssertGreaterThan(near.alphaComponent, 0.025)
                XCTAssertLessThan(near.alphaComponent, 0.35)
                XCTAssertLessThan(far.alphaComponent, near.alphaComponent)
                let accent = try renderIcon(tone.color(in: appearance).frame(width: 4, height: 4))
                let theme = try XCTUnwrap(accent.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
                XCTAssertLessThan(colorDistance(near, theme), 0.11)
                for y in [24, 48] {
                    let neutral = try XCTUnwrap(edgeOnly.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    let glowing = try XCTUnwrap(hover.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    XCTAssertEqual(neutral.alphaComponent, glowing.alphaComponent, accuracy: 0.005)
                    XCTAssertLessThan(colorDistance(neutral, glowing), 0.01)
                }
            }
        }
    }

    @MainActor
    func testWorkbenchActionFocusRingRendersOutsideTheNeutralEdge() throws {
        for appearance in [ColorScheme.light, .dark] {
            var alphas: [CGFloat] = []
            for focused in [false, true] {
                let bitmap = try renderIcon(WorkbenchActionChrome(tone: .randomClock, isFocused: focused)
                    .frame(width: 56, height: 28).padding(6).environment(\.colorScheme, appearance))
                XCTAssertEqual(bitmap.pixelsWide, 136)
                XCTAssertEqual(bitmap.pixelsHigh, 80)
                alphas.append(try XCTUnwrap(bitmap.colorAt(x: 68, y: 7)).alphaComponent)
            }
            XCTAssertLessThan(alphas[0], 0.01)
            XCTAssertGreaterThan(alphas[1], 0.9)
        }
    }

    func testWorkbenchIconMetricsRestoreFullSizeReminderStyle() {
        XCTAssertEqual(WorkbenchIconMetrics.size, 44)
        XCTAssertEqual(WorkbenchIconMetrics.cornerRadius, 11)
        XCTAssertEqual(WorkbenchIconMetrics.symbolSize, 26)
        XCTAssertEqual(WorkbenchIconMetrics.shadowRadius, 5)
    }

    @MainActor
    func testReminderButtonTonesReuseIconPalette() {
        XCTAssertEqual(StrongReminderButtonTone.blue.color, StrongReminderStyle.blue)
        XCTAssertEqual(StrongReminderButtonTone.green.color, StrongReminderStyle.green)
        XCTAssertEqual(StrongReminderButtonTone.orange.color, StrongReminderStyle.orange)
    }

    @MainActor
    func testReminderButtonSizesRenderConsistentlyInBothAppearances() throws {
        for appearance in [ColorScheme.light, .dark] {
            for size in StrongReminderButtonSize.allCases {
                for tone in StrongReminderButtonTone.allCases {
                    let bitmap = try renderIcon(Button("保存") {}
                        .buttonStyle(StrongReminderButtonStyle(tone: tone, size: size))
                        .environment(\.colorScheme, appearance))
                    XCTAssertEqual(bitmap.pixelsHigh, Int(size.height * 2))
                    if size == .icon { XCTAssertEqual(bitmap.pixelsWide, Int(size.height * 2)) }
                    XCTAssertGreaterThan(bitmap.pixelsWide, 0)
                }
            }
        }
    }

    @MainActor
    func testReminderActionGroupsFitTheirNarrowestContainersWithoutCompressingLabels() throws {
        let groups: [(AnyView, CGFloat)] = [
            // 360pt sidebar minus row padding, completion/detail controls and gaps.
            (AnyView(HStack(spacing: 8) {
                Button {} label: { Label("2026/12/31", systemImage: "calendar").fixedSize() }
                    .buttonStyle(StrongReminderButtonStyle(size: .compact))
                Button {} label: { Label("23:59", systemImage: "clock.fill").fixedSize() }
                    .buttonStyle(StrongReminderButtonStyle(tone: .orange, size: .compact))
            }), 232),
            (AnyView(HStack(spacing: 8) {
                Button("今天") {}.buttonStyle(StrongReminderButtonStyle(size: .compact))
                Button("明天") {}.buttonStyle(StrongReminderButtonStyle(size: .compact))
                Button("1 小时后") {}.buttonStyle(StrongReminderButtonStyle(tone: .orange, size: .compact))
            }), 300),
            (AnyView(HStack(spacing: 8) {
                Button("移除提醒", role: .destructive) {}
                    .buttonStyle(StrongReminderButtonStyle(emphasis: .quiet, size: .compact))
                Button("取消") {}.buttonStyle(StrongReminderButtonStyle(tone: .neutral, size: .compact))
                Button {} label: { Label("保存", systemImage: "checkmark").fixedSize() }
                    .buttonStyle(StrongReminderButtonStyle(emphasis: .prominent, size: .compact))
            }), 300),
            (AnyView(HStack(spacing: 8) {
                Button {} label: { Label("稍后 5 分钟", systemImage: "clock.arrow.circlepath").fixedSize() }
                    .buttonStyle(StrongReminderButtonStyle(tone: .orange))
                Button {} label: { Label("完成", systemImage: "checkmark").fixedSize() }
                    .buttonStyle(StrongReminderButtonStyle(tone: .green, emphasis: .prominent))
            }), 392),
            (AnyView(HStack(spacing: 8) {
                Text("提醒详情").font(.headline)
                Button {} label: { Label("完成", systemImage: "checkmark").fixedSize() }
                    .buttonStyle(StrongReminderButtonStyle(tone: .green, emphasis: .prominent))
            }), 314),
            (AnyView(HStack(spacing: 8) {
                Text("关闭窗口 = 稍后 5 分钟").font(.caption)
                HStack(spacing: 5) {
                    Text("全部稍后提醒")
                    Image(systemName: "chevron.down").imageScale(.small)
                }.modifier(StrongReminderControlSurface(tone: .orange, size: .compact))
            }), 392)
        ]
        for appearance in [ColorScheme.light, .dark] {
            for (group, availableWidth) in groups {
                let bitmap = try renderIcon(group.fixedSize().environment(\.colorScheme, appearance))
                XCTAssertLessThanOrEqual(CGFloat(bitmap.pixelsWide) / 2, availableWidth,
                                         "完整文案应在实际容器内显示，不依赖压缩文字")
                XCTAssertLessThanOrEqual(bitmap.pixelsHigh, 64, "按钮组合应保持单行布局")
            }
        }
    }

    @MainActor
    func testReminderButtonSelectedAndDisabledSurfacesRemainDistinct() throws {
        for appearance in [ColorScheme.light, .dark] {
            for tone in [StrongReminderButtonTone.blue, .green, .orange] {
                let label = Image(systemName: "checkmark")
                let selected = label.modifier(StrongReminderControlSurface(tone: tone, size: .icon, isSelected: true))
                    .environment(\.colorScheme, appearance)
                let normal = try renderIcon(label.modifier(StrongReminderControlSurface(tone: tone, size: .icon))
                    .environment(\.colorScheme, appearance))
                let active = try renderIcon(selected)
                let disabled = try renderIcon(selected.environment(\.isEnabled, false))
                // Sample the surface, away from the glyph and rounded corner.
                let x = active.pixelsWide - 8
                let y = active.pixelsHigh / 2
                let normalColor = try XCTUnwrap(normal.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                let activeColor = try XCTUnwrap(active.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                let disabledColor = try XCTUnwrap(disabled.colorAt(x: x, y: y))
                XCTAssertGreaterThan(abs(activeColor.redComponent - normalColor.redComponent) +
                                     abs(activeColor.greenComponent - normalColor.greenComponent) +
                                     abs(activeColor.blueComponent - normalColor.blueComponent), 0.1)
                XCTAssertGreaterThan(activeColor.alphaComponent, 0.95)
                XCTAssertEqual(disabledColor.alphaComponent, activeColor.alphaComponent * 0.42, accuracy: 0.03)
            }
        }
    }

    @MainActor
    func testReminderIconRenderedBoundsMatchOtherComponentIcons() throws {
        for size: CGFloat in [44, 36] {
            let reminderBounds = try renderedIconBounds(StrongReminderIcon().frame(width: size, height: size))
            for icon in [AnyView(BatchAccessWorkbenchIcon()), AnyView(CustomsWorkbenchIcon()),
                         AnyView(RandomClockWorkbenchIcon())] {
                let otherBounds = try renderedIconBounds(icon.frame(width: size, height: size))
                XCTAssertEqual(reminderBounds.width, otherBounds.width, accuracy: 1)
                XCTAssertEqual(reminderBounds.height, otherBounds.height, accuracy: 1)
                XCTAssertEqual(reminderBounds.midX, otherBounds.midX, accuracy: 0.5)
                XCTAssertEqual(reminderBounds.midY, otherBounds.midY, accuracy: 0.5)
            }
            XCTAssertEqual(reminderBounds.width, size, accuracy: 1)
        }
    }

    @MainActor
    func testWorkbenchIconsKeepDistinctReadableSymbolsInBothAppearances() throws {
        let icons: [(AnyView, WorkbenchAccent)] = [
            (AnyView(BatchAccessWorkbenchIcon()), .batchAccess),
            (AnyView(CustomsWorkbenchIcon()), .customs),
            (AnyView(RandomClockWorkbenchIcon()), .randomClock)
        ]
        for appearance in [ColorScheme.light, .dark] {
            var accents: [NSColor] = []
            for (icon, tone) in icons {
                let bitmap = try renderIcon(icon.frame(width: 44, height: 44).environment(\.colorScheme, appearance))
                let tile = try XCTUnwrap(bitmap.colorAt(x: 44, y: 76)?.usingColorSpace(.sRGB))
                let swatch = try renderIcon(tone.color(in: appearance).frame(width: 4, height: 4))
                let expected = try XCTUnwrap(swatch.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
                let luminances = [relativeLuminance(tile), relativeLuminance(expected)].sorted()
                XCTAssertGreaterThan((luminances[1] + 0.05) / (luminances[0] + 0.05), 3, "\(tone)")
                XCTAssertTrue(accents.allSatisfy { colorDistance($0, expected) > 0.16 })
                accents.append(expected)

                var matchingPixels = 0
                for y in 12..<76 {
                    for x in 12..<76 {
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                        if colorDistance(color, expected) < 0.08 { matchingPixels += 1 }
                    }
                }
                XCTAssertGreaterThan(matchingPixels, 4, "\(tone) 的识别色必须可见")
            }
        }
    }

    @MainActor
    func testStrongReminderIconUsesGreenBlueAndOrangeInBothAppearances() throws {
        let tones: [StrongReminderButtonTone] = [.green, .blue, .orange]
        for appearance in [ColorScheme.light, .dark] {
            for size: CGFloat in [44, 36] {
                let bitmap = try renderIcon(StrongReminderIcon().frame(width: size, height: size)
                    .environment(\.colorScheme, appearance))
                let tile = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: 5)?.usingColorSpace(.sRGB))
                for (index, tone) in tones.enumerated() {
                    let swatch = try renderIcon((appearance == .dark ? tone.color : tone.ink).frame(width: 4, height: 4))
                    let expected = try XCTUnwrap(swatch.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
                    // Sample the middle of each colored line, clear of its rounded ends and leading symbol.
                    let x = Int(54 * size / 44)
                    let y = Int(CGFloat(24 + index * 20) * size / 44)
                    let actual = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    XCTAssertLessThan(colorDistance(actual, expected), 0.08, "\(tone), \(appearance), \(size)pt")
                    let luminances = [relativeLuminance(tile), relativeLuminance(actual)].sorted()
                    XCTAssertGreaterThan((luminances[1] + 0.05) / (luminances[0] + 0.05), 3)
                }
            }
        }
    }

    private func colorDistance(_ lhs: NSColor, _ rhs: NSColor) -> CGFloat {
        hypot(hypot(lhs.redComponent - rhs.redComponent, lhs.greenComponent - rhs.greenComponent),
              lhs.blueComponent - rhs.blueComponent)
    }

    private func relativeLuminance(_ color: NSColor) -> CGFloat {
        func linear(_ channel: CGFloat) -> CGFloat {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
            + 0.0722 * linear(color.blueComponent)
    }

    @MainActor
    private func renderIcon<Content: View>(_ view: Content) throws -> NSBitmapImageRep {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
    }

    @MainActor
    private func renderedIconBounds<Content: View>(_ view: Content) throws -> CGRect {
        let bitmap = try renderIcon(view)
        var minX = bitmap.pixelsWide
        var minY = bitmap.pixelsHigh
        var maxX = -1
        var maxY = -1
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }
        XCTAssertGreaterThanOrEqual(maxX, minX, "图标应包含可见内容")
        return CGRect(x: CGFloat(minX) / 2, y: CGFloat(minY) / 2,
                      width: CGFloat(maxX - minX + 1) / 2, height: CGFloat(maxY - minY + 1) / 2)
    }

    @MainActor
    func testDockedEditorIsBorderlessKeyboardEditableAndRestoresWorkbenchShadowOnClose() throws {
        _ = NSApplication.shared
        let (store, defaults, suite) = try makeStore(alertCoordinator: AlertSpy())
        let launcher = StrongReminderWindowLauncher(store: store)
        let parent = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 920, height: 720),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        parent.hasShadow = true
        defer {
            launcher.closeWindow()
            parent.close()
            store.stop()
            defaults.removePersistentDomain(forName: suite)
        }
        launcher.showWindow(attachedTo: parent)
        let editor = try XCTUnwrap(launcher.editorWindow)
        XCTAssertEqual(editor.styleMask, .borderless)
        XCTAssertFalse(editor.hasShadow)
        XCTAssertFalse(parent.hasShadow)
        XCTAssertTrue(editor.canBecomeKey, "无标题栏侧栏仍必须接受文本编辑")
        XCTAssertFalse(editor.canBecomeMain, "主窗口身份应保留在工作台")
        XCTAssertTrue(editor.parent === parent)
        XCTAssertTrue(editor.isVisible)
        XCTAssertEqual(editor.frame.height, parent.frame.height)
        XCTAssertEqual(editor.frame.minY, parent.frame.minY)
        let initialWidth = editor.frame.width
        parent.setFrame(NSRect(x: parent.frame.minX, y: parent.frame.minY + 10,
                               width: parent.frame.width, height: 740), display: true)
        XCTAssertEqual(editor.frame.height, parent.frame.height)
        XCTAssertEqual(editor.frame.minY, parent.frame.minY)
        XCTAssertEqual(editor.frame.width, initialWidth)
        editor.performClose(nil)
        XCTAssertNil(launcher.editorWindow)
        XCTAssertTrue(parent.hasShadow)
        XCTAssertTrue(parent.childWindows?.isEmpty != false)
        XCTAssertTrue(store.isRunning, "收起侧栏不得停止定时提醒")
        launcher.showWindow(attachedTo: parent)
        XCTAssertFalse(parent.hasShadow)
        parent.close()
        XCTAssertNil(launcher.editorWindow)
        XCTAssertTrue(parent.hasShadow)
    }

    @MainActor
    func testWorkbenchReminderToggleClosesEntireEditorAndTracksExternalClose() throws {
        _ = NSApplication.shared
        let (store, defaults, suite) = try makeStore(alertCoordinator: AlertSpy())
        let launcher = StrongReminderWindowLauncher(store: store)
        let parent = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 920, height: 720),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        parent.hasShadow = true
        defer {
            launcher.closeWindow()
            parent.close()
            store.stop()
            defaults.removePersistentDomain(forName: suite)
        }
        var stateChanges = 0
        let observation = launcher.objectWillChange.sink { stateChanges += 1 }
        defer { observation.cancel() }
        store.start()
        XCTAssertNil(launcher.editorWindow, "默认启用提醒不应自动打开编辑界面")
        XCTAssertEqual(launcher.buttonTitle(attachedTo: nil), "查看提醒")
        XCTAssertEqual(launcher.buttonTitle(attachedTo: parent), "查看提醒")
        launcher.toggleWindow(attachedTo: parent)
        let editor = try XCTUnwrap(launcher.editorWindow)
        XCTAssertTrue(editor.isVisible)
        XCTAssertEqual(launcher.buttonTitle(attachedTo: parent), "收起提醒")
        let id = store.add()
        launcher.detailsSession.select(try XCTUnwrap(store.item(id: id)))
        launcher.detailsSession.draft.title = "收起前保存详情"
        let changesBeforeCollapse = stateChanges
        launcher.toggleWindow(attachedTo: parent)
        XCTAssertNil(launcher.editorWindow, "工作台收起应关闭整个编辑窗口，而非只关闭详情")
        XCTAssertFalse(editor.isVisible)
        XCTAssertNil(launcher.detailsSession.selectedID)
        XCTAssertEqual(store.item(id: id)?.title, "收起前保存详情")
        XCTAssertEqual(launcher.buttonTitle(attachedTo: parent), "查看提醒")
        XCTAssertGreaterThan(stateChanges, changesBeforeCollapse, "外层入口应收到窗口关闭的状态更新")
        XCTAssertTrue(parent.hasShadow)
        XCTAssertTrue(store.isRunning)

        launcher.toggleWindow(attachedTo: parent)
        XCTAssertEqual(launcher.buttonTitle(attachedTo: parent), "收起提醒")
        try XCTUnwrap(launcher.editorWindow).performClose(nil)
        XCTAssertEqual(launcher.buttonTitle(attachedTo: parent), "查看提醒", "窗口自身关闭也应恢复使用按钮")
        launcher.toggleWindow(attachedTo: parent)
        parent.close()
        XCTAssertEqual(launcher.buttonTitle(attachedTo: parent), "查看提醒")
        XCTAssertNil(launcher.editorWindow)
        XCTAssertTrue(store.isRunning, "工作台关闭后提醒仍应运行")
    }

    @MainActor
    func testReminderToggleTracksTheWorkbenchWhenEditorMovesBetweenWindows() throws {
        _ = NSApplication.shared
        let (store, defaults, suite) = try makeStore(alertCoordinator: AlertSpy())
        let launcher = StrongReminderWindowLauncher(store: store)
        let first = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 920, height: 720),
                             styleMask: [.titled], backing: .buffered, defer: false)
        let second = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 920, height: 720),
                              styleMask: [.titled], backing: .buffered, defer: false)
        first.isReleasedWhenClosed = false
        second.isReleasedWhenClosed = false
        defer {
            launcher.closeWindow()
            first.close()
            second.close()
            store.stop()
            defaults.removePersistentDomain(forName: suite)
        }
        launcher.toggleWindow(attachedTo: first)
        let editor = try XCTUnwrap(launcher.editorWindow)
        XCTAssertEqual(launcher.buttonTitle(attachedTo: first), "收起提醒")
        XCTAssertEqual(launcher.buttonTitle(attachedTo: second), "查看提醒")
        launcher.toggleWindow(attachedTo: second)
        XCTAssertTrue(launcher.editorWindow === editor)
        XCTAssertTrue(editor.parent === second)
        XCTAssertEqual(launcher.buttonTitle(attachedTo: first), "查看提醒")
        XCTAssertEqual(launcher.buttonTitle(attachedTo: second), "收起提醒")
        first.close()
        XCTAssertTrue(launcher.editorWindow === editor, "原工作台关闭不能关闭已转移的编辑窗口")
        launcher.toggleWindow(attachedTo: second)
        XCTAssertEqual(launcher.buttonTitle(attachedTo: second), "查看提醒")
        XCTAssertNil(launcher.editorWindow)
        XCTAssertTrue(store.isRunning)
    }

    @MainActor
    func testDockedEditorCanStillCloseWhenStorageCannotBeRead() throws {
        _ = NSApplication.shared
        let (original, defaults, suite) = try makeStore(alertCoordinator: AlertSpy())
        defaults.set(Data("invalid json".utf8), forKey: "items")
        let store = StrongReminderStore(defaults: defaults, storageKey: "items", alertCoordinator: AlertSpy())
        let launcher = StrongReminderWindowLauncher(store: store)
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 720),
                              styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer {
            launcher.closeWindow()
            parent.close()
            original.stop()
            store.stop()
            defaults.removePersistentDomain(forName: suite)
        }
        XCTAssertNotNil(store.persistenceError)
        launcher.showWindow(attachedTo: parent)
        try XCTUnwrap(launcher.editorWindow).performClose(nil)
        XCTAssertNil(launcher.editorWindow)
        XCTAssertTrue(store.isRunning)
    }

    func testWorkBenchUsesInlineDetailsWhenAllPanesWouldNotFit() {
        let parent = NSRect(x: 50, y: 50, width: 920, height: 720)
        func inline(width: CGFloat, fullscreen: Bool = false) -> Bool {
            StrongReminderDetailsLayout.usesInlineDetails(parent: parent,
                in: NSRect(x: 0, y: 0, width: width, height: 900), editorWidth: 440, isFullScreen: fullscreen)
        }
        XCTAssertTrue(inline(width: 1366))
        XCTAssertTrue(inline(width: 1709))
        XCTAssertFalse(inline(width: 1710))
        XCTAssertTrue(inline(width: 1920, fullscreen: true))
    }

    func testRandomClockAcceptsOnlyOrderedWholeMinuteIntervals() throws {
        let interval = try XCTUnwrap(RandomClockInterval(minimum: " 15 ", maximum: "120"))
        XCTAssertEqual(interval.minimum, 15)
        XCTAssertEqual(interval.maximum, 120)
        XCTAssertNotNil(RandomClockInterval(minimum: "1", maximum: "1"))
        XCTAssertNil(RandomClockInterval(minimum: "10", maximum: "5"))
        XCTAssertNil(RandomClockInterval(minimum: "0", maximum: "1"))
        XCTAssertNil(RandomClockInterval(minimum: "1", maximum: "121"))
        XCTAssertNil(RandomClockInterval(minimum: "2.5", maximum: "5"))
        XCTAssertNil(RandomClockInterval(minimum: "", maximum: "5"))
    }

    func testDetailsLayoutKeepsAllPanesVisibleOrLeavesWorkbenchInPlace() {
        for screenWidth: CGFloat in [1024, 1366, 1512, 1920] {
            let screen = NSRect(x: -1512, y: 0, width: screenWidth, height: 945)
            let parent = NSRect(x: -1300, y: 50, width: 920, height: 720)
            let editorWidth = min(440, max(360, screenWidth - 920))
            let fitted = StrongReminderDetailsLayout.fittedParent(parent, in: screen, editorWidth: editorWidth)
            if StrongReminderDetailsLayout.usesInlineDetails(parent: parent, in: screen, editorWidth: editorWidth, isFullScreen: false) {
                XCTAssertEqual(fitted, parent, "不能并排时由同栏详情接管，不移动工作台")
                continue
            }
            let editor = StrongReminderDockLayout.childFrame(beside: fitted, width: editorWidth)
            let details = StrongReminderDetailsLayout.detailsFrame(beside: editor)
            XCTAssertEqual(details.minX, editor.maxX, "详情面板必须直接贴合列表，尖头不得占用额外间距")
            XCTAssertEqual(fitted.size, parent.size)
            XCTAssertGreaterThanOrEqual(editor.minX, screen.minX)
            XCTAssertLessThanOrEqual(details.maxX, screen.maxX)
            XCTAssertFalse(editor.intersects(details))
            XCTAssertFalse(fitted.intersects(editor))
            XCTAssertEqual(details.minY, editor.minY)
            XCTAssertEqual(details.height, editor.height)
        }
        XCTAssertEqual(StrongReminderDetailsLayout.pointerY(sourceY: 120, height: 720), 120)
        XCTAssertEqual(StrongReminderDetailsLayout.pointerY(sourceY: 580, height: 720), 580)
        XCTAssertEqual(StrongReminderDetailsLayout.pointerY(sourceY: -30, height: 720), 24)
        XCTAssertEqual(StrongReminderDetailsLayout.pointerY(sourceY: 800, height: 720), 696)
    }

    func testDetailsPointerTracksVisibleButtonsAndHidesOnlyWhenFullyScrolledOut() {
        let list = CGRect(x: 0, y: 100, width: 440, height: 500)
        func pointer(_ source: CGRect) -> CGFloat? {
            StrongReminderDetailsLayout.pointerY(source: source, visibleList: list, height: 720)
        }
        XCTAssertEqual(pointer(CGRect(x: 382, y: 160, width: 32, height: 32)), 176)
        XCTAssertEqual(pointer(CGRect(x: 382, y: 280, width: 32, height: 32)), 296)
        XCTAssertEqual(pointer(CGRect(x: 70, y: 200, width: 90, height: 24)), 212)
        XCTAssertEqual(pointer(CGRect(x: 170, y: 200, width: 90, height: 24)), 212)
        XCTAssertEqual(pointer(CGRect(x: 382, y: 80, width: 32, height: 32)), 109,
                       "来源按钮部分可见时，尖头应留在列表可视边缘")
        XCTAssertEqual(pointer(CGRect(x: 382, y: 590, width: 32, height: 32)), 591)
        XCTAssertNil(pointer(CGRect(x: 382, y: 50, width: 32, height: 32)))
        XCTAssertNil(pointer(CGRect(x: 382, y: 610, width: 32, height: 32)))
        XCTAssertNil(pointer(.zero))
    }

    @MainActor
    func testDetailsPointerRendersAsVisibleLeftFacingBlueTriangleInBothAppearances() throws {
        for appearance in [ColorScheme.light, .dark] {
            let bitmap = try renderIcon(StrongReminderSourcePointer().fill(StrongReminderStyle.blue)
                .frame(width: StrongReminderDetailsLayout.pointerWidth,
                       height: StrongReminderDetailsLayout.pointerHeight)
                .environment(\.colorScheme, appearance))
            XCTAssertEqual(bitmap.pixelsWide, 20)
            XCTAssertEqual(bitmap.pixelsHigh, 36)
            let tip = try XCTUnwrap(bitmap.colorAt(x: 2, y: 18)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(tip.alphaComponent, 0.95)
            XCTAssertGreaterThan(tip.blueComponent, tip.redComponent + 0.25)
            XCTAssertLessThan(bitmap.colorAt(x: 2, y: 2)?.alphaComponent ?? 1, 0.1)
            XCTAssertGreaterThan(bitmap.colorAt(x: 18, y: 18)?.alphaComponent ?? 0, 0.95)
        }
    }

    @MainActor
    func testDetailsPanelActuallyRendersSourcePointerAtSeamForEachEntry() throws {
        let (store, defaults, suite) = try makeStore(alertCoordinator: AlertSpy())
        defer { store.stop(); defaults.removePersistentDomain(forName: suite) }
        var items: [StrongReminderItem] = []
        for title in ["第一条提醒", "第二条提醒"] {
            let id = store.add()
            var item = try XCTUnwrap(store.item(id: id))
            item.title = title
            store.update(item)
            items.append(item)
        }
        let session = StrongReminderDetailsSession(store: store)
        let swatch = try renderIcon(StrongReminderStyle.blue.frame(width: 4, height: 4))
        let expected = try XCTUnwrap(swatch.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
        for appearance in [ColorScheme.light, .dark] {
            var infoY: [CGFloat] = []
            for item in items {
                for entry in [StrongReminderScheduleEntry?.none, .date, .time] {
                    session.select(item, entry: entry)
                    let bitmap = try renderIcon(StrongReminderEditorView(store: store, detailsSession: session)
                        .frame(width: session.editorWidth + StrongReminderDetailsLayout.width, height: 720)
                        .environment(\.colorScheme, appearance))
                    var matchingRows: [CGFloat] = []
                    let x = Int((session.editorWidth - StrongReminderDetailsLayout.pointerWidth / 2) * 2)
                    for y in 0..<bitmap.pixelsHigh {
                        let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                        if color.alphaComponent > 0.95 &&
                            abs(color.redComponent - expected.redComponent) < 0.04 &&
                            abs(color.greenComponent - expected.greenComponent) < 0.04 &&
                            abs(color.blueComponent - expected.blueComponent) < 0.04 {
                            matchingRows.append(CGFloat(y) / 2)
                        }
                    }
                    XCTAssertGreaterThan(matchingRows.count, 8, "详情展开后必须在接缝绘制来源尖头，入口：\(String(describing: entry))")
                    if entry == nil, !matchingRows.isEmpty {
                        infoY.append(matchingRows.reduce(0, +) / CGFloat(matchingRows.count))
                    }
                }
            }
            XCTAssertEqual(infoY.count, 2)
            if infoY.count == 2 {
                XCTAssertGreaterThan(abs(infoY[1] - infoY[0]), 50, "切换提醒项后尖头应跟随来源行")
            }
        }
    }

    @MainActor
    func testDetailsDraftWaitsForExplicitCloseAndPreservesConcurrentListEditsAndSnooze() throws {
        let (store, defaults, suite) = try makeStore(alertCoordinator: AlertSpy())
        defer { store.stop(); defaults.removePersistentDomain(forName: suite) }
        let id = try addScheduledItem(to: store, at: Date().addingTimeInterval(3600))
        let initial = try XCTUnwrap(store.item(id: id))
        let session = StrongReminderDetailsSession(store: store)
        session.select(initial)
        session.draft.title = "详情草稿标题"
        session.draft.notes = "详情备注"
        session.draft.date = initial.date.addingTimeInterval(600)
        XCTAssertEqual(store.item(id: id), initial, "草稿编辑不得提前触发调度")
        var latest = initial
        latest.title = "列表中较新的标题"
        latest.priority = .high
        store.update(latest)
        store.snooze(ids: [id])
        let snoozedUntil = store.item(id: id)?.snoozedUntil
        session.close()
        let saved = try XCTUnwrap(store.item(id: id))
        XCTAssertEqual(saved.title, latest.title)
        XCTAssertEqual(saved.notes, "详情备注")
        XCTAssertEqual(saved.priority, .high)
        XCTAssertEqual(saved.snoozedUntil, snoozedUntil)
        XCTAssertEqual(saved.date, Calendar.current.dateInterval(of: .minute, for: initial.date.addingTimeInterval(600))?.start)
        XCTAssertNil(session.selectedID)
    }

    @MainActor
    func testDetailsSaveDoesNotUndoCompletionAndDateEntryPreservesDateOnlySchedule() throws {
        let (store, defaults, suite) = try makeStore(alertCoordinator: AlertSpy())
        defer { store.stop(); defaults.removePersistentDomain(forName: suite) }
        let id = store.add()
        var item = try XCTUnwrap(store.item(id: id))
        item.title = "仅日期提醒"
        item.hasDate = true
        item.date = Date().addingTimeInterval(86400)
        store.update(item)
        let session = StrongReminderDetailsSession(store: store)
        session.select(item, entry: .date)
        XCTAssertFalse(session.draft.hasTime)
        session.draft.notes = "完成后仍保留备注"
        store.setCompleted(id: id, completed: true)
        session.close()
        XCTAssertTrue(store.item(id: id)?.isCompleted == true)
        XCTAssertFalse(store.item(id: id)?.hasTime == true)
        XCTAssertEqual(store.item(id: id)?.notes, "完成后仍保留备注")
        let second = store.add()
        let blank = try XCTUnwrap(store.item(id: second))
        session.select(blank, entry: .time)
        XCTAssertTrue(session.draft.hasDate)
        XCTAssertTrue(session.draft.hasTime)
        XCTAssertEqual(store.item(id: second), blank)
        session.close()
        XCTAssertTrue(store.item(id: second)?.hasTime == true)
    }

    @MainActor
    func testDockedDetailsRemainOpenAfterFocusChangeAndCloseBeforeEditor() async throws {
        _ = NSApplication.shared
        let (store, defaults, suite) = try makeStore(alertCoordinator: AlertSpy())
        let launcher = StrongReminderWindowLauncher(store: store)
        let parent = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 920, height: 720),
                              styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer {
            launcher.closeWindow(); parent.close(); store.stop()
            defaults.removePersistentDomain(forName: suite)
        }
        launcher.showWindow(attachedTo: parent)
        let editor = try XCTUnwrap(launcher.editorWindow)
        let previousParentX = parent.frame.minX
        let initialWidth = editor.frame.width
        let id = store.add()
        var item = try XCTUnwrap(store.item(id: id))
        item.title = "详情吸附测试"
        store.update(item)
        launcher.detailsSession.select(item)
        try await Task.sleep(for: .milliseconds(300))
        editor.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(editor.frame.height, parent.frame.height)
        XCTAssertEqual(editor.frame.minY, parent.frame.minY)
        if launcher.detailsSession.usesInlineDetails {
            XCTAssertEqual(editor.frame.width, initialWidth)
            XCTAssertEqual(parent.frame.minX, previousParentX, "小屏打开详情不应移动工作台")
        } else {
            XCTAssertEqual(editor.frame.width, initialWidth + StrongReminderDetailsLayout.width)
            XCTAssertEqual(editor.frame.minX, parent.frame.maxX)
        }
        parent.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(launcher.detailsSession.selectedID, id, "失去焦点不应关闭详情")
        XCTAssertTrue(editor.isVisible)
        launcher.detailsSession.draft.notes = "手动完成保存"
        editor.performClose(nil)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(launcher.detailsSession.selectedID)
        XCTAssertTrue(launcher.editorWindow === editor, "第一次关闭仅收起详情")
        XCTAssertEqual(store.item(id: id)?.notes, "手动完成保存")
        XCTAssertEqual(editor.frame.width, initialWidth)
        XCTAssertEqual(parent.frame.minX, previousParentX)
        editor.performClose(nil)
        XCTAssertNil(launcher.editorWindow)
    }

    @MainActor
    func testAlarmStaysVisibleThroughClockRollbackAndScheduleEditingUntilManualClose() throws {
        _ = NSApplication.shared
        let tone = ToneSpy()
        let coordinator = StrongReminderAlertCoordinator(tonePlayer: tone)
        let (store, defaults, suite) = try makeStore(alertCoordinator: coordinator)
        defer { store.stop(); defaults.removePersistentDomain(forName: suite) }
        let due = Date().addingTimeInterval(3600)
        let id = try addScheduledItem(to: store, at: due)
        store.checkDueItems(at: due)
        let window = try XCTUnwrap(coordinator.window)
        store.checkDueItems(at: due.addingTimeInterval(-7200))
        XCTAssertEqual(store.activeIDs, [id])
        XCTAssertTrue(window.isVisible)
        var item = try XCTUnwrap(store.item(id: id))
        item.date = due.addingTimeInterval(86400)
        item.title = "修改仍需手动关闭"
        store.update(item)
        for _ in 0..<3 { store.checkDueItems() }
        XCTAssertTrue(coordinator.window === window)
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(tone.isRinging)
        window.performClose(nil)
        XCTAssertNil(coordinator.window)
        XCTAssertFalse(tone.isRinging)
        XCTAssertTrue(store.activeIDs.isEmpty)
        XCTAssertNotNil(store.item(id: id)?.snoozedUntil)
    }

    @MainActor
    func testWorkbenchBackdropDoesNotShiftAcrossDockedWidthsOrFocusChanges() throws {
        for appearance in [ColorScheme.light, .dark] {
            let surface = WorkbenchSurface().environment(\.colorScheme, appearance)
            let wide = try renderIcon(surface.frame(width: 920, height: 160).environment(\.controlActiveState, .active))
            let narrow = try renderIcon(surface.frame(width: 360, height: 160).environment(\.controlActiveState, .inactive))
            let top = try XCTUnwrap(wide.colorAt(x: 100, y: 8)?.usingColorSpace(.sRGB))
            let bottom = try XCTUnwrap(wide.colorAt(x: 100, y: 310)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(relativeLuminance(top), relativeLuminance(bottom) + 0.012)
            for y in [8, 160, 310] {
                let left = try XCTUnwrap(wide.colorAt(x: wide.pixelsWide - 2, y: y)?.usingColorSpace(.sRGB))
                let right = try XCTUnwrap(narrow.colorAt(x: 1, y: y)?.usingColorSpace(.sRGB))
                XCTAssertEqual(left.alphaComponent, 1, accuracy: 0.005)
                XCTAssertLessThan(colorDistance(left, right), 0.01)
                XCTAssertLessThan(abs(left.blueComponent - left.redComponent), 0.08)
            }
        }
    }

    @MainActor
    func testReminderEditorAndDetailsUseTheSavedWorkbenchTheme() throws {
        let (store, defaults, suite) = try makeStore(alertCoordinator: AlertSpy())
        defer { store.stop(); defaults.removePersistentDomain(forName: suite) }
        let item = try XCTUnwrap(store.item(id: store.add()))
        let session = StrongReminderDetailsSession(store: store)
        session.select(item)
        let content = StrongReminderEditorView(store: store, detailsSession: session)
            .frame(height: 660)
            .defaultAppStorage(defaults)

        for appearance in [ColorScheme.light, .dark] {
            for inline in [false, true] {
                session.usesInlineDetails = inline
                let width = session.editorWidth + (inline ? 0 : StrongReminderDetailsLayout.width)
                let editor = content.frame(width: width).environment(\.colorScheme, appearance)
                defaults.set(WorkbenchTheme.none.rawValue, forKey: WorkbenchTheme.storageKey)
                let neutral = try renderIcon(editor)
                defaults.set(WorkbenchTheme.cherryPink.rawValue, forKey: WorkbenchTheme.storageKey)
                let themed = try renderIcon(editor)
                let sampleColumns = inline ? [themed.pixelsWide - 12] : [12, themed.pixelsWide - 12]
                for x in sampleColumns {
                    let y = themed.pixelsHigh / 2
                    let defaultColor = try XCTUnwrap(neutral.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    let themedColor = try XCTUnwrap(themed.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    XCTAssertGreaterThan(colorDistance(defaultColor, themedColor), 0.015)
                }
            }
        }
    }

    @MainActor
    func testWorkbenchThemesTintTheBackdropWithoutLosingLightOrDarkContrast() throws {
        for appearance in [ColorScheme.light, .dark] {
            let base = try renderIcon(WorkbenchSurface().frame(width: 180, height: 180).environment(\.colorScheme, appearance))
            let reset = try renderIcon(WorkbenchSurface(theme: .none).frame(width: 180, height: 180)
                .environment(\.colorScheme, appearance))
            let palette = try renderIcon(WorkbenchPalette(isExpanded: true, petToggleTitle: "收起桌宠", isPetEnabled: true,
                                                        onToggle: {}, onSelect: {})
                .environment(\.colorScheme, appearance))
            let x = base.pixelsWide / 2
            let sampleRows = [12, 180, 345]
            let defaultColors = try sampleRows.map { y in
                let neutral = try XCTUnwrap(base.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                let restored = try XCTUnwrap(reset.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                XCTAssertLessThan(colorDistance(neutral, restored), 0.005)
                return neutral
            }

            var renderedThemes: [NSColor] = []
            for theme in WorkbenchTheme.allCases where theme != .none {
                let themed = try renderIcon(WorkbenchSurface(theme: theme).frame(width: 180, height: 180)
                    .environment(\.colorScheme, appearance))
                let slot = try XCTUnwrap(WorkbenchPaletteLayout.Slot.allCases.first { $0.theme == theme })
                let hex = WorkbenchPaletteLayout.position(of: slot, isExpanded: true)
                let tint = try XCTUnwrap(palette.colorAt(x: Int(hex.x * 2) + 20, y: Int(hex.y * 2) + 14)?.usingColorSpace(.sRGB))
                for (index, y) in sampleRows.enumerated() {
                    let color = try XCTUnwrap(themed.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    let neutral = defaultColors[index]
                    XCTAssertEqual(color.alphaComponent, 1, accuracy: 0.005)
                    let strength = colorDistance(color, neutral) / colorDistance(neutral, tint)
                    // The dark header stays near neutral; the tint should become visible farther down.
                    let minimum = appearance == .light ? 0.10 : (index == 0 ? 0.01 : 0.045)
                    XCTAssertGreaterThan(strength, minimum, "\(theme.title), \(appearance), row \(y)")
                    XCTAssertLessThan(strength, appearance == .light ? 0.46 : 0.23, theme.title)
                    XCTAssertLessThan(colorDistance(color, tint), colorDistance(neutral, tint), theme.title)
                    let luminance = relativeLuminance(color)
                    let contrast = appearance == .light ? (luminance + 0.05) / 0.05 : 1.05 / (luminance + 0.05)
                    XCTAssertGreaterThan(contrast, 7, theme.title)
                    if index == 1 { renderedThemes.append(color) }
                }
            }
            for (index, color) in renderedThemes.enumerated() {
                for other in renderedThemes.dropFirst(index + 1) {
                    XCTAssertGreaterThan(colorDistance(color, other), 0.01)
                }
            }
        }
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(_ year: Int = 2026, _ month: Int = 11, _ day: Int = 26,
                      _ hour: Int = 10, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    @MainActor
    private final class AlertSpy: StrongReminderAlertPresenting {
        var presentations: [Set<UUID>] = []
        var latestActiveIDs: Set<UUID> = []
        func present(store: StrongReminderStore) { presentations.append(store.activeIDs) }
        func refresh(store: StrongReminderStore) { latestActiveIDs = store.activeIDs }
    }

    @MainActor
    private final class ToneSpy: ReminderTonePlaying {
        var isRinging = false
        func startRinging() { isRinging = true }
        func stopRinging() { isRinging = false }
    }

    @MainActor
    private func makeStore(alertCoordinator: any StrongReminderAlertPresenting) throws
        -> (store: StrongReminderStore, defaults: UserDefaults, suite: String) {
        let suite = "StrongReminderTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (StrongReminderStore(defaults: defaults, storageKey: "items", alertCoordinator: alertCoordinator),
                defaults, suite)
    }

    @MainActor
    private func addScheduledItem(to store: StrongReminderStore, at due: Date) throws -> UUID {
        let id = store.add()
        var item = try XCTUnwrap(store.item(id: id))
        item.title = "到点闹钟测试"
        item.hasDate = true
        item.hasTime = true
        item.date = due
        store.update(item)
        return id
    }

    @MainActor
    private func waitForAlarm(in store: StrongReminderStore, id: UUID) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !store.activeIDs.contains(id), Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(store.activeIDs.contains(id), "后台调度应自动触发，不需要手动调用到期检查")
    }

    @MainActor
    func testStartImmediatelyPresentsPersistedOverdueItemsWithoutEditor() throws {
        let spy = AlertSpy()
        let (store, defaults, suite) = try makeStore(alertCoordinator: spy)
        defer { store.stop(); defaults.removePersistentDomain(forName: suite) }
        let id = try addScheduledItem(to: store, at: Date().addingTimeInterval(-60))
        // Restore after persistence, as a new app process would do.
        let launched = StrongReminderStore(defaults: defaults, storageKey: "items", alertCoordinator: spy)
        defer { launched.stop() }
        XCTAssertFalse(launched.isRunning)
        launched.start()
        XCTAssertTrue(launched.isRunning)
        XCTAssertEqual(spy.presentations, [[id]])
        launched.start()
        XCTAssertEqual(spy.presentations.count, 1, "多窗口/页面启动不得重复弹出")
    }

    @MainActor
    func testRunningClockAutomaticallyPresentsFutureItemAndStopsAfterCompletion() async throws {
        let spy = AlertSpy()
        let (store, defaults, suite) = try makeStore(alertCoordinator: spy)
        defer { store.stop(); defaults.removePersistentDomain(forName: suite) }
        store.start()
        let id = try addScheduledItem(to: store, at: Date().addingTimeInterval(1.2))
        XCTAssertTrue(spy.presentations.isEmpty)
        try await waitForAlarm(in: store, id: id)
        XCTAssertEqual(spy.presentations, [[id]])
        store.setCompleted(id: id, completed: true)
        try await Task.sleep(for: .milliseconds(1100))
        XCTAssertTrue(store.activeIDs.isEmpty)
        XCTAssertTrue(spy.latestActiveIDs.isEmpty)
        XCTAssertEqual(spy.presentations.count, 1)
    }

    @MainActor
    func testAutomaticAlarmStillFiresAfterWorkbenchCollapsesEditor() async throws {
        _ = NSApplication.shared
        let tone = ToneSpy()
        let coordinator = StrongReminderAlertCoordinator(tonePlayer: tone)
        let (store, defaults, suite) = try makeStore(alertCoordinator: coordinator)
        let launcher = StrongReminderWindowLauncher(store: store)
        let parent = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 920, height: 720),
                              styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        defer {
            launcher.closeWindow()
            parent.close()
            store.stop()
            defaults.removePersistentDomain(forName: suite)
        }
        store.start()
        launcher.toggleWindow(attachedTo: parent)
        launcher.toggleWindow(attachedTo: parent)
        XCTAssertNil(launcher.editorWindow)
        XCTAssertTrue(store.isRunning)
        let id = try addScheduledItem(to: store, at: Date().addingTimeInterval(1.2))
        try await waitForAlarm(in: store, id: id)
        let alarm = try XCTUnwrap(coordinator.window)
        XCTAssertTrue(alarm.isVisible, "收起后到期应自动弹出独立的提醒窗口")
        XCTAssertTrue(tone.isRinging)
        XCTAssertNil(launcher.editorWindow, "到期提醒不应自动展开编辑界面")
        launcher.toggleWindow(attachedTo: parent)
        launcher.toggleWindow(attachedTo: parent)
        XCTAssertTrue(coordinator.window === alarm)
        XCTAssertTrue(alarm.isVisible, "收起编辑界面不得关闭已经触发的提醒")
        XCTAssertTrue(tone.isRinging)
        store.setCompleted(id: id, completed: true)
        XCTAssertNil(coordinator.window)
        XCTAssertFalse(tone.isRinging)
    }

    @MainActor
    func testSavingPastTimeWhileClockRunsPresentsImmediately() throws {
        let spy = AlertSpy()
        let (store, defaults, suite) = try makeStore(alertCoordinator: spy)
        defer { store.stop(); defaults.removePersistentDomain(forName: suite) }
        store.start()
        let id = try addScheduledItem(to: store, at: Date().addingTimeInterval(-1))
        XCTAssertEqual(spy.presentations, [[id]])
    }

    @MainActor
    func testStoppedClockDoesNotFireAndRestartCatchesUp() async throws {
        let spy = AlertSpy()
        let (store, defaults, suite) = try makeStore(alertCoordinator: spy)
        defer { store.stop(); defaults.removePersistentDomain(forName: suite) }
        let id = try addScheduledItem(to: store, at: Date().addingTimeInterval(0.3))
        store.start()
        store.stop()
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertFalse(store.isRunning)
        XCTAssertTrue(spy.presentations.isEmpty)
        store.start()
        XCTAssertEqual(spy.presentations, [[id]])
    }

    @MainActor
    func testRealAlarmWindowAppearsAutomaticallyAndCloseSnoozesThenRealerts() async throws {
        _ = NSApplication.shared
        let tone = ToneSpy()
        let coordinator = StrongReminderAlertCoordinator(tonePlayer: tone)
        let (store, defaults, suite) = try makeStore(alertCoordinator: coordinator)
        defer { store.stop(); defaults.removePersistentDomain(forName: suite) }
        store.start()
        let id = try addScheduledItem(to: store, at: Date().addingTimeInterval(1.2))
        XCTAssertNil(coordinator.window)
        try await waitForAlarm(in: store, id: id)
        let window = try XCTUnwrap(coordinator.window)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(window.level, .modalPanel)
        XCTAssertTrue(window.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertFalse(window.hidesOnDeactivate)
        XCTAssertTrue(tone.isRinging)
        try await Task.sleep(for: .milliseconds(1100))
        XCTAssertTrue(window.isVisible, "闹钟不得像随机闹钟一样自动超时关闭")
        XCTAssertTrue(tone.isRinging)
        window.performClose(nil)
        XCTAssertNil(coordinator.window)
        XCTAssertFalse(tone.isRinging)
        let snoozedUntil = try XCTUnwrap(store.item(id: id)?.snoozedUntil)
        XCTAssertGreaterThan(snoozedUntil, Date().addingTimeInterval(290))
        store.checkDueItems(at: snoozedUntil.addingTimeInterval(-1))
        XCTAssertNil(coordinator.window)
        store.checkDueItems(at: snoozedUntil)
        XCTAssertTrue(coordinator.window?.isVisible == true)
        XCTAssertTrue(tone.isRinging)
        store.setCompleted(id: id, completed: true)
        XCTAssertNil(coordinator.window)
        XCTAssertFalse(tone.isRinging)
    }

    @MainActor
    func testHiddenOrExternallyClosedAlarmIsRecoveredWithoutNewDueID() throws {
        _ = NSApplication.shared
        let tone = ToneSpy()
        let coordinator = StrongReminderAlertCoordinator(tonePlayer: tone)
        let (store, defaults, suite) = try makeStore(alertCoordinator: coordinator)
        defer { store.stop(); defaults.removePersistentDomain(forName: suite) }
        let id = try addScheduledItem(to: store, at: Date().addingTimeInterval(-1))
        store.start()
        let window = try XCTUnwrap(coordinator.window)
        window.orderOut(nil)
        store.checkDueItems()
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(coordinator.window === window)
        window.close()
        XCTAssertNil(coordinator.window)
        XCTAssertFalse(tone.isRinging)
        XCTAssertEqual(store.activeIDs, [id])
        store.checkDueItems()
        XCTAssertTrue(coordinator.window?.isVisible == true)
        XCTAssertFalse(coordinator.window === window)
        XCTAssertTrue(tone.isRinging)
    }

    @MainActor
    func testAlarmKeepsOtherDueItemsAndHonorsContinuousRingingSetting() throws {
        _ = NSApplication.shared
        let tone = ToneSpy()
        let coordinator = StrongReminderAlertCoordinator(tonePlayer: tone)
        let (store, defaults, suite) = try makeStore(alertCoordinator: coordinator)
        defer { store.stop(); defaults.removePersistentDomain(forName: suite) }
        let first = try addScheduledItem(to: store, at: Date().addingTimeInterval(-2))
        let second = try addScheduledItem(to: store, at: Date().addingTimeInterval(-1))
        store.start()
        XCTAssertEqual(store.activeIDs, [first, second])
        let window = try XCTUnwrap(coordinator.window)
        store.setCompleted(id: first, completed: true)
        XCTAssertTrue(coordinator.window === window)
        XCTAssertTrue(tone.isRinging)
        var item = try XCTUnwrap(store.item(id: second))
        item.strongAlert = false
        store.update(item)
        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(tone.isRinging)
        item.strongAlert = true
        store.update(item)
        XCTAssertTrue(tone.isRinging)
        store.delete(id: second)
        XCTAssertNil(coordinator.window)
        XCTAssertFalse(tone.isRinging)
    }

    func testShortcutSetsBothDateAndTimeAtMinutePrecision() {
        var item = StrongReminderItem()
        item.title = "下周开会"
        item.notes = "带上材料"
        item.priority = .high
        item.repetition = .weekly
        item.isFlagged = true
        item.snoozedUntil = date().addingTimeInterval(300)
        item.recurrenceAnchor = date()
        item.setReminderDateTime(date(2026, 12, 3, 18, 30).addingTimeInterval(47), calendar: calendar)
        XCTAssertTrue(item.hasDate)
        XCTAssertTrue(item.hasTime)
        XCTAssertEqual(item.dueDate(calendar: calendar), date(2026, 12, 3, 18, 30))
        XCTAssertEqual(item.title, "下周开会")
        XCTAssertEqual(item.notes, "带上材料")
        XCTAssertEqual(item.priority, .high)
        XCTAssertEqual(item.repetition, .weekly)
        XCTAssertTrue(item.isFlagged)
        XCTAssertTrue(item.strongAlert)
        XCTAssertNil(item.snoozedUntil)
        XCTAssertNil(item.recurrenceAnchor)
    }

    func testRemovingShortcutScheduleKeepsContentButCancelsReminder() {
        var item = StrongReminderItem()
        item.title = "保留事项"
        item.notes = "保留备注"
        item.setReminderDateTime(date(), calendar: calendar)
        item.repetition = .daily
        item.snoozedUntil = date().addingTimeInterval(300)
        item.clearReminderDateTime()
        XCTAssertFalse(item.hasDate)
        XCTAssertFalse(item.hasTime)
        XCTAssertEqual(item.repetition, .never)
        XCTAssertNil(item.snoozedUntil)
        XCTAssertNil(item.dueDate(calendar: calendar))
        XCTAssertEqual(item.title, "保留事项")
        XCTAssertEqual(item.notes, "保留备注")
        XCTAssertFalse(item.isDue(at: date(2026, 12, 31), calendar: calendar))
    }

    @MainActor
    func testSavedShortcutPresentsAtExactTimeOnlyOnceAndRealertsAfterSnooze() throws {
        let suite = "StrongReminderTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let spy = AlertSpy()
        let store = StrongReminderStore(defaults: defaults, storageKey: "items", alertCoordinator: spy)
        let id = store.add()
        var item = try XCTUnwrap(store.item(id: id))
        item.title = "定时弹窗"
        item.setReminderDateTime(date(2026, 12, 3, 18, 30), calendar: calendar)
        store.update(item)
        let restored = StrongReminderStore(defaults: defaults, storageKey: "items", alertCoordinator: spy)
        let fire = date(2026, 12, 3, 18, 30)
        restored.checkDueItems(at: fire.addingTimeInterval(-1))
        XCTAssertTrue(spy.presentations.isEmpty)
        restored.checkDueItems(at: fire)
        XCTAssertEqual(spy.presentations, [[id]])
        XCTAssertEqual(restored.activeIDs, [id])
        restored.checkDueItems(at: fire.addingTimeInterval(1))
        XCTAssertEqual(spy.presentations.count, 1)
        restored.snooze(ids: [id], now: fire)
        XCTAssertTrue(spy.latestActiveIDs.isEmpty)
        restored.checkDueItems(at: fire.addingTimeInterval(299))
        XCTAssertEqual(spy.presentations.count, 1)
        restored.checkDueItems(at: fire.addingTimeInterval(300))
        XCTAssertEqual(spy.presentations.count, 2)
        restored.setCompleted(id: id, completed: true, now: fire.addingTimeInterval(300))
        XCTAssertTrue(spy.latestActiveIDs.isEmpty)
        restored.checkDueItems(at: fire.addingTimeInterval(3600))
        XCTAssertEqual(spy.presentations.count, 2)
    }

    @MainActor
    func testRemovingOrReschedulingShortcutDoesNotTriggerOldTime() throws {
        let suite = "StrongReminderTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let spy = AlertSpy()
        let store = StrongReminderStore(defaults: defaults, storageKey: "items", alertCoordinator: spy)
        let id = store.add()
        var item = try XCTUnwrap(store.item(id: id))
        item.title = "调整时间"
        item.setReminderDateTime(date(2026, 12, 3, 10), calendar: calendar)
        store.update(item)
        item.setReminderDateTime(date(2026, 12, 3, 18), calendar: calendar)
        store.update(item)
        store.checkDueItems(at: date(2026, 12, 3, 10))
        XCTAssertTrue(spy.presentations.isEmpty)
        item.clearReminderDateTime()
        store.update(item)
        store.checkDueItems(at: date(2026, 12, 3, 18))
        XCTAssertTrue(spy.presentations.isEmpty)
    }

    func testDateOnlyRemindsAtNine() {
        var item = StrongReminderItem()
        item.title = "晨间计划"
        item.hasDate = true
        item.date = date()
        XCTAssertEqual(item.dueDate(calendar: calendar), date(2026, 11, 26, 9))
        XCTAssertFalse(item.isDue(at: date(2026, 11, 26, 8), calendar: calendar))
        XCTAssertTrue(item.isDue(at: date(), calendar: calendar))
    }

    func testUnscheduledBlankAndCompletedItemsDoNotAlert() {
        var item = StrongReminderItem()
        item.title = "提醒"
        item.date = date()
        XCTAssertFalse(item.isDue(at: date(), calendar: calendar))
        item.hasDate = true
        item.hasTime = true
        item.title = " \n "
        XCTAssertFalse(item.isDue(at: date(), calendar: calendar))
        item.title = "提醒"
        item.isCompleted = true
        XCTAssertNil(item.dueDate(calendar: calendar))
    }

    func testExplicitTimeAndSnoozeTakePrecedence() {
        var item = StrongReminderItem()
        item.title = "开会"
        item.hasDate = true
        item.hasTime = true
        item.date = date()
        XCTAssertEqual(item.dueDate(calendar: calendar), date())
        item.snoozedUntil = date(2026, 11, 26, 10, 5)
        XCTAssertFalse(item.isDue(at: date(), calendar: calendar))
        XCTAssertTrue(item.isDue(at: date(2026, 11, 26, 10, 5), calendar: calendar))
    }

    func testRepeatSkipsMissedOccurrences() {
        XCTAssertEqual(StrongReminderRepeat.daily.nextDate(after: date(2026, 11, 20), now: date(), calendar: calendar),
                       date(2026, 11, 27))
        XCTAssertEqual(StrongReminderRepeat.weekly.nextDate(after: date(2026, 11, 19), now: date(), calendar: calendar),
                       date(2026, 12, 3))
        XCTAssertNil(StrongReminderRepeat.never.nextDate(after: date(), now: date(), calendar: calendar))
    }

    func testRepeatMonthEndAndLeapYear() {
        XCTAssertEqual(StrongReminderRepeat.monthly.nextDate(after: date(2026, 1, 31), now: date(2026, 2, 28), calendar: calendar),
                       date(2026, 3, 31))
        XCTAssertEqual(StrongReminderRepeat.yearly.nextDate(after: date(2024, 2, 29), now: date(2025, 2, 28), calendar: calendar),
                       date(2026, 2, 28))
    }

    func testDateOnlyRepeatDoesNotImmediatelyAlertAfterOverdueCompletion() throws {
        var item = StrongReminderItem()
        item.title = "每日计划"
        item.hasDate = true
        item.date = date(2026, 11, 25, 17)
        item.repetition = .daily
        let next = try XCTUnwrap(item.nextOccurrence(after: date(), calendar: calendar))
        XCTAssertEqual(next.dueDate(calendar: calendar), date(2026, 11, 27, 9))
        XCTAssertFalse(next.isDue(at: date(), calendar: calendar))
    }

    func testConsecutiveOccurrencesPreserveMonthEndAnchor() throws {
        var item = StrongReminderItem()
        item.hasDate = true
        item.hasTime = true
        item.date = date(2026, 1, 31)
        item.repetition = .monthly
        let february = try XCTUnwrap(item.nextOccurrence(after: item.date, calendar: calendar))
        XCTAssertEqual(february.date, date(2026, 2, 28))
        let march = try XCTUnwrap(february.nextOccurrence(after: february.date, calendar: calendar))
        XCTAssertEqual(march.date, date(2026, 3, 31))
        item.date = date(2024, 2, 29)
        item.repetition = .yearly
        var yearly = item
        for year in 2025...2028 {
            yearly = try XCTUnwrap(yearly.nextOccurrence(after: yearly.date, calendar: calendar))
            XCTAssertEqual(yearly.date, date(year, 2, year == 2028 ? 29 : 28))
        }
    }

    func testNextOccurrenceResetsTransientState() throws {
        var item = StrongReminderItem()
        item.title = "每周复盘"
        item.notes = "保留备注"
        item.hasDate = true
        item.hasTime = true
        item.date = date()
        item.repetition = .weekly
        item.isFlagged = true
        item.priority = .high
        item.isCompleted = true
        item.snoozedUntil = date(2026, 11, 26, 10, 5)
        let next = try XCTUnwrap(item.nextOccurrence(after: date(), calendar: calendar))
        XCTAssertNotEqual(next.id, item.id)
        XCTAssertEqual(next.date, date(2026, 12, 3))
        XCTAssertEqual(next.notes, item.notes)
        XCTAssertEqual(next.priority, .high)
        XCTAssertTrue(next.isFlagged)
        XCTAssertFalse(next.isCompleted)
        XCTAssertNil(next.snoozedUntil)
    }

    @MainActor
    func testPersistenceCompletionSnoozeAndDelete() throws {
        let suite = "StrongReminderTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = StrongReminderStore(defaults: defaults, storageKey: "items")
        let id = store.add()
        var item = try XCTUnwrap(store.item(id: id))
        item.title = "测试提醒"
        item.notes = "本地保存"
        item.hasDate = true
        item.hasTime = true
        item.date = date()
        store.update(item)
        let restored = StrongReminderStore(defaults: defaults, storageKey: "items")
        XCTAssertEqual(restored.item(id: id), item)
        XCTAssertEqual(restored.dueItems(at: date()).map(\.id), [id])
        restored.snooze(ids: [id], minutes: 5, now: date())
        XCTAssertTrue(restored.dueItems(at: date()).isEmpty)
        XCTAssertEqual(restored.dueItems(at: date(2026, 11, 26, 10, 5)).map(\.id), [id])
        restored.setCompleted(id: id, completed: true, now: date())
        XCTAssertEqual(restored.pendingCount, 0)
        XCTAssertTrue(restored.dueItems(at: date()).isEmpty)
        restored.setCompleted(id: id, completed: false, now: date())
        XCTAssertEqual(restored.pendingCount, 1)
        restored.delete(id: id)
        XCTAssertTrue(StrongReminderStore(defaults: defaults, storageKey: "items").items.isEmpty)
    }

    @MainActor
    func testRecurringCompletionIsIdempotent() throws {
        let suite = "StrongReminderTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = StrongReminderStore(defaults: defaults, storageKey: "items")
        let id = store.add()
        var item = try XCTUnwrap(store.item(id: id))
        item.title = "每日提醒"
        item.hasDate = true
        item.hasTime = true
        item.date = date()
        item.repetition = .daily
        store.update(item)
        store.setCompleted(id: id, completed: true, now: date())
        store.setCompleted(id: id, completed: true, now: date())
        XCTAssertEqual(store.items.count, 2)
        XCTAssertEqual(store.pendingCount, 1)
        XCTAssertTrue(store.item(id: id)?.isCompleted == true)
        let next = try XCTUnwrap(store.items.first { $0.id != id })
        XCTAssertGreaterThan(next.date, date())
        store.setCompleted(id: id, completed: false, now: date())
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(store.item(id: id)?.repetition, .daily)
        store.setCompleted(id: id, completed: true, now: date())
        XCTAssertEqual(store.items.count, 2)
        XCTAssertEqual(store.pendingCount, 1)
    }

    @MainActor
    func testUndoCompletionPreservesEditedSuccessorWithoutDuplicatingIt() throws {
        let suite = "StrongReminderTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = StrongReminderStore(defaults: defaults, storageKey: "items")
        let id = store.add()
        var item = try XCTUnwrap(store.item(id: id))
        item.title = "每日计划"
        item.hasDate = true
        item.hasTime = true
        item.date = date()
        item.repetition = .daily
        store.update(item)
        store.setCompleted(id: id, completed: true, now: date())
        var successor = try XCTUnwrap(store.items.first { $0.id != id })
        successor.notes = "为下一次单独写的备注"
        store.update(successor)
        store.setCompleted(id: id, completed: false, now: date())
        XCTAssertEqual(store.items.count, 2)
        XCTAssertEqual(store.item(id: successor.id)?.notes, successor.notes)
        store.setCompleted(id: id, completed: true, now: date())
        XCTAssertEqual(store.items.count, 2)
    }

    @MainActor
    func testCorruptStorageIsNotOverwritten() throws {
        let suite = "StrongReminderTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let corrupt = Data("invalid json".utf8)
        defaults.set(corrupt, forKey: "items")
        let store = StrongReminderStore(defaults: defaults, storageKey: "items")
        XCTAssertNotNil(store.persistenceError)
        store.add()
        XCTAssertEqual(defaults.data(forKey: "items"), corrupt)
    }

    func testDockedWindowMatchesParentHeightAndRightEdge() {
        for height: CGFloat in [720, 900, 1100] {
            let parent = NSRect(x: -1400, y: 50, width: 920, height: height)
            let child = StrongReminderDockLayout.childFrame(beside: parent)
            XCTAssertEqual(child.minX, parent.maxX)
            XCTAssertEqual(child.minY, parent.minY)
            XCTAssertEqual(child.maxY, parent.maxY)
            XCTAssertEqual(child.width, 440)
        }
    }

    func testDockLayoutKeepsEditorVisibleAfterParentExpandsOrScreenShrinks() {
        let screen = NSRect(x: -1512, y: 0, width: 1512, height: 945)
        let parent = NSRect(x: -1512, y: 50, width: 1512, height: 720)
        let fitted = StrongReminderDockLayout.fittedParent(parent, in: screen, childWidth: 440)
        XCTAssertGreaterThanOrEqual(fitted.width, 920)
        XCTAssertEqual(fitted.height, parent.height)
        XCTAssertEqual(StrongReminderDockLayout.childFrame(beside: fitted).maxX, screen.maxX)
        let small = NSRect(x: 0, y: 0, width: 1024, height: 768)
        let fallback = StrongReminderDockLayout.visibleChildFrame(beside: parent, in: small, width: 360)
        XCTAssertGreaterThanOrEqual(fallback.minX, small.minX)
        XCTAssertLessThanOrEqual(fallback.maxX, small.maxX)
        XCTAssertEqual(fallback.height, parent.height)
    }

    func testDockLayoutFitsPairWithoutResizingParent() {
        let screen = NSRect(x: 0, y: 0, width: 1512, height: 945)
        let parent = NSRect(x: 296, y: 50, width: 920, height: 720)
        let fitted = StrongReminderDockLayout.fittedParent(parent, in: screen, childWidth: 440)
        XCTAssertEqual(fitted.size, parent.size)
        XCTAssertEqual(fitted.minY, parent.minY)
        XCTAssertEqual(StrongReminderDockLayout.childFrame(beside: fitted).maxX, screen.maxX)
        XCTAssertEqual(StrongReminderDockLayout.fittedParent(parent, in: screen, childWidth: 900), parent)
    }
}
