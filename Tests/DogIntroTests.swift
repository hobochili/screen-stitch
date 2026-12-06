import Foundation
import Testing

@MainActor
@Suite(.enabled(if: tools != nil, "needs FFmpeg"), .serialized)
struct DogIntroTests {
    // A hidden setting, off unless turned on.
    @Test func theDogIsOffUnlessTurnedOn() {
        let model = StitchModel()
        model.useGlobalShortcuts = false
        #expect(!model.opensOnDog)
        #expect(DogIntro.leading([], joins: false, on: false).isEmpty)
    }

    // A white clip with a tone, saved the way Combine saves it.
    @Test func aSavedVideoOpensOnTheDogInSilenceThenPlaysTheClipInSync() async throws {
        let folder = try TemporaryFolder()
        let input = folder.file("clip.mov")
        try makeVideo(input, width: 640, height: 360, seconds: 3, color: "white", audio: true)
        let model = StitchModel()
        model.useGlobalShortcuts = false
        model.opensOnDog = true
        model.items = [.clip(try Prober.probe(input, ffprobe: tools!.ffprobe))]
        #expect(!model.canCombineWithoutCompressing)
        let output = folder.file("out.mp4")
        model.encode(to: output)
        for _ in 0..<400 where model.isExporting {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard case .done = model.state else {
            Issue.record("expected a finished video, got \(model.state)")
            return
        }

        let info = try videoInfo(output)
        #expect(info.width == 640 && info.height == 360)
        #expect(abs(info.duration - (3 + DogIntro.card.duration)) < 0.15)
        let dog = folder.file("dog.png")
        try #require(DogIntro.png(width: 640, height: 360)).write(to: dog)
        #expect(try similarity(of: output, to: dog) > 0.97)
        #expect(try averageBrightness(of: output, at: DogIntro.card.duration + 0.5) > 200)
        #expect(try loudestVolume(of: output, from: 0, seconds: DogIntro.card.duration - 0.1) < -60)
        #expect(try loudestVolume(of: output, from: DogIntro.card.duration + 0.1, seconds: 1) > -30)
    }

    // The first frame against a picture, by FFmpeg's SSIM: 1 is identical.
    private func similarity(of video: URL, to picture: URL) throws -> Double {
        let log = try filterLog(["-i", video.path, "-i", picture.path, "-filter_complex",
                                 "[0:v]trim=end_frame=1,format=yuv420p[a];[1:v]format=yuv420p[b];[a][b]ssim"])
        let all = log.components(separatedBy: "All:").last?.split(separator: " ").first
        return try #require(all.flatMap { Double($0) }, "no SSIM reading in \(log)")
    }

    // In dB, from FFmpeg's volumedetect, and -inf for digital silence.
    private func loudestVolume(of video: URL, from start: Double, seconds: Double) throws -> Double {
        let log = try filterLog(["-ss", String(start), "-t", String(seconds), "-i", video.path, "-vn", "-af", "volumedetect"])
        let reading = log.components(separatedBy: "max_volume: ").last?.split(separator: " ").first
        if reading == "-inf" { return -.infinity }
        return try #require(reading.flatMap { Double($0) }, "no volume reading in \(log)")
    }
}
