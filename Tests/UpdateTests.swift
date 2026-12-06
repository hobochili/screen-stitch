import Foundation
import Testing

@Suite struct UpdateTests {
    let changeList = """
    cccccccccccccccccccccccccccccccccccccccc Keep the bottom bar to one row
    bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb Stop redaction boxes short of the next word
    aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa Add Single Recording mode

    """

    @Test func theSameBuildIsNoUpdate() {
        #expect(Update(running: "ccccccc", installed: "ccccccc", changeList: changeList) == nil)
    }

    @Test func nothingInstalledIsNoUpdate() {
        #expect(Update(running: "ccccccc", installed: nil, changeList: nil) == nil)
    }

    @Test func listsTheCommitsSinceTheRunningOne() {
        let update = Update(running: "aaaaaaa", installed: "ccccccc", changeList: changeList)
        #expect(update?.changes == ["Keep the bottom bar to one row", "Stop redaction boxes short of the next word"])
        #expect(update?.tip == "· Keep the bottom bar to one row\n· Stop redaction boxes short of the next word")
    }

    // Git lengthens short hashes as a repository grows.
    @Test func aLongerHashOfTheSameCommitIsNoUpdate() {
        #expect(Update(running: "ccccccc", installed: "cccccccc", changeList: changeList) == nil)
    }

    // An older build, or one from a commit too far back for Changes.txt.
    @Test func aBuildNotListedIsStillAnUpdate() {
        let update = Update(running: "ddddddd", installed: "ccccccc", changeList: changeList)
        #expect(update != nil)
        #expect(update?.changes == nil)
        #expect(update?.tip == "Screen Stitch was updated while it was open.")
    }

    // Built outside git, the version is 1, which mustn't match a hash that starts with it.
    @Test func aVersionThatIsntAHashMatchesNothing() {
        let update = Update(running: "1", installed: "ccccccc", changeList: "1111111111111111111111111111111111111111 Old\n")
        #expect(update?.changes == nil)
    }

    // Builds that count commits keep the hash in a key of its own. Older ones had it as the build number.
    @Test func theCommitComesFromItsOwnKeyOrTheBuildNumber() {
        #expect(Update.commit(in: ["CFBundleVersion": "56", "ScreenStitchCommit": "cccccccccc"]) == "cccccccccc")
        #expect(Update.commit(in: ["CFBundleVersion": "ccccccc"]) == "ccccccc")
        #expect(Update.commit(in: nil) == nil)
    }

    @Test func aLongListIsCutShort() {
        let lines = (1...12).map { "\(String(repeating: "\($0 % 10)", count: 40)) Change \($0)" } + ["eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee Running"]
        let update = Update(running: "eeeeeee", installed: "1111111", changeList: lines.joined(separator: "\n"))
        #expect(update?.changes?.count == 12)
        #expect(update?.tip.split(separator: "\n").last == "and 4 more")
    }
}
