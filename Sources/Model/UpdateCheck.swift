import Foundation

// Check for Updates: fetches main into the checkout this copy was built from and lists what it would bring. Updating
// pulls it and runs build.sh --install, which leaves the new build for Restart to Update. A checkout with work of its own
// is left as it is.
@MainActor
@Observable
final class UpdateCheck {
    enum State: Equatable {
        case checking
        // Main has nothing the installed build lacks.
        case upToDate
        // `incoming` lists what main brings.
        case available
        // Main brings `incoming`, but the checkout can't take it as it is, for this reason.
        case blocked(String)
        case failed(title: String, reason: String)
        case pulling
        case building
        // The new build is installed, waiting for Restart to Update.
        case installed
        case buildFailed
    }

    // The checkout build.sh ran in, the commit of the build installed where this copy runs, and the folder it's in.
    let source: URL?
    let installedCommit: String?
    let apps: URL
    private(set) var state = State.checking
    // The subjects of the commits main brings, newest first.
    private(set) var incoming: [String] = []
    // What git or build.sh printed, for a failure or a build under way.
    private(set) var log = ""
    var showsLog = false
    @ObservationIgnored var fetchTimeout = 60.0
    @ObservationIgnored var onInstall: () -> Void = {}

    init(source: URL?, installedCommit: String?, apps: URL) {
        self.source = source
        self.installedCommit = installedCommit
        self.apps = apps
    }

    // For the running copy, from the build installed where it runs, which may be newer than it.
    convenience init(bundle: Bundle = .main) {
        let installed = NSDictionary(contentsOf: bundle.bundleURL.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
        let source = installed?["ScreenStitchSource"] as? String ?? bundle.object(forInfoDictionaryKey: "ScreenStitchSource") as? String
        self.init(source: source.map { URL(fileURLWithPath: $0, isDirectory: true) },
                  installedCommit: Update.commit(in: installed) ?? Update.commit(in: bundle.infoDictionary),
                  apps: bundle.bundleURL.deletingLastPathComponent())
    }

    var isBusy: Bool { [.checking, .pulling, .building].contains(state) }
    private var name: String { source.map(abbreviatedPath) ?? "" }

    func check() async {
        state = .checking
        incoming = []
        log = ""
        guard let source else {
            return fail("Couldn't check for updates", "This copy doesn't know which folder it was built from. Build it once "
                + "more with ./build.sh --install, and Check for Updates will use that folder.")
        }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isFolder), isFolder.boolValue else {
            return fail("Couldn't check for updates", "Screen Stitch was built from \(name), which isn't there anymore. If you "
                + "moved it, run ./build.sh --install in its new place, and Check for Updates will use that.")
        }
        guard await git("rev-parse", "--git-dir").status == 0 else {
            return fail("Couldn't check for updates", "\(name) isn't a git checkout anymore.")
        }
        guard await git("remote", "get-url", "origin").status == 0 else {
            return fail("Couldn't check for updates", "\(name) has no remote called origin to fetch updates from.")
        }
        let fetch = await run("/usr/bin/git", ["fetch", "--quiet", "origin", "+refs/heads/main:refs/remotes/origin/main"],
                              timeout: fetchTimeout)
        guard fetch.status == 0 else {
            log = fetch.output
            return fail("Couldn't check for updates", "Couldn't fetch main from origin. Check that you're online, then try again.")
        }
        // Since the installed build, which needn't be where the checkout is.
        var base = "HEAD"
        if let installedCommit, await git("cat-file", "-e", "\(installedCommit)^{commit}").status == 0 {
            base = installedCommit
        }
        incoming = await git("log", "--format=%s", "\(base)..origin/main").output.split(separator: "\n").map(String.init)
        guard !incoming.isEmpty else {
            state = .upToDate
            return
        }
        state = await problem().map(State.blocked) ?? .available
    }

    func update() async {
        guard state == .available else { return }
        if let problem = await problem() {
            state = .blocked(problem)
            return
        }
        log = ""
        state = .pulling
        let pull = await git("merge", "--ff-only", "--quiet", "origin/main")
        guard pull.status == 0 else {
            log = pull.output
            return fail("Couldn't update", "Couldn't bring main's new commits into \(name).")
        }
        state = .building
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("screen-stitch-update-\(UUID().uuidString).log")
        let following = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                self?.log = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
            }
        }
        let build = await run("/bin/bash", ["./build.sh", "--install", apps.path], output: output)
        following.cancel()
        log = build.output
        try? FileManager.default.removeItem(at: output)
        guard build.status == 0 else {
            showsLog = true
            state = .buildFailed
            return
        }
        onInstall()
        state = .installed
    }

    // Why the checkout can't take main's new commits and be built, if it can't.
    private func problem() async -> String? {
        if let source, apps.resolvingSymlinksInPath().path.hasPrefix(source.resolvingSymlinksInPath().path + "/") {
            return "This copy runs from inside \(name), and building there replaces it. Install it with ./build.sh "
                + "--install, then check for updates from that copy."
        }
        let branch = await git("symbolic-ref", "--quiet", "--short", "HEAD")
        guard branch.status == 0 else {
            return "\(name) isn't on a branch, so it's left as it is. Switch it to main, then check again."
        }
        let current = branch.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard current == "main" else {
            return "\(name) is on the branch \(current), not main, so it's left as it is. Switch it to main, then check again."
        }
        let status = await git("status", "--porcelain")
        guard status.status == 0, status.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "\(name) has changes that aren't committed, so it's left as it is. Commit or stash them, then check again."
        }
        guard await git("merge-base", "--is-ancestor", "HEAD", "origin/main").status == 0 else {
            return "\(name) has commits that aren't on origin's main, so it's left as it is. Push them or move them off main, "
                + "then check again."
        }
        return nil
    }

    private func fail(_ title: String, _ reason: String) {
        state = .failed(title: title, reason: reason)
    }

    private func git(_ arguments: String...) async -> (status: Int32, output: String) {
        await run("/usr/bin/git", arguments)
    }

    private func run(_ executable: String, _ arguments: [String], timeout: Double? = nil, output: URL? = nil) async
        -> (status: Int32, output: String) {
        guard let source else { return (-1, "") }
        return await Self.run(executable, arguments, in: source, timeout: timeout, output: output)
    }

    // What it prints, out and error together, goes to a file rather than a pipe, which a process it leaves running could
    // hold open.
    nonisolated static func run(_ executable: String, _ arguments: [String], in folder: URL, timeout: Double? = nil,
                                output: URL? = nil) async -> (status: Int32, output: String) {
        let file = output ?? FileManager.default.temporaryDirectory.appendingPathComponent("screen-stitch-\(UUID().uuidString).log")
        guard FileManager.default.createFile(atPath: file.path, contents: nil), let handle = try? FileHandle(forWritingTo: file) else {
            return (-1, "Couldn't write to \(file.path).")
        }
        defer {
            try? handle.close()
            if output == nil {
                try? FileManager.default.removeItem(at: file)
            }
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        var environment = ProcessInfo.processInfo.environment
        // Git run from a hook would otherwise work on that hook's repository.
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"] {
            environment[key] = nil
        }
        // Fails instead of waiting for a password no one can type.
        environment["GIT_TERMINAL_PROMPT"] = "0"
        // An app opened from the Finder has only the system's own PATH.
        environment["PATH"] = (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin") + ":/opt/homebrew/bin:/usr/local/bin"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = handle
        let status = await withCheckedContinuation { (finished: CheckedContinuation<Int32, Never>) in
            process.terminationHandler = { finished.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                try? handle.write(contentsOf: Data("Couldn't run \(executable): \(error.localizedDescription)".utf8))
                finished.resume(returning: -1)
                return
            }
            if let timeout {
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [process] in
                    if process.isRunning { process.terminate() }
                }
            }
        }
        return (status, (try? String(contentsOf: file, encoding: .utf8)) ?? "")
    }
}
