import AppKit
import AVFoundation
import Foundation
import Testing
import VideoToolbox

// The run's own settings domain, since runs in other worktrees may be going at the same time and would clear it.
private let testDomain = "local.screen-stitch.tests.\(ProcessInfo.processInfo.processIdentifier)"

// test.sh builds the app and these tests into one executable; this replaces the app's entry point.
@main
enum TestRunner {
    // The app's settings go to a throwaway domain, removed when the run ends, instead of the runner's own, and the
    // session isn't saved unless a test says where.
    static func main() async {
        // TextFinder runs this executable as its workers, as it does the app.
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--find-text" {
            TextFinder.runAsWorker(Array(arguments.dropFirst()))
        }
        UserDefaults.standard.removePersistentDomain(forName: testDomain)
        StitchModel.defaults = UserDefaults(suiteName: testDomain)!
        // A folder that isn't there, so the Recent list never shows the real Pictures › Screen Stitch.
        StitchModel.defaults.set(FileManager.default.temporaryDirectory.appendingPathComponent("screen-stitch-tests-\(UUID().uuidString)").path,
                                 forKey: "screenshotsFolder")
        SavedSession.defaultFile = nil
        StitchModel.hiddenTextDefaults = nil
        StitchModel.pageDefaults = nil
        TextSearch.cacheFolder = nil
        atexit {
            UserDefaults.standard.removePersistentDomain(forName: testDomain)
            // Removing the domain leaves its empty file behind.
            try? FileManager.default.removeItem(atPath: NSHomeDirectory() + "/Library/Preferences/\(testDomain).plist")
        }
        await Testing.__swiftPMEntryPoint() as Never
    }
}

let tools = Tools.locate()

func makeClip(
    _ name: String = "clip.mov",
    width: Int = 1920,
    height: Int = 1080,
    duration: Double = 5,
    audioStreams: Int = 0,
    videoStream: Int = 0,
    date: Date = Date(timeIntervalSince1970: 0)
) -> Clip {
    Clip(
        url: URL(fileURLWithPath: "/tmp/\(name)"),
        date: date,
        duration: duration,
        width: width,
        height: height,
        videoStream: videoStream,
        audioStreams: audioStreams,
        fileSize: 0
    )
}

// A folder that's deleted when the test finishes.
final class TemporaryFolder {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("screen-stitch-tests-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    func file(_ name: String) -> URL {
        url.appendingPathComponent(name)
    }
}

struct CommandError: Error, CustomStringConvertible {
    let description: String
}

// Runs a tool and returns its standard output.
@discardableResult
func run(_ tool: URL, _ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = tool
    process.arguments = arguments
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let output = stdout.fileHandleForReading.readDataToEndOfFile()
    let errors = stderr.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw CommandError(description: "\(tool.lastPathComponent) failed: \(String(decoding: errors, as: UTF8.self))")
    }
    return String(decoding: output, as: UTF8.self)
}

struct VideoWriteFailure: Error, CustomStringConvertible {
    let description: String
}

// Writes an H.264 .mov with a `width`×`height` frame at each of `times`, which `draw` paints into the current graphics
// context, from the bottom left, given the frame's index. Throws with the writer's own error if it can't.
func writeFrames(_ url: URL, width: Int, height: Int, times: [CMTime], draw: (Int) -> Void) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    // The software encoder, since the hardware one fails partway through (-11800, from -17691) while other encodes,
    // such as tests running alongside, keep it busy.
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoEncoderSpecificationKey: HardwareEncoder.avoided,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(input)
    func failure(_ what: String) -> VideoWriteFailure {
        let error = writer.error as NSError?, underlying = error?.userInfo[NSUnderlyingErrorKey] as? NSError
        let why = error.map { "\($0.domain) \($0.code), \($0.localizedDescription)" + (underlying.map { ", from \($0.domain) \($0.code)" } ?? "") }
            ?? "The writer gave no error. Its status is \(writer.status.rawValue)."
        return VideoWriteFailure(description: "Couldn't write \(url.lastPathComponent): \(what). \(why)")
    }
    guard writer.startWriting() else { throw failure("it didn't start") }
    writer.startSession(atSourceTime: .zero)
    for (index, time) in times.enumerated() {
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing else { throw failure("it stopped before frame \(index)") }
            try await Task.sleep(for: .milliseconds(5))
        }
        guard let pool = adaptor.pixelBufferPool else { throw failure("no pixel buffer pool at frame \(index)") }
        var buffer: CVPixelBuffer?
        let made = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let pixels = buffer else { throw failure("the pool made no pixel buffer for frame \(index), CVReturn \(made)") }
        CVPixelBufferLockBaseAddress(pixels, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw(index)
        NSGraphicsContext.restoreGraphicsState()
        CVPixelBufferUnlockBaseAddress(pixels, [])
        guard adaptor.append(pixels, withPresentationTime: time) else { throw failure("frame \(index) wasn't taken") }
    }
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw failure("it didn't finish") }
}

// The failure the hardware encoder gives when other encodes keep it busy.
let busyEncoder = NSError(domain: AVFoundationErrorDomain, code: AVError.unknown.rawValue,
                          userInfo: [NSUnderlyingErrorKey: NSError(domain: NSOSStatusErrorDomain, code: -17691)])

// A writer that reports `failure` once it's set, while it goes on writing underneath.
final class FailingWriter: AVAssetWriter, @unchecked Sendable {
    var failure: NSError?

    override var status: AVAssetWriter.Status { failure == nil ? super.status : .failed }
    override var error: Error? { failure ?? super.error }

    var usesSoftwareEncoder: Bool {
        let video = inputs.first { $0.mediaType == .video }
        let specification = video?.outputSettings?[AVVideoEncoderSpecificationKey] as? [String: Any]
        return specification?[kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String] as? Bool == false
    }
}

// Makes writers for the code under test, the nth of them failing from the start with `failures[n]` if there is one, and
// keeps them so a test can fail one later.
final class Writers: @unchecked Sendable {
    private let lock = NSLock()
    private let failures: [NSError]
    private var writers: [FailingWriter] = []

    init(failing failures: [NSError] = []) {
        self.failures = failures
    }

    var made: [FailingWriter] { lock.withLock { writers } }

    func make(_ url: URL) throws -> AVAssetWriter {
        let writer = try FailingWriter(outputURL: url, fileType: .mov)
        lock.withLock {
            writer.failure = failures.indices.contains(writers.count) ? failures[writers.count] : nil
            writers.append(writer)
        }
        return writer
    }
}

// Makes a solid-color test video with FFmpeg, optionally with a tone, plus any extra output options.
func makeVideo(_ url: URL, width: Int, height: Int, seconds: Double = 1, color: String = "orange", audio: Bool = false,
               options: [String] = []) throws {
    var arguments = ["-v", "error", "-y", "-f", "lavfi", "-i", "color=c=\(color):s=\(width)x\(height):d=\(seconds):r=30"]
    if audio {
        arguments += ["-f", "lavfi", "-i", "sine=frequency=440:duration=\(seconds)"]
    }
    arguments += ["-c:v", "libx264", "-pix_fmt", "yuv420p"] + (audio ? ["-c:a", "aac"] : []) + options + [url.path]
    try run(tools!.ffmpeg, arguments)
}

// The non-black part of the frame at `time`, as FFmpeg's cropdetect reports it: "width:height:x:y".
func visibleArea(of url: URL, at time: Double) throws -> String? {
    try cropReadings(["-ss", String(time), "-i", url.path, "-frames:v", "3", "-vf", "cropdetect=limit=24:round=2:skip=0"])
        .last
}

// The same for the clip's last frame. It reads every frame rather than seeking, since a still screen gives few frames
// and a seek past the last one reads nothing.
func lastVisibleArea(of url: URL) throws -> String? {
    try cropReadings(["-i", url.path, "-vf", "cropdetect=limit=24:round=2:skip=0:reset=1"]).last
}

private func cropReadings(_ arguments: [String]) throws -> [String] {
    try filterLog(arguments).components(separatedBy: "crop=").dropFirst()
        .compactMap { $0.split(whereSeparator: \.isNewline).first.map(String.init) }
}

// What FFmpeg's filters print while it decodes to nowhere.
func filterLog(_ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = tools!.ffmpeg
    process.arguments = ["-v", "info"] + arguments + ["-f", "null", "-"]
    let stderr = Pipe()
    process.standardError = stderr
    process.standardOutput = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let log = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return log
}

// Saves a clip with its text and drawn boxes covered, the way an export does.
func saveCovered(_ video: URL, covering tracks: [TextTrack], drawn: [DrawnBox] = [], to output: URL, size: OutputSize = .original,
                 device: MTLDevice? = MTLCreateSystemDefaultDevice()) async throws {
    let clip = try Prober.probe(video, ffprobe: tools!.ffprobe)
    let fitted = EncodeJob.size(of: clip, in: EncodeJob.canvas(for: [clip], size: size))
    let covered = try await CoveredClip.load(clip, covering: tracks, drawn: drawn, width: fitted.width, height: fitted.height)
    defer { try? FileManager.default.removeItem(at: covered.pipe) }
    let job = EncodeJob(segments: [.covered(clip, pipe: covered.pipe)], size: size, quality: .high, output: output)
    let (status, errors, outcome) = try await runCovering(job, with: CoverFeed([covered], device: device)).value
    guard status == 0, case .sent = outcome else { throw CommandError(description: "FFmpeg ended with \(status), covering \(outcome): \(errors)") }
}

// Runs FFmpeg with the frames `feed` covers. `running` gets the run once it's under way.
func runCovering(_ job: EncodeJob, with feed: CoverFeed, running: (FFmpegRun) -> Void = { _ in }) throws -> Task<(Int32, String, CoverFeed.Outcome), Never> {
    let run = FFmpegRun()
    let (ends, end) = AsyncStream.makeStream(of: (Int32, String, CoverFeed.Outcome).self)
    try run.start(ffmpeg: tools!.ffmpeg, arguments: job.arguments, duration: job.duration, onProgress: { _ in }) { status, errors in
        end.yield((status, errors, feed.finish()))
        end.finish()
    }
    feed.start { run.forceStop() }
    running(run)
    return Task { await ends.first { _ in true }! }
}

struct VideoInfo {
    let width: Int
    let height: Int
    let duration: Double
    let audioChannels: Int?
    let audioSampleRate: Int?
    let audioStart: Double?
}

func videoInfo(_ url: URL) throws -> VideoInfo {
    struct Output: Decodable {
        struct Stream: Decodable {
            let codec_type: String
            let width: Int?
            let height: Int?
            let channels: Int?
            let sample_rate: String?
            let start_time: String?
        }

        struct Format: Decodable {
            let duration: String
        }

        let streams: [Stream]
        let format: Format
    }
    let json = try run(tools!.ffprobe, ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", url.path])
    let output = try JSONDecoder().decode(Output.self, from: Data(json.utf8))
    let video = output.streams.first { $0.codec_type == "video" }
    let audio = output.streams.first { $0.codec_type == "audio" }
    return VideoInfo(
        width: video?.width ?? 0,
        height: video?.height ?? 0,
        duration: Double(output.format.duration) ?? 0,
        audioChannels: audio?.channels,
        audioSampleRate: audio?.sample_rate.flatMap { Int($0) },
        audioStart: audio?.start_time.flatMap { Double($0) }
    )
}

// Average luma (0–255) of the frame at `time`.
func averageBrightness(of url: URL, at time: Double) throws -> Double {
    try averageColor(of: url, at: time).y
}

// Average Y, U and V (0–255) of the frame at `time`, from FFmpeg's signalstats.
func averageColor(of url: URL, at time: Double) throws -> (y: Double, u: Double, v: Double) {
    guard let color = try colorReadings(["-ss", String(time), "-i", url.path, "-frames:v", "1"]).last else {
        throw CommandError(description: "no color reading for \(url.lastPathComponent)")
    }
    return color
}

// The same for every frame. A still screen gives few frames, so a seek can land past the last one and read nothing.
// `crop` picks a part of each, as "width:height:x:y".
func frameColors(of url: URL, crop: String? = nil) throws -> [(y: Double, u: Double, v: Double)] {
    try colorReadings(["-i", url.path], crop: crop)
}

private func colorReadings(_ input: [String], crop: String? = nil) throws -> [(y: Double, u: Double, v: Double)] {
    let log = try filterLog(input + ["-vf", (crop.map { "crop=\($0)," } ?? "") + "signalstats,metadata=print"])
    return log.components(separatedBy: "] frame:").dropFirst().compactMap { frame in
        func reading(_ key: String) -> Double? {
            frame.components(separatedBy: "signalstats.\(key)=").dropFirst().first?
                .split(whereSeparator: \.isNewline).first.flatMap { Double($0) }
        }
        guard let y = reading("YAVG"), let u = reading("UAVG"), let v = reading("VAVG") else { return nil }
        return (y, u, v)
    }
}
