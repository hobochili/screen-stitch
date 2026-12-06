import Foundation
import Testing

// Check for Updates against a clone of a throwaway origin, whose build.sh stands in for the real one.
@MainActor @Suite(.serialized) struct UpdateCheckTests {
    private let folder: TemporaryFolder
    private let origin: URL
    private let checkout: URL
    private let apps: URL

    init() throws {
        folder = try TemporaryFolder()
        origin = folder.file("origin")
        checkout = folder.file("checkout")
        apps = folder.file("Applications")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        try git("init", "--quiet", "-b", "main", origin.path, in: folder.url)
        try commit("Add build.sh", "build.sh", "echo \"Building $(git rev-parse --short HEAD)\"\necho built > \"$2/installed\"\n")
        try git("clone", "--quiet", origin.path, checkout.path, in: folder.url)
    }

    // Your own config, such as commit signing, stays out of it.
    @discardableResult
    private func git(_ arguments: String..., in folder: URL) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "user.name=Test", "-c", "user.email=test@example.com"] + arguments
        process.currentDirectoryURL = folder
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        process.environment = environment
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "git \(arguments.joined(separator: " ")): \(output)")
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func commit(_ subject: String, _ file: String = "notes.txt", _ contents: String? = nil, in repo: URL? = nil) throws {
        let repo = repo ?? origin
        let url = repo.appendingPathComponent(file)
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try (contents ?? old + subject + "\n").write(to: url, atomically: true, encoding: .utf8)
        try git("add", file, in: repo)
        try git("commit", "--quiet", "-m", subject, in: repo)
    }

    private func head(_ repo: URL) throws -> String {
        try git("rev-parse", "HEAD", in: repo)
    }

    // Checks as a copy built from the checkout as it is now would.
    private func checked() async throws -> UpdateCheck {
        let check = UpdateCheck(source: checkout, installedCommit: try head(checkout), apps: apps)
        await check.check()
        return check
    }

    private var built: Bool { FileManager.default.fileExists(atPath: apps.appendingPathComponent("installed").path) }

    @Test func aCheckoutBehindMainPullsAndBuildsIt() async throws {
        try commit("Fix the footer")
        try commit("Add a magnifier")
        let check = try await checked()
        var installs = 0
        check.onInstall = { installs += 1 }
        #expect(check.state == .available)
        #expect(check.incoming == ["Add a magnifier", "Fix the footer"])

        await check.update()
        #expect(check.state == .installed)
        #expect(try head(checkout) == head(origin))
        #expect(built)
        #expect(installs == 1)
        #expect(check.log.contains("Building \(try head(origin).prefix(7))"))
    }

    @Test func nothingNewIsUpToDate() async throws {
        let check = try await checked()
        #expect(check.state == .upToDate)
        #expect(check.incoming.isEmpty)
    }

    // A checkout pulled by hand but not built yet still has an update, which needs only building.
    @Test func itComparesTheInstalledBuildNotTheCheckout() async throws {
        let installed = try head(checkout)
        try commit("Add a magnifier")
        try git("pull", "--quiet", "--ff-only", in: checkout)
        let check = UpdateCheck(source: checkout, installedCommit: installed, apps: apps)
        await check.check()
        #expect(check.incoming == ["Add a magnifier"])
        await check.update()
        #expect(check.state == .installed)
        #expect(built)
    }

    @Test func uncommittedChangesLeaveTheCheckoutAlone() async throws {
        try commit("Add a magnifier")
        let before = try head(checkout)
        try "edited\n".write(to: checkout.appendingPathComponent("build.sh"), atomically: true, encoding: .utf8)
        let check = try await checked()
        #expect(check.state == .blocked("\(abbreviatedPath(checkout)) has changes that aren't committed, so it's left as it is. Commit or stash them, then check again."))
        #expect(check.incoming == ["Add a magnifier"])
        await check.update()
        #expect(try head(checkout) == before)
        #expect(try String(contentsOf: checkout.appendingPathComponent("build.sh"), encoding: .utf8) == "edited\n")
        #expect(!built)
    }

    // A new file of its own would be built in, since build.sh builds every source file there.
    @Test func aNewFileLeavesTheCheckoutAlone() async throws {
        try commit("Add a magnifier")
        try "new\n".write(to: checkout.appendingPathComponent("Draft.swift"), atomically: true, encoding: .utf8)
        let check = try await checked()
        guard case let .blocked(reason) = check.state else { Issue.record("\(check.state)"); return }
        #expect(reason.contains("changes that aren't committed"))
    }

    @Test func anotherBranchLeavesTheCheckoutAlone() async throws {
        try commit("Add a magnifier")
        try git("switch", "--quiet", "-c", "magnifier", in: checkout)
        let check = try await checked()
        #expect(check.state == .blocked("\(abbreviatedPath(checkout)) is on the branch magnifier, not main, so it's left as it is. Switch it to main, then check again."))
    }

    @Test func commitsOfItsOwnLeaveTheCheckoutAlone() async throws {
        try commit("Add a magnifier")
        try commit("Try something", in: checkout)
        let check = UpdateCheck(source: checkout, installedCommit: try git("rev-parse", "HEAD~1", in: checkout), apps: apps)
        await check.check()
        guard case let .blocked(reason) = check.state else { Issue.record("\(check.state)"); return }
        #expect(reason.contains("commits that aren't on origin's main"))
        #expect(check.incoming == ["Add a magnifier"])
    }

    // build.sh empties the checkout's build folder, so a copy running from there would be pulled out from under itself.
    @Test func aCopyRunningFromTheCheckoutIsntRebuiltThere() async throws {
        try commit("Add a magnifier")
        let check = UpdateCheck(source: checkout, installedCommit: try head(checkout), apps: checkout.appendingPathComponent("build"))
        await check.check()
        guard case let .blocked(reason) = check.state else { Issue.record("\(check.state)"); return }
        #expect(reason.hasPrefix("This copy runs from inside"))
    }

    @Test func aMovedCheckoutSaysSo() async throws {
        let check = UpdateCheck(source: folder.file("gone"), installedCommit: nil, apps: apps)
        await check.check()
        guard case let .failed(_, reason) = check.state else { Issue.record("\(check.state)"); return }
        #expect(reason.contains("isn't there anymore"))
    }

    @Test func aCopyNotBuiltFromACheckoutSaysSo() async throws {
        let check = UpdateCheck(source: nil, installedCommit: nil, apps: apps)
        await check.check()
        guard case let .failed(_, reason) = check.state else { Issue.record("\(check.state)"); return }
        #expect(reason.contains("doesn't know which folder it was built from"))
    }

    @Test func anUnreachableOriginSaysSoWithGitsOwnWords() async throws {
        try git("remote", "set-url", "origin", folder.file("offline").path, in: checkout)
        let check = try await checked()
        #expect(check.state == .failed(title: "Couldn't check for updates",
                                       reason: "Couldn't fetch main from origin. Check that you're online, then try again."))
        #expect(check.log.contains("offline"))
    }

    @Test func aFailedBuildShowsItsLogAndInstallsNothing() async throws {
        try commit("Break the build", "build.sh", "echo 'Sources/App/Broken.swift:1:1: error: oops'\nexit 1\n")
        let check = try await checked()
        var installs = 0
        check.onInstall = { installs += 1 }
        await check.update()
        #expect(check.state == .buildFailed)
        #expect(check.log.contains("error: oops"))
        #expect(check.showsLog)
        #expect(!built)
        #expect(installs == 0)
    }

    @Test func aCopyReadsWhereItWasBuiltFrom() throws {
        let app = apps.appendingPathComponent("Screen Stitch.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let info: NSDictionary = ["CFBundleIdentifier": "local.screen-stitch.tests", "CFBundleVersion": "56",
                                  "ScreenStitchCommit": "abcdef1234", "ScreenStitchSource": checkout.path]
        try info.write(to: app.appendingPathComponent("Contents/Info.plist"))
        let check = UpdateCheck(bundle: try #require(Bundle(url: app)))
        #expect(check.source?.path == checkout.path)
        #expect(check.installedCommit == "abcdef1234")
        #expect(check.apps.standardizedFileURL == apps.standardizedFileURL)
    }
}
