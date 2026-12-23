import Foundation
import Testing

@MainActor
@Suite struct PageTests {
    private let folder: TemporaryFolder

    init() throws {
        folder = try TemporaryFolder()
    }

    // Runs `body` with the page remembered in the run's own settings. It can't wait for anything, so no other suite's
    // model sees the page.
    private func remembering<T>(_ stored: Any? = nil, _ body: () throws -> T) rethrows -> T {
        StitchModel.pageDefaults = StitchModel.defaults
        StitchModel.defaults.set(stored, forKey: "page")
        defer {
            StitchModel.defaults.removeObject(forKey: "page")
            StitchModel.pageDefaults = nil
        }
        return try body()
    }

    // A model as the app makes it at launch, with the session it would bring back.
    private func launched(on stored: String?, session: SavedSession? = nil) throws -> StitchModel {
        let file = folder.file("session.json")
        try session?.save(to: file)
        let model = remembering(stored) { StitchModel() }
        model.useGlobalShortcuts = false
        model.sessionFile = file
        return model
    }

    private func session(_ items: [SavedSession.Item]) -> SavedSession {
        SavedSession(items: items, isManuallyOrdered: false, recordings: [], outputs: [])
    }

    @Test func aNewInstallOpensOnTheList() {
        #expect(remembering { StitchModel().page } == .library)
    }

    @Test func anUnreadablePageOpensOnTheList() {
        #expect(remembering("grid") { StitchModel().page } == .library)
        #expect(remembering(Data([1])) { StitchModel().page } == .library)
    }

    @Test func thePageIsRememberedAsItChanges() {
        remembering {
            let model = StitchModel()
            model.page = .stitch
            #expect(StitchModel.defaults.string(forKey: "page") == "stitch")
            #expect(StitchModel().page == .stitch)
            model.page = .library
            #expect(StitchModel().page == .library)
        }
    }

    @Test(.enabled(if: tools != nil, "needs FFmpeg"), arguments: [StitchModel.Page.library, .stitch])
    func theSessionComingBackLeavesThePage(page: StitchModel.Page) async throws {
        let take = folder.file("take.mov")
        try makeVideo(take, width: 320, height: 240)
        let model = try launched(on: page.rawValue, session: session([.clip(take)]))
        let restoring = model.restoreSession()
        #expect(model.isRestoring && model.page == page)
        await restoring?.value
        #expect(model.clips.count == 1 && model.page == page)
    }

    @Test(.enabled(if: tools != nil, "needs FFmpeg"))
    func theStitchComesBackWithNoClips() async throws {
        let model = try launched(on: "stitch", session: session([]))
        await model.restoreSession()?.value
        #expect(model.clips.isEmpty && model.page == .stitch)
        // Nor does it need a session to bring back.
        #expect(try launched(on: "stitch").page == .stitch)
    }

    @Test func videosOpenedAtLaunchShowTheStitch() throws {
        let video = folder.file("take.mov")
        try Data("take".utf8).write(to: video)
        let model = try launched(on: "library")
        #expect(model.drop([video]))
        #expect(model.page == .stitch)
    }
}
