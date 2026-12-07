import AppKit
import Testing

@MainActor
@Suite struct ClipDragTests {
    private let folder: TemporaryFolder
    private let model = StitchModel()

    init() throws {
        folder = try TemporaryFolder()
    }

    private func clip(_ name: String) throws -> Clip {
        let url = folder.file(name)
        try Data(name.utf8).write(to: url)
        return Clip(url: url, date: Date(timeIntervalSince1970: 0), duration: 5, width: 1920, height: 1080, videoStream: 0,
                    audioStreams: 0, fileSize: 0)
    }

    private func names(_ clips: [Clip]) -> [String] {
        clips.map(\.name)
    }

    @Test func draggingASelectedClipTakesTheSelectionInListOrder() throws {
        let first = try clip("one.mov"), second = try clip("two.mov"), third = try clip("three.mov")
        let card = TitleCard(text: "After…")
        model.items = [.clip(first), .clip(second), .card(card), .clip(third)]
        model.selection = [third.id, card.id, first.id]
        #expect(names(model.clipsToDrag(third)) == ["one.mov", "three.mov"])
        // A clip outside the selection goes alone.
        #expect(names(model.clipsToDrag(second)) == ["two.mov"])
    }

    @Test func clipsWhoseFilesHaveGoneStayBehind() throws {
        let first = try clip("one.mov"), second = try clip("two.mov")
        model.items = [.clip(first), .clip(second)]
        model.selection = [first.id, second.id]
        try FileManager.default.removeItem(at: first.url)
        #expect(names(model.clipsToDrag(second)) == ["two.mov"])
        #expect(model.clipsToDrag(first).map(\.name) == ["two.mov"])
        try FileManager.default.removeItem(at: second.url)
        #expect(model.clipsToDrag(second).isEmpty)
    }

    @Test func aClipWithRedactionsIsMarkedAsNotRedactedWhenDragged() throws {
        let plain = try clip("plain.mov"), boxed = try clip("boxed.mov")
        model.items = [.clip(plain), .clip(boxed)]
        model.redactsText = false
        model.drawBox(CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.2), in: boxed)
        #expect(!model.coversSomething(in: plain))
        #expect(model.coversSomething(in: boxed))
        // Text to redact counts while the search hasn't been through the clip, and not once Redact Text is off.
        model.hiddenText = [HiddenTextEntry(text: "4242")]
        #expect(!model.coversSomething(in: plain))
        model.redactsText = true
        #expect(model.coversSomething(in: plain))
        model.hiddenText = [HiddenTextEntry(text: "4242", isOn: false)]
        #expect(!model.coversSomething(in: plain))
    }

    @Test func aDraggedFileIsCaptionedOnlyWhenAsked() {
        let urls = [URL(fileURLWithPath: "/tmp/a.mov"), URL(fileURLWithPath: "/tmp/b.mov")]
        let picture = NSImage(size: CGSize(width: 1920, height: 1080))
        let items = NSDraggingItem.files(urls, from: CGPoint(x: 100, y: 100)) { _ in picture } caption: { url in
            url.lastPathComponent == "b.mov" ? "Not redacted" : nil
        }
        #expect(items.map { ($0.item as? NSURL)?.lastPathComponent } == ["a.mov", "b.mov"])
        #expect(items.map(\.draggingFrame.size) == [CGSize(width: 96, height: 54), CGSize(width: 96, height: 54)])
        // A captioned picture is drawn anew at the size it's dragged at.
        #expect(items[0].imageComponents?.first?.contents as? NSImage === picture)
        #expect((items[1].imageComponents?.first?.contents as? NSImage).map { $0 !== picture && $0.size == CGSize(width: 96, height: 54) } == true)
    }
}
