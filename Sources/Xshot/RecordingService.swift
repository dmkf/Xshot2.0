import AppKit
import AVFoundation
import CoreImage
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

final class RecordingSink: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.xshot.recording.samples")
    let writer: AVAssetWriter
    let videoInput: AVAssetWriterInput
    let audioInput: AVAssetWriterInput?
    var firstTimestamp: CMTime?
    private var ending = false

    init(url: URL, width: Int, height: Int, capturesAudio: Bool) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(2_000_000, width * height * 5)
            ]
        ])
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else { throw XshotError.message("无法创建视频编码器。") }
        writer.add(videoInput)
        if capturesAudio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000
            ])
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw XshotError.message("无法创建音频编码器。") }
            writer.add(input)
            audioInput = input
        } else {
            audioInput = nil
        }
        super.init()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !ending, sampleBuffer.isValid else { return }
        switch type {
        case .screen:
            guard CMSampleBufferGetImageBuffer(sampleBuffer) != nil else { return }
            if firstTimestamp == nil {
                let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                guard timestamp.isValid, writer.startWriting() else { return }
                firstTimestamp = timestamp
                writer.startSession(atSourceTime: timestamp)
            }
            if writer.status == .writing, videoInput.isReadyForMoreMediaData {
                videoInput.append(sampleBuffer)
            }
        case .audio:
            guard let firstTimestamp, let audioInput, writer.status == .writing,
                  CMSampleBufferGetPresentationTimeStamp(sampleBuffer) >= firstTimestamp,
                  audioInput.isReadyForMoreMediaData else { return }
            audioInput.append(sampleBuffer)
        default:
            break
        }
    }

    func finish() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                self.ending = true
                guard self.firstTimestamp != nil else {
                    self.writer.cancelWriting()
                    continuation.resume(throwing: XshotError.message("录制没有获得视频帧，请检查屏幕权限后重试。"))
                    return
                }
                guard self.writer.status == .writing else {
                    continuation.resume(throwing: self.writer.error ?? XshotError.message("视频编码失败。"))
                    return
                }
                self.videoInput.markAsFinished()
                self.audioInput?.markAsFinished()
                self.writer.finishWriting {
                    if self.writer.status == .completed {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: self.writer.error ?? XshotError.message("视频文件写入失败。"))
                    }
                }
            }
        }
    }

    func cancel() {
        queue.async {
            self.ending = true
            self.writer.cancelWriting()
        }
    }
}

@MainActor
final class RecordingService: NSObject, SCStreamDelegate {
    private var stream: SCStream?
    private var sink: RecordingSink?
    private var temporaryURL: URL?
    private var stopping = false
    var onUnexpectedStop: ((Error) -> Void)?

    func start(region: RecordingRegion, capturesAudio: Bool) async throws {
        guard stream == nil else { throw XshotError.message("录制已经开始。") }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == region.displayID }) else {
            throw XshotError.message("选中的显示器不可用，请重新选择录制区域。")
        }
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = region.rect
        configuration.width = max(2, Int(region.rect.width * region.scale) / 2 * 2)
        configuration.height = max(2, Int(region.rect.height * region.scale) / 2 * 2)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.queueDepth = 5
        configuration.showsCursor = true
        configuration.capturesAudio = capturesAudio
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Xshot-\(UUID().uuidString).mp4")
        let sink = try RecordingSink(url: url, width: configuration.width, height: configuration.height, capturesAudio: capturesAudio)
        let ownApplications = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: ownApplications, exceptingWindows: [])
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: sink.queue)
            if capturesAudio { try stream.addStreamOutput(sink, type: .audio, sampleHandlerQueue: sink.queue) }
            self.stream = stream
            self.sink = sink
            temporaryURL = url
            stopping = false
            try await stream.startCapture()
        } catch {
            self.stream = nil
            self.sink = nil
            temporaryURL = nil
            sink.cancel()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func stop(format: OutputFormat) async throws -> URL {
        guard let stream, let sink, let temporaryURL else { throw XshotError.message("没有正在进行的录制。") }
        stopping = true
        do {
            try await stream.stopCapture()
            try await sink.finish()
        } catch {
            self.stream = nil
            self.sink = nil
            self.temporaryURL = nil
            if FileManager.default.fileExists(atPath: temporaryURL.path) {
                throw XshotError.message("\(error.localizedDescription)\n临时文件保留在：\(temporaryURL.path)")
            }
            throw error
        }
        self.stream = nil
        self.sink = nil
        self.temporaryURL = nil
        if format == .mp4 { return temporaryURL }
        do {
            let gifURL = try await GIFExporter.export(videoURL: temporaryURL)
            try? FileManager.default.removeItem(at: temporaryURL)
            return gifURL
        } catch {
            throw XshotError.message("GIF 导出失败：\(error.localizedDescription)\n原始录制保留在：\(temporaryURL.path)")
        }
    }

    func cancel() {
        stopping = true
        stream?.stopCapture(completionHandler: { _ in })
        sink?.cancel()
        stream = nil
        sink = nil
        temporaryURL = nil
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor [weak self] in
            guard let self, !self.stopping else { return }
            self.stopping = true
            self.sink?.cancel()
            self.stream = nil
            self.sink = nil
            let path = self.temporaryURL?.path
            self.temporaryURL = nil
            let detail = path.map { "\n临时文件保留在：\($0)" } ?? ""
            self.onUnexpectedStop?(XshotError.message("录制意外停止：\(error.localizedDescription)\(detail)"))
        }
    }
}

enum GIFExporter {
    static func export(videoURL: URL) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: videoURL)
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite, duration > 0 else { throw XshotError.message("无法读取录制时长。") }
            guard duration <= 60 else { throw XshotError.message("GIF 当前最多支持 60 秒，请缩短录制时间或使用 MP4。") }
            let framesPerSecond = 10.0
            let frameCount = max(1, Int(ceil(duration * framesPerSecond)))
            let destinationURL = FileManager.default.temporaryDirectory.appendingPathComponent("Xshot-\(UUID().uuidString).gif")
            guard let destination = CGImageDestinationCreateWithURL(destinationURL as CFURL, UTType.gif.identifier as CFString, frameCount, nil) else {
                throw XshotError.message("无法创建 GIF 文件。")
            }
            CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1280, height: 1280)
            let properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / framesPerSecond]] as CFDictionary
            do {
                for index in 0..<frameCount {
                    let time = CMTime(seconds: Double(index) / framesPerSecond, preferredTimescale: 600)
                    let (image, _) = try await generator.image(at: time)
                    CGImageDestinationAddImage(destination, image, properties)
                }
                guard CGImageDestinationFinalize(destination) else { throw XshotError.message("GIF 文件写入失败。") }
                return destinationURL
            } catch {
                try? FileManager.default.removeItem(at: destinationURL)
                throw error
            }
        }.value
    }
}
