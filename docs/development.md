# Development

[Building](#building) · [Versioning](#versioning) · [Updating](#updating) · [Signing](#signing) · [Tests](#tests) ·
[Checking the UI](#checking-the-ui) · [Hidden settings](#hidden-settings) · [Code layout](#code-layout)

## Building

```sh
./build.sh                          # → build/Screen Stitch.app
./build.sh --install                # also installs it into ~/Applications, where a running copy offers Restart to Update
./build.sh --install /Applications  # or into another folder
```

Building needs only the Command Line Tools (`xcode-select --install`), not Xcode. `build.sh` compiles every file in
`Sources/` with `swiftc` and draws the app icon with `make-icon.swift`. It also stamps the [version](#versioning) into the
app's `Info.plist`, and lists the recent commits in `Contents/Resources/Changes.txt`.

## Versioning

The version is a marketing version and a build number, such as **1.0 (56)**. The About panel and Settings show it.

- **Build number** (`CFBundleVersion`): the number of commits up to the one built (`git rev-list --count HEAD`), so it
  goes up with every commit on main and needs no bumping. A build from a branch counts the branch's commits too, so two
  builds can share a number. The commit tells them apart.
- **Commit** (`ScreenStitchCommit`): the full hash, shown after the build number in the About panel. Restart to Update
  compares it.
- **Source** (`ScreenStitchSource`): the checkout the build came from, where Check for Updates works.
- **Marketing version** (`CFBundleShortVersionString`): changed by hand, for a release worth naming. Set it in
  `Info.plist` and commit that:

  ```sh
  plutil -replace CFBundleShortVersionString -string 1.1 Info.plist
  git commit -m "Call it 1.1" Info.plist
  ```

  The build number keeps counting from where it was.

## Updating

A running copy checks every few seconds whether the build where it runs from comes from a different commit. If so, it
offers **Restart to Update** in its window's toolbar and the Screen Stitch menu, and the button's tooltip lists the
commits since its own.

**Screen Stitch › Check for Updates…** fetches `main` from `origin` into the source checkout and lists the commits the
installed build doesn't have. **Update** fast-forwards the checkout to `origin/main`, then runs `./build.sh --install`
into the folder the app runs from, and Restart to Update takes over. If the build fails, the window shows its log, and
nothing is installed.

It leaves the checkout as it is, and says why, if the checkout isn't on `main`, has uncommitted changes or untracked
files, or has commits that aren't on `origin/main`. If you move the checkout, run `./build.sh --install` once from its
new place, and Check for Updates uses that from then on.

> [!NOTE]
> The Command Line Tools don't include the SwiftUI macro plugin, so the code avoids `@State` and keeps view state on the
> `@Observable` model.

## Signing

By default `build.sh` signs the app ad hoc. That works, but macOS ties the Screen Recording, Accessibility and
microphone permissions to the signature, so it asks for them again after every rebuild. To avoid that, run
`./make-signing-cert.sh`. It adds a self-signed "Screen Stitch Local Signing" certificate to your login keychain, and
`build.sh` signs with it from then on, so rebuilds keep their permissions.

When you run `./build.sh --install` from a terminal and the certificate is missing, it offers to run that script for
you. If you say no, it records that in `.no-signing-cert` and doesn't ask again. Delete that file to be asked again, or
run `./make-signing-cert.sh` any time.

The app isn't notarized, so a copy built on one Mac and moved to another is blocked the first time it opens. Allow it
in System Settings › Privacy & Security with **Open Anyway**, or build it on that Mac instead.

## Tests

```sh
./test.sh                   # every test except the ones that record the screen
./test.sh --filter Combine  # arguments go to the test runner
./test.sh --capture         # only the tests that record the screen
```

SwiftPM is broken in some Command Line Tools installs, so `test.sh` builds the test runner with `swiftc` and the
Tools' own copy of Swift Testing. Tests that need FFmpeg make their own sample clips with it, and they're skipped if it
isn't installed.

`--capture` runs the tests that record the real screen with ScreenCaptureKit. These need Screen Recording permission, so
the runner is wrapped as an app signed like Screen Stitch and inherits the installed app's permission. That means you
need the [signing certificate](#signing) and an installed Screen Stitch that's allowed to record. Test windows flash up
while the tests run, so leave the Mac alone for about 10 seconds. Agents [ask first](../AGENTS.md#leave-the-mac-alone),
every time. Each test's clip is kept in `build/tests/capture`.

## Timing the text search

```sh
./bench.sh                                   # three made-up clips: typing, scrolling and idle
./bench.sh cases.json                        # your own: [{"name": "chat", "video": "/path/clip.mov", "texts": ["4242"]}]
./bench.sh --against build/bench/1ff53e2     # also checks every place that commit found is still covered
```

`bench.sh` builds the search optimized, as the app is, and times it on each clip with Vision warmed up. For each pass it
prints the worker time, the frames read and every kind of Vision request with its seconds, then where the rest of the
workers' time went. What each search found goes to `build/bench/<commit>`, so a speed-up can be checked against the
commit before it for any place it no longer covers. Other work on the Mac slows Vision a lot, so compare the counts as
well as the seconds.

## Checking the UI

Agents working on Screen Stitch usually can't capture the screen, and the installed copy holds someone's real session.
There are two ways to see a change, and both keep to [Leave the Mac alone](../AGENTS.md#leave-the-mac-alone).

**Render it offscreen** for how it looks. Copy `Sources/*/*.swift` to a scratch folder, strip `@main` from
`ScreenStitchApp.swift`, and build them once as a library:

```sh
swiftc -swift-version 5 -parse-as-library -target arm64-apple-macos15.0 -enable-testing \
  -module-name SS -emit-library -emit-module *.swift
```

That can take a few minutes. A render file with `@testable import SS` then builds in seconds. In it:

- Isolate the model before making one: give `StitchModel.defaults` its own suite, and set `SavedSession.defaultFile`,
  `StitchModel.hiddenTextDefaults`, `StitchModel.pageDefaults` and `TextSearch.cacheFolder` to `nil`. Call
  `NSApp.setActivationPolicy(.prohibited)`. Remove the suite's `~/Library/Preferences/<suite>.plist` at the end.
- For the whole window, toolbar and all, put the view in an `NSHostingController` with `sceneBridgingOptions =
  [.toolbars, .title]`, make it a titled window's content view controller, and draw its frame view
  (`window.contentView?.superview`) with `cacheDisplay`. The title bar's material comes out clear, so draw the picture
  over `windowBackgroundColor`.
- Don't order the window in. It draws the same without, and `onAppear` and `task` still run once the run loop turns.
- If something only works in a window that's ordered in, subclass `NSWindow` to return the frame it's given from
  `constrainFrameRect(_:to:)`, and set `ignoresMouseEvents`. Set the origin far off screen after creating the window,
  since creating a titled one puts it on a display without calling the override. Use `orderBack(nil)`, then read its
  bounds with `CGWindowListCopyWindowInfo`. They're empty for a moment. Order it out at once if they touch a display.
  An alpha of 0 doesn't stop a window swallowing clicks. Popovers and sheets are windows of their own and need the same.
- Prominent buttons draw grey unless the window is key. Subclass `NSWindow` to return true from `isKeyWindow` and
  `isMainWindow`, and set `.environment(\.controlActiveState, .key)`. The selected segment of a segmented picker still
  draws blank.
- Run the render with `CFFIXED_USER_HOME` set to a scratch folder, so lists that read the recordings and screenshots
  folders don't show real files.
- Clicks sent within the process don't route like real ones: SwiftUI's ancestor tap gestures fire too. Trust a render for
  looks and AppKit hit-testing, not for SwiftUI gestures.

**Drive a trial copy** for real clicks and drags. It takes over the screen and the mouse, so ask first, every time. Copy
the built app, give the copy its own bundle ID (`plutil`, then `codesign --force --sign -`), and run it with
`CFFIXED_USER_HOME` set to a scratch folder and `-useGlobalShortcuts NO`, so it never shares a session, defaults or
shortcuts with the installed copy. Remove `~/Library/Preferences/<trial id>.plist` afterwards, since cfprefsd ignores
the fake home.

Other apps' windows may cover the trial copy. Before posting a synthetic mouse event, raise its window with AppleScript,
then check with `CGWindowListCopyWindowInfo` that the topmost window at every press and release point is the trial
copy's. Stop if it isn't. Real clicks can't run while the screen is locked.

## Hidden settings

- **Dog intro:** every saved video opens on a cartoon puppy for two seconds. It's off. Turn it on with
  `defaults write local.screen-stitch dogIntro -bool true`, or off again with
  `defaults delete local.screen-stitch dogIntro`, then quit and reopen Screen Stitch.

## Code layout

| Folder | What's in it |
| :--- | :--- |
| `Sources/App` | The app, its menus, the app delegate and the command line |
| `Sources/Model` | The session (`StitchModel`), clips and formatting |
| `Sources/Recording` | The recording flow from picking to stopping, ScreenCaptureKit, shortcuts and everything drawn on screen |
| `Sources/Video` | Finding FFmpeg, reading clips, finding and covering text, drawing title cards and building the command that combines them |
| `Sources/Views` | The SwiftUI windows and sheets |
| `Tests` | Swift Testing suites, run with `test.sh` |
