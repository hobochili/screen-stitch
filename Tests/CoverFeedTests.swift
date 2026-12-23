import AppKit
import AVFoundation
import Foundation
import Testing

// Covered frames go straight to FFmpeg, so everything here is checked on the frames of the finished video.
@MainActor
@Suite(.serialized, .enabled(if: tools != nil, "needs FFmpeg")) struct CoverFeedTests {
    private let folder: TemporaryFolder
    // Apart from the clips, so it holds only what's saved.
    private let saved: TemporaryFolder

    init() throws {
        folder = try TemporaryFolder()
        saved = try TemporaryFolder()
    }

    private struct Frame {
        let time: Double
        // The brightest pixel inside each area asked for, 16 to 235.
        let brightest: [Int]
        // The darkest, the same way.
        let darkest: [Int]
    }

    // Reads every frame of a video, and the areas `areas` gives for its time, in pixels from the top left.
    private func frames(of url: URL, areas: (Double) -> [CGRect] = { _ in [] }) async throws -> [Frame] {
        let asset = AVURLAsset(url: url), track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        reader.add(output)
        reader.startReading()
        var frames: [Frame] = []
        while let sample = output.copyNextSampleBuffer(), let buffer = CMSampleBufferGetImageBuffer(sample) {
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            let pixels = areas(time).map { area in
                (Int(area.minY)..<Int(area.maxY)).flatMap { y in (Int(area.minX)..<Int(area.maxX)).map { Int(base[y * row + $0]) } }
            }
            frames.append(Frame(time: time, brightest: pixels.map { $0.max() ?? 0 }, darkest: pixels.map { $0.min() ?? 0 }))
        }
        #expect(reader.status == .completed)
        return frames
    }

    private func end(of url: URL) async throws -> Double {
        let track = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first)
        return try await track.load(.timeRange).end.seconds
    }

    private func streamEntry(_ name: String, of url: URL) throws -> String {
        try run(tools!.ffprobe, ["-v", "error", "-select_streams", "v", "-show_entries", "stream=\(name)", "-of", "csv=p=0", url.path])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var savedNames: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: saved.url.path)) ?? []
    }

    // White, with a box to cover that's somewhere else in every frame, and frames as uneven as a screen recording's, some
    // held for 5 seconds. It's scaled down on the graphics chip and on the processor.
    @Test(arguments: [true, false])
    func everyFrameIsCoveredAtItsOwnTime(usesChip: Bool) async throws {
        var ticks = 0
        let times = (0..<40).map { index in
            defer { ticks += [10, 20, 3000, 10, 25][index % 5] }
            return CMTime(value: CMTimeValue(ticks), timescale: 600)
        }
        let video = folder.file("uneven.mov"), output = saved.file("uneven.mp4")
        try await writeFrames(video, width: 1920, height: 1080, times: times) { _ in
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: 1920, height: 1080).fill()
        }
        func box(_ frame: Int) -> CGRect { CGRect(x: 0.02 * Double(frame), y: 0.1 + 0.018 * Double(frame % 30), width: 0.12, height: 0.06) }
        let path = times.indices.map { DrawnBox.Place(time: times[$0].seconds, x: box($0).minX, y: box($0).minY) }
        let drawn = DrawnBox(rect: box(0), start: 0, end: 60, path: path)
        try await saveCovered(video, covering: [], drawn: [drawn], to: output, size: .p720, device: usesChip ? MTLCreateSystemDefaultDevice() : nil)

        let found = try await frames(of: output) { time in
            let frame = times.lastIndex { $0.seconds < time + 0.001 } ?? 0
            let covered = CGRect(x: box(frame).minX * 1280, y: box(frame).minY * 720, width: 0.12 * 1280, height: 0.06 * 720)
            return [covered.insetBy(dx: 3, dy: 3), CGRect(x: 0, y: 700, width: 1280, height: 20)]
        }
        #expect(found.count == times.count)
        for (frame, time) in zip(found, times) {
            #expect(abs(frame.time - time.seconds) < 0.001)
            #expect(frame.brightest[0] < 60, "at \(frame.time)")
            #expect(frame.darkest[1] > 200, "at \(frame.time)")
        }
        #expect(abs(try await end(of: output) - end(of: video)) < 0.002)
        // The H.264 level says how fast a player has to be. 3.2 covers 720p at 60 frames a second.
        #expect(try streamEntry("level", of: output) == "32")
    }

    // Two clips of different sizes around a title card. Only the first has sound, and only the last needs bars.
    @Test func severalClipsKeepTheirPlacesSoundAndBars() async throws {
        try makeVideo(folder.file("1.mp4"), width: 640, height: 360, seconds: 2, color: "white", audio: true)
        try makeVideo(folder.file("2.mp4"), width: 320, height: 240, seconds: 1, color: "white")
        let model = StitchModel()
        model.useGlobalShortcuts = false
        let clips = try ["1.mp4", "2.mp4"].map { try Prober.probe(folder.file($0), ffprobe: tools!.ffprobe) }
        let card = TitleCard(text: "After…")
        model.items = [.clip(clips[0]), .card(card), .clip(clips[1])]
        model.outputSize = .original
        for clip in clips {
            model.drawBox(CGRect(x: 0.5, y: 0.5, width: 0.25, height: 0.25), in: clip)
        }
        let output = saved.file("out.mp4")
        model.encode(to: output)
        // A busy main thread can miss these, but not the ones in `aVideoThatStopsPartwayLeavesNothing`.
        var pipes: Set<URL> = []
        while model.isExporting {
            pipes.formUnion((model.exports.last?.job?.temporaryFiles ?? []).filter { $0.lastPathComponent.hasPrefix("screen-stitch-covered-") })
            try await Task.sleep(for: .milliseconds(5))
        }
        if case let .failed(message) = model.state { Issue.record("\(message)") }
        #expect(model.logLines.contains { $0.text.hasSuffix(": Redacting and combining") })
        #expect(pipes.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        #expect(savedNames == ["out.mp4"])

        // 60 frames of the first clip, then the card's, then 30 of the second clip, which sits in the middle, 160 pixels in
        // and 60 down.
        let times = try await frames(of: output).map(\.time), second = try #require(times.dropLast(29).last)
        #expect((127...129).contains(times.count), "\(times.count) frames")
        #expect(abs(second - 2 - card.duration) < 0.05)
        let found = try await frames(of: output) { time in
            time <= times[59] ? [CGRect(x: 323, y: 183, width: 154, height: 84), CGRect(x: 10, y: 10, width: 300, height: 340)]
                : time >= second ? [CGRect(x: 323, y: 183, width: 74, height: 54), CGRect(x: 170, y: 70, width: 140, height: 220),
                                    CGRect(x: 0, y: 0, width: 156, height: 360), CGRect(x: 484, y: 0, width: 156, height: 360)] : []
        }
        for frame in found where !frame.brightest.isEmpty {
            #expect(frame.brightest[0] < 60 && frame.darkest[1] > 200, "at \(frame.time)")
            #expect(frame.brightest.dropFirst(2).allSatisfy { $0 < 20 }, "at \(frame.time)")
        }
        let info = try videoInfo(output)
        #expect(info.width == 640 && info.height == 360 && info.audioChannels == 2 && info.audioSampleRate == 48000)
        #expect(abs(info.duration - 3 - card.duration) < 0.1)
        let tone = try loudness(of: output, from: 0.5, seconds: 1), silence = try loudness(of: output, from: second + 0.05, seconds: 0.9)
        #expect(tone > -40 && silence < -80)
    }

    private func loudness(of url: URL, from start: Double, seconds: Double) throws -> Double {
        let log = try filterLog(["-ss", String(start), "-t", String(seconds), "-i", url.path, "-af", "volumedetect"])
        let reading = log.components(separatedBy: "mean_volume: ").last?.components(separatedBy: " ").first
        return try #require(reading.flatMap { Double($0) })
    }

    // Covered clips are scaled before FFmpeg gets them, and one a pixel or two off the size it works out would be
    // squeezed or cut.
    @Test func clipsGetTheSizeFFmpegWouldGiveThem() throws {
        let sizes = [(3456, 2234), (2880, 1800), (1834, 1680), (1264, 1440), (1001, 601), (333, 777), (64, 2000), (2559, 37), (641, 479), (1290, 2796)]
        for size in [OutputSize.original, .p1080, .p720] {
            for (width, height) in sizes {
                let clips = [makeClip(width: width, height: height), makeClip(width: 1600, height: 901)]
                let canvas = EncodeJob.canvas(for: clips, size: size)
                let job = EncodeJob(clips: clips, size: size, quality: .standard, output: folder.file("out.mp4"))
                let scale = try #require(job.arguments.first { $0.contains("scale=") }?.components(separatedBy: "scale=")[1].components(separatedBy: ",pad=")[0])
                let log = try filterLog(["-f", "lavfi", "-i", "color=s=\(width)x\(height):d=0.04", "-vf", "scale=\(scale),showinfo"])
                let shown = log.components(separatedBy: " s:").dropFirst().first?.prefix { $0 != " " }
                let ours = EncodeJob.size(of: clips[0], in: canvas)
                #expect(shown.map(String.init) == "\(ours.width)x\(ours.height)", "\(width)x\(height) in \(canvas.width)x\(canvas.height)")
            }
        }
    }

    // What isn't covered keeps its colours, in the ones the clip names or, when it names none, those it's shown in.
    @Test(arguments: ["bt709", "smpte170m", nil])
    func coloursStayAsTheyWere(space: String?) async throws {
        let video = folder.file("colour.mp4"), output = saved.file("colour.mp4")
        let tags = space.map { ["-colorspace", $0, "-color_primaries", $0, "-color_trc", $0] } ?? []
        try makeVideo(video, width: 640, height: 360, color: "0x3070C0", options: tags)
        try await saveCovered(video, covering: [], drawn: [DrawnBox(rect: CGRect(x: 0, y: 0, width: 0.2, height: 0.2), start: 0, end: 1)], to: output)
        let before = try #require(try frameColors(of: video, crop: "300:300:300:40").first)
        for after in try frameColors(of: output, crop: "300:300:300:40") {
            #expect(abs(after.y - before.y) < 2 && abs(after.u - before.u) < 2 && abs(after.v - before.v) < 2)
        }
        guard let space else { return }
        #expect(try streamEntry("color_space", of: output) == space)
    }

    // A clip stored on its side is covered where the box was drawn, on the picture as it's shown.
    @Test(arguments: [90, 180, 270])
    func aRotatedClipIsCoveredWhereTheBoxWasDrawn(rotation: Int) async throws {
        let stored = folder.file("stored.mp4"), video = folder.file("rotated.mov"), output = saved.file("rotated.mp4")
        try makeVideo(stored, width: 640, height: 360, color: "white")
        try run(tools!.ffmpeg, ["-v", "error", "-y", "-display_rotation:v:0", String(rotation), "-i", stored.path, "-c", "copy", video.path])
        let width = rotation == 180 ? 640.0 : 360, height = rotation == 180 ? 360.0 : 640
        try await saveCovered(video, covering: [], drawn: [DrawnBox(rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.25), start: 0, end: 1)], to: output)
        let info = try videoInfo(output)
        #expect(info.width == Int(width) && info.height == Int(height))
        let found = try await frames(of: output) { _ in
            [CGRect(x: 0, y: 0, width: width / 2 - 4, height: height / 4 - 4), CGRect(x: 0, y: height / 4 + 4, width: width, height: height * 3 / 4 - 4),
             CGRect(x: width / 2 + 4, y: 0, width: width / 2 - 4, height: height)]
        }
        #expect(found.count == 30 && found.allSatisfy { $0.brightest[0] < 60 && $0.darkest[1] > 200 && $0.darkest[2] > 200 })
    }

    // MARK: When it can't finish

    private enum Ending: CaseIterable {
        case cancelled, quit, ffmpegDied
    }

    // Each video has a box drawn on it.
    private func model(with videos: URL...) throws -> StitchModel {
        let model = StitchModel()
        model.useGlobalShortcuts = false
        for video in videos {
            let clip = try Prober.probe(video, ffprobe: tools!.ffprobe)
            model.items.append(.clip(clip))
            model.drawBox(CGRect(x: 0, y: 0, width: 0.5, height: 0.5), in: clip)
        }
        return model
    }

    @Test(arguments: Ending.allCases)
    private func aVideoThatStopsPartwayLeavesNothing(ending: Ending) async throws {
        // 17 minutes, since the main thread the tests share can be busy for longer than a short video takes to save.
        try makeVideo(folder.file("part.mp4"), width: 1920, height: 1080, seconds: 5, options: ["-preset", "ultrafast"])
        try run(tools!.ffmpeg, ["-v", "error", "-y", "-stream_loop", "200", "-i", folder.file("part.mp4").path, "-c", "copy",
                                folder.file("long.mp4").path])
        let model = try model(with: folder.file("long.mp4"))
        model.encode(to: saved.file("out.mp4"))
        let export = try #require(model.exports.last)
        while model.isExporting, export.run == nil || export.progress == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        let pipes = export.job?.temporaryFiles ?? []
        #expect(pipes.count == 1 && savedNames.count == 1 && savedNames.allSatisfy { $0.hasPrefix(".") })
        switch ending {
        case .cancelled: model.cancel()
        case .quit: model.abortForQuit()
        case .ffmpegDied: export.run?.forceStop()
        }
        while model.isExporting {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(savedNames.isEmpty && pipes.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        switch (ending, export.status) {
        case (.cancelled, .cancelled), (.quit, .cancelled), (.ffmpegDied, .failed): break
        default: Issue.record("\(ending) ended as \(export.status)")
        }
    }

    // A clip that can't be read to its end fails the export, though FFmpeg already has the frames before that. So does one
    // that can't be read at all, while FFmpeg is still on the clip before it.
    @Test(arguments: [0.5, 0.01])
    func aClipThatBreaksOffFailsAndLeavesNothing(part: Double) async throws {
        let first = folder.file("first.mp4"), whole = folder.file("whole.mp4"), video = folder.file("broken.mp4")
        try makeVideo(first, width: 1280, height: 720, seconds: 5)
        try makeVideo(whole, width: 640, height: 360, seconds: 4,
                      options: ["-preset", "ultrafast", "-vf", "noise=alls=40:allf=t", "-movflags", "+faststart"])
        let data = try Data(contentsOf: whole)
        try data.prefix(Int(Double(data.count) * part)).write(to: video)
        let model = try model(with: first, video)
        model.encode(to: saved.file("out.mp4"))
        while model.isExporting {
            try await Task.sleep(for: .milliseconds(5))
        }
        // FFmpeg was running by then.
        #expect(model.logLines.contains { $0.text.hasSuffix(": Redacting and combining") })
        guard case let .failed(message) = model.exports.last?.status else {
            Issue.record("It ended as \(String(describing: model.exports.last?.status))")
            return
        }
        #expect(message.hasPrefix("Couldn't redact the text in “broken.mp4”: "))
        #expect(savedNames.isEmpty)
    }

    private func feed(of video: URL, pause: PauseGate = PauseGate()) async throws -> (clip: Clip, pipe: URL, feed: CoverFeed) {
        let clip = try Prober.probe(video, ffprobe: tools!.ffprobe)
        let covered = try await CoveredClip.load(clip, covering: [], drawn: [], width: clip.width, height: clip.height)
        return (clip, covered.pipe, try CoverFeed([covered], pause: pause))
    }

    // FFmpeg can end well without having read every frame. The feed says so, so the video isn't taken for whole.
    @Test func framesLeftUnreadAreNoticed() async throws {
        try makeVideo(folder.file("clip.mp4"), width: 1280, height: 720, seconds: 5)
        let (clip, pipe, feed) = try await feed(of: folder.file("clip.mp4"))
        defer { try? FileManager.default.removeItem(at: pipe) }
        // Its arguments go before the output's own, so FFmpeg stops after three frames.
        let job = EncodeJob(segments: [.covered(clip, pipe: pipe)], size: .original, quality: .standard, output: saved.file("out.mp4"))
        let run = FFmpegRun(), arguments = job.arguments.dropLast() + ["-frames:v", "3", job.output.path]
        let (ends, end) = AsyncStream.makeStream(of: (Int32, CoverFeed.Outcome).self)
        try run.start(ffmpeg: tools!.ffmpeg, arguments: Array(arguments), duration: 5, onProgress: { _ in }) { status, _ in
            end.yield((status, feed.finish()))
        }
        feed.start { run.forceStop() }
        let (status, outcome) = try #require(await ends.first { _ in true })
        #expect(status == 0)
        guard case .stopped = outcome else {
            Issue.record("\(outcome)")
            return
        }
    }

    // Covering waits while a recording runs, then carries on. Stopping it works meanwhile.
    @Test(arguments: [true, false])
    func coveringWaitsForARecording(carriesOn: Bool) async throws {
        try makeVideo(folder.file("clip.mp4"), width: 640, height: 360)
        let pause = PauseGate()
        pause.set(true)
        let (clip, pipe, feed) = try await feed(of: folder.file("clip.mp4"), pause: pause)
        defer { try? FileManager.default.removeItem(at: pipe) }
        let output = saved.file("out.mp4")
        let job = EncodeJob(segments: [.covered(clip, pipe: pipe)], size: .original, quality: .standard, output: output)
        nonisolated(unsafe) var ffmpeg: FFmpegRun?
        let ended = CancelFlag()
        let task = try runCovering(job, with: feed) { ffmpeg = $0 }
        Task {
            _ = await task.value
            ended.set()
        }
        try await Task.sleep(for: .milliseconds(700))
        #expect(!ended.isSet)
        if carriesOn { pause.set(false) } else { ffmpeg?.forceStop() }
        let (status, _, outcome) = await task.value
        switch outcome {
        case .sent: #expect(carriesOn && status == 0)
        case .stopped: #expect(!carriesOn && status != 0)
        case let .failed(_, error): Issue.record(error)
        }
        if carriesOn { #expect(try await frames(of: output).count == 30) }
    }
}
