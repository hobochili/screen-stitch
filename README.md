<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="Screen Stitch icon">
</p>

<h1 align="center">Screen Stitch</h1>

<p align="center">Get a screenshot or a screen recording into Slack, a form or a message fast, with anything private
covered.</p>

<p align="center">
  <img src="docs/images/screenshot.png" width="876" alt="The Screen Stitch window: a list of recordings and
  screenshots made today, newest first, with Record Again and Take Screenshot along the bottom and Stitch and Redact
  Text in the toolbar">
</p>

Screen Stitch is a small macOS app for demos and bug reports. Everything you make shows in one list, newest first,
ready to drag out.

- **Screenshots.** Take an area or a window, click words to cover them, then copy it, save it or drag it out.
- **Recordings.** Record a window, a display or part of the screen. When you stop, it's compressed to a small MP4 with
  FFmpeg. **Record Again** reuses what you picked, and ⌃⌥R starts and stops recording from any app.
- **Redact text.** Type text such as the last digits of a card once, and Screen Stitch covers it wherever it shows, in
  every recording and screenshot. Draw boxes over anything else.
- **Stitch takes into one video.** Click **Stitch** to record several takes or add videos you already have, put them in
  order with title cards between them, and combine them into one small MP4.

## Requirements

- macOS 15 or later on Apple Silicon
- [FFmpeg](https://ffmpeg.org), for example from [Homebrew](https://brew.sh): `brew install ffmpeg`
- The Command Line Tools, to build the app: `xcode-select --install`

## Install

There's no download yet, so you build Screen Stitch on the Mac that will run it. In Terminal:

```sh
git clone https://github.com/hobochili/screen-stitch.git
cd screen-stitch
./build.sh --install
```

Then open Screen Stitch from `~/Applications`. The first time you record, it asks for Screen Recording permission: click
**Open System Settings**, turn Screen Stitch on, then click **Quit & Reopen**.

> [!TIP]
> The first time you run `./build.sh --install`, it offers to create a local signing certificate. Say yes. Without one,
> macOS forgets the Screen Recording permission every time you update. See [Signing](docs/development.md#signing).

## Update

Choose **Screen Stitch › Check for Updates…**. It lists what's new on GitHub since your build. Click **Update** to pull it
into the folder you built from and build Screen Stitch again, which takes about a minute. It leaves that folder alone if
you've changed anything there, and says so.

Or update by hand:

```sh
cd screen-stitch
git pull
./build.sh --install
```

Either way, Screen Stitch keeps running and shows **Restart to Update** in its window's toolbar and in the Screen
Stitch menu. Click it when you're ready. You can't restart while you're recording or saving a video. The version
is in **About Screen Stitch** and Settings.

## Quick start

1. Click **Record Screen** and pick a window, a display or **Select Area**.
2. Set up what you're recording, then click **Start** in the floating bar at the top of the screen.
3. Click **Stop** when you're done. The recording is compressed and shows at the top of the list. Drag it into Slack, a
   form or a message.
4. For one video from several takes, click **Stitch**, then record each take (**Record Again** reuses what you picked)
   or click **Add Videos…**. Drag the clips into order and click **Combine & Compress**. The video shows at
   the top of the list, ready to drag out.

## Learn more

- **[User guide](docs/guide.md)**: recording, shortcuts, adding and arranging clips, title cards, redacting text,
  combining and troubleshooting.
- **[How it works](docs/how-it-works.md)**: how clips are ordered, sized and encoded, plus the command line.
- **[Development](docs/development.md)**: building without Xcode, signing and running the tests.

## License

[MIT](LICENSE)
