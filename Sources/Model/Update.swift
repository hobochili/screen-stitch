import AppKit

// A different build installed where this one runs from. `build.sh --install` leaves a running copy alone so it cuts
// nothing short, and the app offers to restart into the new build.
struct Update: Equatable {
    // The commit this copy comes from.
    static let running = commit(in: Bundle.main.infoDictionary)
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    // As the About panel shows it, such as "1.0 (56)".
    static var versionLabel: String { "\(version) (\(build))" }

    // The commit build.sh stamps into a build's Info.plist. Builds from before it counted commits have the short hash
    // as their CFBundleVersion instead.
    static func commit(in info: [String: Any]?) -> String? {
        info?["ScreenStitchCommit"] as? String ?? info?["CFBundleVersion"] as? String
    }

    // What the installed build has that this one doesn't, newest first, or nil when this one isn't among its commits.
    var changes: [String]?

    // build.sh lists a build's recent commits in Changes.txt, newest first, as "<full hash> <subject>".
    init?(running: String?, installed: String?, changeList: String?) {
        guard let running, let installed, running != installed else { return nil }
        let lines = changeList?.split(separator: "\n") ?? []
        // Short hashes grow longer as the repository does, so this build's matches by prefix.
        if running.count >= 7, let index = lines.firstIndex(where: { $0.hasPrefix(running) }) {
            guard index > 0 else { return nil }
            changes = lines[..<index].map { line in String(line.drop { $0 != " " }.dropFirst()) }
        }
    }

    var tip: String {
        guard let changes else { return "Screen Stitch was updated while it was open." }
        let listed = changes.prefix(8).map { "· \($0)" }
        return (listed + (changes.count > 8 ? ["and \(changes.count - 8) more"] : [])).joined(separator: "\n")
    }
}

extension StitchModel {
    func startLookingForUpdates() {
        lookForUpdate()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.lookForUpdate() }
        }
        updateTimer?.tolerance = 2
    }

    func lookForUpdate() {
        let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
        let installed = Update.commit(in: NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")) as? [String: Any])
        let changeList = try? String(contentsOf: contents.appendingPathComponent("Resources/Changes.txt"), encoding: .utf8)
        let found = Update(running: Update.running, installed: installed, changeList: changeList)
        if found != update {
            update = found
        }
    }

    // Restarting would cut short a recording or a video being saved, so Restart to Update stays off until they end.
    var restartBlocker: String? {
        if recording.isRecording { return "Restart once you've stopped recording." }
        if isExporting { return exports.filter(\.isActive).count == 1 ? "Restart once the video is saved." : "Restart once the videos are saved." }
        return nil
    }

    // Starts a new check unless one is under way, or an update is being built.
    func checkForUpdates() {
        guard updateCheck?.isBusy != true else { return }
        let check = UpdateCheck()
        check.onInstall = { [weak self] in self?.lookForUpdate() }
        updateCheck = check
        Task { await check.check() }
    }

    func showAbout() {
        let commit = Update.running.map { String($0.prefix(7)) }
        let build = commit.map { $0 == Update.build.prefix(7) ? Update.build : "\(Update.build), \($0)" } ?? Update.build
        NSApp.orderFrontStandardAboutPanel(options: [.applicationVersion: build])
        NSApp.activate()
    }

    func restartToUpdate() {
        guard update != nil, restartBlocker == nil else { return }
        relaunch()
    }
}
