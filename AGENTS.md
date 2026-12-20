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
  `--capture` only when changing screen capture: it records the real screen.
- **Check the UI** before calling a visible change done. Agents can't capture the screen here, so render the views
  offscreen or drive an isolated trial copy, as [Checking the UI](docs/development.md#checking-the-ui) says. Never
  click or drag in the installed copy, which is someone's real session.
- **Keep the guide in step.** A change anyone can see updates docs/guide.md in the same commit, and README.md when its
  feature list or quick start changes. The guide says what's true now, not what changed.
- **Land** each change on its own with `shiplanes land`, which rebases onto `main`, runs `./test.sh`, pushes and
  installs. Title the commit with what the user sees now ("Show Ready to Attach newest first") and give the why in the
  body.
- **Comments** earn their place: a gotcha or a reason, one or two lines, true now, active voice, no semicolons.
