# Screen Stitch

A small macOS app for getting a screenshot or a screen recording into Slack, a support form or a message fast, with
anything private covered. Several takes can be stitched into one small MP4. People use it for demos and bug reports,
often many times a day, so speed and calm matter more than features.

Start with [README.md](README.md). [docs/guide.md](docs/guide.md) describes everything a user sees,
[docs/how-it-works.md](docs/how-it-works.md) covers ordering and encoding, and
[docs/development.md](docs/development.md) covers building, signing, tests, checking the UI and the code layout.

## Core workflows

Judge every change by these. Each should get faster or calmer, never slower.

1. **One screenshot.** Press the screenshot shortcut, take an area or a window, maybe click words to redact them, then
   copy it, save it or drag it into Slack.
2. **One recording.** Record a window or an area and stop. It's compressed to an MP4, ready to drag into a form or a
   message.
3. **A video in takes.** Record several clips, redact text (Redact Text, clicked words, drawn boxes), put them in order
   and combine them into one video.
4. **Videos you already have.** Add or drop existing clips and stitch them. Rare, but keep it working.

## Design principles

- **Feel native.** Follow Apple's Human Interface Guidelines. Use system controls, symbols, colors and materials before
  custom ones, and check light and dark.
- **One pattern per job.** Lists, rows, cards, buttons and actions look and behave the same everywhere: the same row
  layout, buttons in the same order, and the same meaning for a click, double-click, drag and right-click.
- **Fewer surfaces.** Each file shows in one place. Before adding a panel, bar, sheet or button, fold it into one that's
  already there.
- **Progressive disclosure.** Show the likely next step. Leave the rest to menus, right-click menus and Settings.
- **Quiet copy.** Short, plain and in the active voice. Title Case for buttons and menu items, with "…" when one opens a
  dialog. Don't explain what the UI already makes plain.
- **Keep what people rely on.** Don't drop a behaviour docs/guide.md describes without asking.

## Working here

- **Build** with `./build.sh` (`--install` puts it in `~/Applications`). It needs only the Command Line Tools, which
  lack the SwiftUI macro plugin, so don't use macros such as `#Preview`.
- **Test** with `./test.sh`, which must pass before landing. `./test.sh --filter <Suite>` runs one suite. Run
  `--capture` only when changing screen capture, and [ask first](#leave-the-mac-alone): it records the real screen.
- **Check the UI** before calling a visible change done. Agents can't capture the screen here, so render the views
  offscreen, as [Checking the UI](docs/development.md#checking-the-ui) says. Driving a trial copy needs a yes first.
  Never click or drag in the installed copy, which is someone's real session.
- **Keep the guide in step.** A change anyone can see updates docs/guide.md in the same commit, and README.md when its
  feature list or quick start changes. The guide says what's true now, not what changed.
- **Land** each change on its own with `shiplanes land`, which rebases onto `main`, runs `./test.sh`, pushes and
  installs. Title the commit with what the user sees now ("Put Redact Text in the toolbar") and give the why in the
  body.
- **Comments** earn their place: a gotcha or a reason, one or two lines, true now, active voice, no semicolons.

## Leave the Mac alone

Someone is using this Mac while you work. Tests, renders and probes, throwaway ones outside the repo too, never take its
mouse, keyboard, focus or screen.

- **Don't order a window in** if it draws without, as lists, controls and toolbars do. Draw what a popover or sheet
  holds on its own rather than opening it: a popover has no window to set up until it shows.
- **Any window you must order in**, however invisible and a popover's or sheet's too, sets `ignoresMouseEvents = true`
  first, is never key or active, and stays off every display. An off-screen origin isn't enough, as macOS moves a titled
  window back onto a display. Make it borderless, or override `constrainFrameRect(_:to:)` to return the frame it's given
  and set the origin again after creating it. Then check where it landed with `CGWindowListCopyWindowInfo`.
- **Post no clicks, keys or pointer moves**, and don't activate an app or raise a window. Events a render sends to its
  own views, within its process, are fine.
- **Ask first, every time,** for what only the real screen can do, such as `./test.sh --capture` or a trial copy. Say
  what will appear, where and for how long, and wait for a yes.
