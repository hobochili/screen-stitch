import AVFoundation
import ScreenCaptureKit

// Writes a recording's frames and microphone audio to a .mov. ScreenCaptureKit's own SCRecordingOutput ends its file
// whenever the stream's configuration changes, which recentering a resized window needs. Used only on the frames queue.
final class ClipWriter {
    // A busy hardware encoder fails a writer within its first ten or so frames. A writer that fails later isn't
    // replaced, since too much of the clip would be lost.
    private static let restartableFrames = 30

    private let url: URL
    private let width: Int
    private let height: Int
    private let microphone: Bool
    private let newWriter: (URL) throws -> AVAssetWriter
    private var writer: AVAssetWriter
    private var video: AVAssetWriterInput
    private var audio: AVAssetWriterInput?
    private var start: CMTime?
    private var lastFrame: CMSampleBuffer?
    private var frames = 0
    private var software = false

    init(url: URL, width: Int, height: Int, microphone: Bool,
         newWriter: @escaping (URL) throws -> AVAssetWriter = { try AVAssetWriter(outputURL: $0, fileType: .mov) }) throws {
        self.url = url
        self.width = width
        self.height = height
        self.microphone = microphone
        self.newWriter = newWriter
        (writer, video, audio) = try Self.open(url, width: width, height: height, microphone: microphone, software: false, newWriter: newWriter)
        guard writer.startWriting() || restart() else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
    }

    private static func open(_ url: URL, width: Int, height: Int, microphone: Bool, software: Bool,
                             newWriter: (URL) throws -> AVAssetWriter) throws -> (AVAssetWriter, AVAssetWriterInput, AVAssetWriterInput?) {
        let writer = try newWriter(url)
        var settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: width * height * 4,
                AVVideoExpectedSourceFrameRateKey: 60,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
        if software {
            settings[AVVideoEncoderSpecificationKey] = HardwareEncoder.avoided
        }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        video.expectsMediaDataInRealTime = true
        writer.add(video)
        guard microphone else { return (writer, video, nil) }
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000,
        ])
        audio.expectsMediaDataInRealTime = true
        writer.add(audio)
        return (writer, video, audio)
    }

    // Once, when the hardware encoder was too busy to start, begins the clip again on the software encoder. The latest
    // frame stands in for the few the failed writer took, so the clip still starts when the recording did.
    private func restart() -> Bool {
        guard writer.status == .failed, !software, frames <= Self.restartableFrames, HardwareEncoder.wasBusy(writer.error) else {
            return false
        }
        software = true
        try? FileManager.default.removeItem(at: url)
        guard let (writer, video, audio) = try? Self.open(url, width: width, height: height, microphone: microphone, software: true,
                                                         newWriter: newWriter) else { return false }
        (self.writer, self.video, self.audio) = (writer, video, audio)
        guard writer.startWriting() else { return false }
        frames = 0
        if let start, let lastFrame {
            writer.startSession(atSourceTime: start)
            let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: start, decodeTimeStamp: .invalid)
            if let copy = try? CMSampleBuffer(copying: lastFrame, withNewTiming: [timing]), video.append(copy) {
                frames = 1
            }
        }
        return true
    }

    // Returns the writer's error once it fails. ScreenCaptureKit sends frames without an image while nothing changes;
    // those are skipped, so a still screen costs almost nothing. Sound from before the first frame is dropped.
    func append(_ buffer: CMSampleBuffer, of type: SCStreamOutputType) -> Error? {
        guard writer.status == .writing || restart() else { return writer.error }
        switch type {
        case .screen:
            guard buffer.imageBuffer != nil, Self.status(of: buffer) == .complete else { return nil }
            if start == nil {
                start = buffer.presentationTimeStamp
                writer.startSession(atSourceTime: buffer.presentationTimeStamp)
            }
            lastFrame = buffer
            if video.isReadyForMoreMediaData, video.append(buffer) {
                frames += 1
            }
        case .microphone:
            if start != nil, let audio, audio.isReadyForMoreMediaData {
                audio.append(buffer)
            }
        default:
            break
        }
        return writer.status != .failed || restart() ? nil : writer.error
    }

    // Repeats the last frame at `time` and ends the clip there, so it lasts until Stop even if the screen was still at
    // the end. A clip with no frames is deleted and reports nil.
    func finish(at time: CMTime, completion: @escaping (Result<URL?, Error>) -> Void) {
        guard writer.status == .writing || restart(), let lastFrame else {
            let error = writer.error
            if writer.status == .writing {
                writer.cancelWriting()
            }
            try? FileManager.default.removeItem(at: url)
            completion(error.map { .failure($0) } ?? .success(nil))
            return
        }
        if time > lastFrame.presentationTimeStamp {
            // Without this frame the clip ends at the last change, so wait up to a second if the encoder is busy.
            var waits = 0
            while !video.isReadyForMoreMediaData, waits < 100 {
                usleep(10_000)
                waits += 1
            }
            // A short duration of its own; left unset, it inherits the still stretch before it, which a join would play.
            let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 600), presentationTimeStamp: time, decodeTimeStamp: .invalid)
            if video.isReadyForMoreMediaData, let copy = try? CMSampleBuffer(copying: lastFrame, withNewTiming: [timing]) {
                video.append(copy)
            }
            writer.endSession(atSourceTime: time)
        }
        video.markAsFinished()
        audio?.markAsFinished()
        writer.finishWriting { [self] in
            if writer.status == .completed {
                completion(.success(url))
            } else if restart() {
                finish(at: time, completion: completion)
            } else {
                try? FileManager.default.removeItem(at: url)
                completion(.failure(writer.error ?? CocoaError(.fileWriteUnknown)))
            }
        }
    }

    // For a cancelled recording: stops writing and deletes the file.
    func discard() {
        if writer.status == .writing {
            writer.cancelWriting()
        }
        try? FileManager.default.removeItem(at: url)
    }

    private static func status(of buffer: CMSampleBuffer) -> SCFrameStatus? {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int else { return nil }
        return SCFrameStatus(rawValue: raw)
    }
}
