import Accelerate
@preconcurrency import AVFoundation
import MetalPerformanceShaders

// A clip with text or drawn areas to cover, whose picture FFmpeg reads from `pipe` in place of the file.
struct CoveredClip: @unchecked Sendable {
    let name: String
    // Its size in the finished video, without the bars around it.
    let width: Int
    let height: Int
    let pipe: URL
    fileprivate let asset: AVURLAsset
    fileprivate let video: AVAssetTrack
    fileprivate let end: CMTime
    fileprivate let transform: CGAffineTransform
    fileprivate let tracks: [TextTrack]
    fileprivate let drawn: [DrawnBox]

    // Decodes nothing, since that would block one of the few threads Swift's tasks share.
    static func load(_ clip: Clip, covering tracks: [TextTrack], drawn: [DrawnBox] = [], width: Int, height: Int) async throws -> CoveredClip {
        let asset = AVURLAsset(url: clip.url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadCorruptFile) }
        return CoveredClip(name: clip.name, width: width, height: height,
                           pipe: FileManager.default.temporaryDirectory.appendingPathComponent("screen-stitch-covered-\(UUID().uuidString)"),
                           asset: asset, video: video, end: try await video.load(.timeRange).end,
                           transform: try await video.load(.preferredTransform), tracks: tracks.map { $0.steadied() }, drawn: drawn)
    }

    // Ready to give the clip's frames in order, in a format that can be drawn on.
    fileprivate static func reader(of video: AVAssetTrack, in asset: AVAsset) throws -> (AVAssetReader, AVAssetReaderTrackOutput) {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        return (reader, output)
    }
}

// Covers clips one after another and hands FFmpeg their frames as it takes them, already at their size in the video, so
// no copy of a clip is written to disk in between.
final class CoverFeed: @unchecked Sendable {
    enum Outcome {
        case sent
        // FFmpeg went away first, because it failed or was stopped.
        case stopped
        case failed(clip: String, Error)
    }

    private let clips: [(clip: CoveredClip, pipe: FramePipe)]
    private let pause: PauseGate
    private let device: MTLDevice?
    private let stop = CancelFlag()
    private let queue = DispatchQueue(label: "Screen Stitch cover", qos: .userInitiated)
    private let openings = DispatchGroup()
    private let lock = NSLock()
    // Behind `lock`. The first clip to fail is the one that's reported.
    private var outcome = Outcome.stopped

    init(_ clips: [CoveredClip], pause: PauseGate = PauseGate(), device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        self.clips = try clips.map { ($0, try FramePipe($0.pipe)) }
        self.pause = pause
        self.device = device
    }

    // Call it once FFmpeg is running. `onFailure` has to kill FFmpeg: the pipe stays open until `finish`, so FFmpeg can't
    // take a clip that broke off for one that ended.
    func start(onFailure: @escaping @Sendable () -> Void) {
        // FFmpeg opens every input and wants a frame of each before it starts, so each pipe opens on its own queue. One that
        // fails has to stop FFmpeg at once, or both would wait on that clip forever.
        let opened = clips.map { clip, pipe in
            let opening = DispatchGroup()
            opening.enter()
            DispatchQueue(label: "Screen Stitch cover pipe", qos: .userInitiated).async(group: openings) { [self] in
                defer { opening.leave() }
                attempt(clip, onFailure) {
                    let colors = try FrameColors(of: clip.video, in: clip.asset)
                    try pipe.open(unless: stop)
                    try pipe.begin(width: clip.width, height: clip.height, colors: colors)
                }
            }
            return opening
        }
        queue.async { [self] in
            for ((clip, pipe), opening) in zip(clips, opened) {
                opening.wait()
                guard pipe.isReady, attempt(clip, onFailure, { try send(clip, to: pipe) }) else { return }
                pipe.close()
            }
            lock.withLock { outcome = .sent }
        }
    }

    // Whether it worked. A failure is kept for `finish` unless it's only that FFmpeg went away.
    @discardableResult
    private func attempt(_ clip: CoveredClip, _ onFailure: () -> Void, _ work: () throws -> Void) -> Bool {
        do {
            try work()
            return true
        } catch is FramePipe.Closed {
            return false
        } catch {
            lock.withLock {
                if case .stopped = outcome { outcome = .failed(clip: clip.name, error) }
            }
            onFailure()
            return false
        }
    }

    // Call it once FFmpeg has exited. Waits for the frame in hand, then says whether every frame of every clip was sent.
    func finish() -> Outcome {
        stop.set()
        // A pipe closed while it's still being opened could have its number taken by another file, then written to.
        openings.wait()
        queue.sync {
            clips.forEach { $0.pipe.close() }
        }
        return lock.withLock { outcome }
    }

    private func send(_ clip: CoveredClip, to pipe: FramePipe) throws {
        let (reader, output) = try CoveredClip.reader(of: clip.video, in: clip.asset)
        defer { reader.cancelReading() }
        let ahead = try LookAhead(asset: clip.asset, video: clip.video, tracks: clip.tracks)
        var looks: [Int: TextLook] = [:]
        let scaler = try FrameScaler(width: clip.width, height: clip.height, device: device)
        let sender = DispatchQueue(label: "Screen Stitch cover sender", qos: .userInitiated)
        // Counted up from 0, since a semaphore freed below the value it was made with crashes.
        let room = DispatchSemaphore(value: 0)
        (0..<FrameScaler.depth).forEach { _ in room.signal() }
        nonisolated(unsafe) var failure: Error?
        let failed = CancelFlag()
        // The frames still going out use the scaler and the pipe.
        defer { sender.sync {} }
        // Decoded frames don't say how long they last, so each goes out once the next one's time is known.
        var last: (frame: () throws -> CVPixelBuffer, time: CMTime)?
        func sendLast(until next: CMTime) {
            guard let (frame, time) = last else { return }
            sender.async {
                defer { room.signal() }
                guard failure == nil else { return }
                do {
                    try pipe.send(frame(), at: time, for: next - time)
                } catch {
                    failure = error
                    failed.set()
                }
            }
        }

        while !failed.isSet {
            while pause.isPaused, !stop.isSet {
                Thread.sleep(forTimeInterval: 0.1)
            }
            guard !stop.isSet else { throw FramePipe.Closed() }
            let isLast = try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return true }
                let time = CMSampleBufferGetPresentationTimeStamp(sample)
                sendLast(until: time)
                last = nil
                guard let decoded = CMSampleBufferGetImageBuffer(sample) else { throw CocoaError(.fileReadCorruptFile) }
                let frame = clip.transform.isUpright ? decoded : try decoded.turned(by: clip.transform)
                try ahead.read(through: time.seconds + TextTrack.backfill)
                try TextCover.cover(frame, at: time.seconds, tracks: clip.tracks, drawn: clip.drawn, looks: &looks, firstLooks: ahead.looks)
                room.wait()
                last = (scaler.start(frame), time)
                return false
            }
            if isLast { break }
        }
        sendLast(until: clip.end)
        sender.sync {}
        if let failure { throw failure }
        guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadUnknown) }
    }
}

// Scales frames to their size in the video with FFmpeg's filter, Lanczos, on the graphics chip. The processor does any
// frame the chip can't, about four times slower.
final class FrameScaler {
    // How many frames can be on their way at once. A frame's buffer is used again `depth` frames later.
    static let depth = 4

    private let small: [CVPixelBuffer]
    private let queue: MTLCommandQueue?
    private let filter: MPSImageLanczosScale?
    private var textures: CVMetalTextureCache?
    private var count = 0

    init(width: Int, height: Int, device: MTLDevice?) throws {
        small = try (0..<Self.depth).map { _ in try CVPixelBuffer.bgra(width: width, height: height) }
        queue = device?.makeCommandQueue()
        filter = device.map { MPSImageLanczosScale(device: $0) }
        filter?.edgeMode = .clamp
        if let device {
            CVMetalTextureCacheCreate(nil, nil, device, nil, &textures)
        }
    }

    // Starts on a frame. The closure waits for it and gives it scaled.
    func start(_ frame: CVPixelBuffer) -> () throws -> CVPixelBuffer {
        let small = small[count % Self.depth]
        count += 1
        if CVPixelBufferGetWidth(frame) == CVPixelBufferGetWidth(small), CVPixelBufferGetHeight(frame) == CVPixelBufferGetHeight(small) {
            return { frame }
        }
        guard let from = texture(of: frame, .shaderRead), let to = texture(of: small, .shaderWrite), let filter,
              let source = CVMetalTextureGetTexture(from), let target = CVMetalTextureGetTexture(to),
              let commands = queue?.makeCommandBuffer() else { return { try Self.scale(frame, into: small) } }
        filter.encode(commandBuffer: commands, sourceTexture: source, destinationTexture: target)
        commands.commit()
        return {
            commands.waitUntilCompleted()
            // The chip reads the frame through these until it's done.
            return try withExtendedLifetime((from, to)) {
                commands.status == .completed ? small : try Self.scale(frame, into: small)
            }
        }
    }

    private func texture(of buffer: CVPixelBuffer, _ usage: MTLTextureUsage) -> CVMetalTexture? {
        guard let textures else { return nil }
        var texture: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, textures, buffer, [kCVMetalTextureUsage: usage.rawValue] as CFDictionary, .bgra8Unorm,
                                                  CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &texture)
        return texture
    }

    private static func scale(_ frame: CVPixelBuffer, into small: CVPixelBuffer) throws -> CVPixelBuffer {
        try frame.withPixels(.readOnly) { from in
            try small.withPixels([]) { to in
                var from = from, to = to
                guard vImageScale_ARGB8888(&from, &to, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { throw CocoaError(.fileWriteUnknown) }
            }
        }
        return small
    }
}

// A clip's colours, as the numbers video files use for them, or 2 where it doesn't say.
struct FrameColors {
    let primaries: Int
    let transfer: Int
    let matrix: Int

    // Read from its first frame, since the decoder picks colours for a clip that names none, and frames have to be turned
    // back into the same ones.
    init(of video: AVAssetTrack, in asset: AVAsset) throws {
        let (reader, output) = try CoveredClip.reader(of: video, in: asset)
        defer { reader.cancelReading() }
        guard let sample = output.copyNextSampleBuffer(), let frame = CMSampleBufferGetImageBuffer(sample) else {
            throw reader.error ?? CocoaError(.fileReadCorruptFile)
        }
        func value(_ key: CFString) -> CFString { (CVBufferCopyAttachment(frame, key, nil) as? String ?? "") as CFString }
        primaries = Int(CVColorPrimariesGetIntegerCodePointForString(value(kCVImageBufferColorPrimariesKey)))
        transfer = Int(CVTransferFunctionGetIntegerCodePointForString(value(kCVImageBufferTransferFunctionKey)))
        matrix = Int(CVYCbCrMatrixGetIntegerCodePointForString(value(kCVImageBufferYCbCrMatrixKey)))
    }
}

// A named pipe that FFmpeg reads as a Matroska file of uncompressed video, which keeps each frame's own time.
final class FramePipe: @unchecked Sendable {
    // FFmpeg isn't reading any more.
    struct Closed: Error {}

    // FFmpeg needs a frame of every clip before it starts on the first. This many blank ones come before a clip's own,
    // so later clips needn't be decoded yet. `EncodeJob` cuts them off again.
    static let blanks = 1

    // Once it's open and FFmpeg has its header.
    private(set) var isReady = false
    private let url: URL
    private var descriptor: Int32 = -1
    private var width = 0, height = 0
    private var planes = Data()
    private var conversion = vImage_ARGBToYpCbCr()

    init(_ url: URL) throws {
        self.url = url
        guard mkfifo(url.path, 0o600) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    deinit {
        close()
    }

    // Waits for FFmpeg to open its end.
    func open(unless stop: CancelFlag) throws {
        while true {
            guard !stop.isSet else { throw Closed() }
            // Without O_NONBLOCK this would wait forever for an FFmpeg that never starts reading.
            descriptor = Darwin.open(url.path, O_WRONLY | O_NONBLOCK | O_CLOEXEC)
            if descriptor >= 0 { break }
            guard errno == ENXIO || errno == EINTR else { throw errno == ENOENT ? Closed() : POSIXError(.init(rawValue: errno) ?? .EIO) }
            Thread.sleep(forTimeInterval: 0.005)
        }
        _ = fcntl(descriptor, F_SETFL, 0)
        // Writing to a pipe nobody reads would end the app otherwise.
        _ = fcntl(descriptor, F_SETNOSIGPIPE, 1)
    }

    func close() {
        guard descriptor >= 0 else { return }
        Darwin.close(descriptor)
        descriptor = -1
    }

    // The file's header and a blank frame.
    func begin(width: Int, height: Int, colors: FrameColors) throws {
        (self.width, self.height) = (width, height)
        let (kr, kb): (Float, Float) = switch colors.matrix {
        case 5, 6: (0.299, 0.114)
        case 9: (0.2627, 0.0593)
        default: (0.2126, 0.0722)
        }
        let kg = 1 - kr - kb
        var matrix = vImage_ARGBToYpCbCrMatrix(R_Yp: kr, G_Yp: kg, B_Yp: kb, R_Cb: -kr / (2 * (1 - kb)), G_Cb: -kg / (2 * (1 - kb)),
                                               B_Cb_R_Cr: 0.5, G_Cr: -kg / (2 * (1 - kr)), B_Cr: -kb / (2 * (1 - kr)))
        var range = vImage_YpCbCrPixelRange(Yp_bias: 16, CbCr_bias: 128, YpRangeMax: 235, CbCrRangeMax: 240, YpMax: 235, YpMin: 16,
                                            CbCrMax: 240, CbCrMin: 16)
        guard vImageConvert_ARGBToYpCbCr_GenerateConversion(&matrix, &range, &conversion, kvImageARGB8888, kvImage420Yp8_Cb8_Cr8,
                                                            vImage_Flags(kvImageNoFlags)) == kvImageNoError else { throw CocoaError(.fileWriteUnknown) }

        let color = [(0x55B1, colors.matrix), (0x55BA, colors.transfer), (0x55BB, colors.primaries), (0x55B9, 1)]
        let video = Self.element(0xB0, width) + Self.element(0xBA, height) + Self.element(0x2EB524, Data("I420".utf8))
            + Self.element(0x55B0, color.reduce(Data()) { $0 + Self.element($1.0, $1.1) })
        let track = Self.element(0xD7, 1) + Self.element(0x73C5, 1) + Self.element(0x83, 1) + Self.element(0x86, Data("V_UNCOMPRESSED".utf8))
            + Self.element(0xE0, video)
        let name = Data("Screen Stitch".utf8)
        try write(Self.element(0x1A45DFA3, Self.element(0x4282, Data("matroska".utf8)) + Self.element(0x4287, 4) + Self.element(0x4285, 2))
            // A segment of unknown length, with times in nanoseconds.
            + Data([0x18, 0x53, 0x80, 0x67, 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
            + Self.element(0x1549A966, Self.element(0x2AD7B1, 1) + Self.element(0x4D80, name) + Self.element(0x5741, name))
            + Self.element(0x1654AE6B, Self.element(0xAE, track)))
        planes = Data(count: width * height * 3 / 2)
        for _ in 0..<Self.blanks {
            try sendPlanes(at: 0, for: 0)
        }
        isReady = true
    }

    func send(_ frame: CVPixelBuffer, at time: CMTime, for duration: CMTime) throws {
        let (width, height) = (width, height)
        try planes.withUnsafeMutableBytes { bytes in
            func plane(_ offset: Int, _ width: Int, _ height: Int) -> vImage_Buffer {
                vImage_Buffer(data: bytes.baseAddress! + offset, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
            }
            var luma = plane(0, width, height), blue = plane(width * height, width / 2, height / 2)
            var red = plane(width * height * 5 / 4, width / 2, height / 2)
            try frame.withPixels(.readOnly) { pixels in
                var pixels = pixels
                guard vImageConvert_ARGB8888To420Yp8_Cb8_Cr8(&pixels, &luma, &blue, &red, &conversion, [3, 2, 1, 0],
                                                             vImage_Flags(kvImageNoFlags)) == kvImageNoError else { throw CocoaError(.fileWriteUnknown) }
            }
        }
        let nanoseconds = { (time: CMTime) in time.isNumeric ? Int(max(CMTimeConvertScale(time, timescale: 1_000_000_000, method: .default).value, 0)) : 0 }
        try sendPlanes(at: nanoseconds(time), for: nanoseconds(duration))
    }

    private func sendPlanes(at time: Int, for duration: Int) throws {
        // The block comes last in the group and the cluster, so the picture can follow the rest without being copied.
        let block = Self.head(0xA1, planes.count + 4) + Data([0x81, 0, 0, 0])
        let group = (duration > 0 ? Self.element(0x9B, duration) : Data()) + block
        let cluster = Self.element(0xE7, time) + Self.head(0xA0, group.count + planes.count) + group
        try write(Self.head(0x1F43B675, cluster.count + planes.count) + cluster)
        try write(planes)
    }

    private func write(_ data: Data) throws {
        try data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress! + sent, bytes.count - sent)
                if count >= 0 {
                    sent += count
                } else if errno != EINTR {
                    throw errno == EPIPE ? Closed() : POSIXError(.init(rawValue: errno) ?? .EIO)
                }
            }
        }
    }

    // A Matroska element: its ID, its length in eight bytes, then what's in it.
    private static func head(_ id: Int, _ length: Int) -> Data {
        bytes(id).drop { $0 == 0 } + [0x01] + bytes(length).dropFirst()
    }

    private static func element(_ id: Int, _ body: Data) -> Data { head(id, body.count) + body }
    private static func element(_ id: Int, _ number: Int) -> Data { element(id, bytes(number)) }
    private static func bytes(_ number: Int) -> Data { withUnsafeBytes(of: UInt64(number).bigEndian) { Data($0) } }
}

extension CGAffineTransform {
    var isUpright: Bool { a == 1 && b == 0 && c == 0 && d == 1 }
}

extension CVPixelBuffer {
    static func bgra(width: Int, height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer)
        guard let buffer else { throw CocoaError(.fileWriteUnknown) }
        return buffer
    }

    func withPixels<T>(_ flags: CVPixelBufferLockFlags, _ work: (vImage_Buffer) throws -> T) throws -> T {
        guard CVPixelBufferLockBaseAddress(self, flags) == kCVReturnSuccess else { throw CocoaError(.fileReadUnknown) }
        defer { CVPixelBufferUnlockBaseAddress(self, flags) }
        guard let base = CVPixelBufferGetBaseAddress(self) else { throw CocoaError(.fileReadUnknown) }
        return try work(vImage_Buffer(data: base, height: vImagePixelCount(CVPixelBufferGetHeight(self)),
                                      width: vImagePixelCount(CVPixelBufferGetWidth(self)), rowBytes: CVPixelBufferGetBytesPerRow(self)))
    }

    // The frame as players show it, for a clip that's stored rotated.
    func turned(by transform: CGAffineTransform) throws -> CVPixelBuffer {
        let size = CGSize(width: CVPixelBufferGetWidth(self), height: CVPixelBufferGetHeight(self))
        let bounds = CGRect(origin: .zero, size: size).applying(transform)
        let turned = try CVPixelBuffer.bgra(width: Int(bounds.width.rounded()), height: Int(bounds.height.rounded()))
        func context(_ pixels: vImage_Buffer) -> CGContext? {
            CGContext(data: pixels.data, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8, bytesPerRow: pixels.rowBytes,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        }
        try withPixels(.readOnly) { from in
            try turned.withPixels([]) { to in
                guard let image = context(from)?.makeImage(), let canvas = context(to) else { throw CocoaError(.fileWriteUnknown) }
                // The transform counts from the top left, and CoreGraphics from the bottom.
                canvas.translateBy(x: 0, y: bounds.height)
                canvas.scaleBy(x: 1, y: -1)
                canvas.translateBy(x: -bounds.minX, y: -bounds.minY)
                canvas.concatenate(transform)
                canvas.translateBy(x: 0, y: size.height)
                canvas.scaleBy(x: 1, y: -1)
                canvas.draw(image, in: CGRect(origin: .zero, size: size))
            }
        }
        return turned
    }
}
