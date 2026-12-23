# How it works

[Order](#order) · [Resolution and quality](#resolution-and-quality) · [Output](#output) ·
[Export queue](#export-queue) · [Kept originals](#kept-originals) · [Saved session](#saved-session) · [Command line](#command-line)

## Order

New clips are placed by when they were recorded, which gives the list a sensible starting order. Screen Stitch reads
the recording time from the file's QuickTime `creationdate` tag. If that's missing, it falls back to `creation_time`,
then the file's creation date, then its modification date. The MP4 of a recording made from the list goes by when the
recording was made, not when it was compressed.

Once you've dragged a row, new clips go at the end instead. **Sort by Date** puts the clips back in recording order. It
moves only the clips, and title cards stay where they are.

## Resolution and quality

These apply to **Combine & Compress** and **Compress**, not to **Combine Without Compressing**.

The video frame is as wide as the widest clip and as tall as the tallest. Clips aren't enlarged, so text stays the same
size from clip to clip. A smaller clip, or one with a different shape (for example, a window you made narrower between
recordings), is centered with black bars around it. The original files aren't changed.

**Resolution** caps the shorter side of that frame. If the frame is bigger than the cap, every clip is scaled down by
the same amount. The bottom bar shows the result, for example "Output 1670×1080".

| Resolution | Shorter side | A 3456×2234 Retina recording becomes |
| :--- | :--- | :--- |
| Original | Unchanged | 3456×2234 |
| 1440p | At most 1440 | 2228×1440 |
| **1080p** (the default) | At most 1080 | 1670×1080 |
| 720p | At most 720 | 1114×720 |

**Quality** sets the constant rate factor (CRF) of the x264 encoder. A lower number keeps more detail and makes a
bigger file.

| Quality | CRF |
| :--- | :--- |
| High | 20 |
| **Standard** (the default) | 23 |
| Smaller File | 28 |

## Output

**Combine & Compress** and **Compress** write an MP4 with these properties:

- H.264 video and AAC audio (128 kbps, 48 kHz stereo).
- `+faststart`, so the video can start playing before it's fully downloaded.
- The variable frame rate is kept, so stretches where nothing moves cost almost nothing.
- If any clip has audio, clips without it get silence. If none do, the video has no audio track.
- A clip with several audio tracks has them mixed into one.

Text to redact is found before FFmpeg starts. Screen Stitch splits each clip into 20-second chunks and hands them to up
to 8 worker processes, the app run again with `--find-text`. Each worker reads a frame carefully every half second and
whenever the picture changes a lot, and quickly in the frames between. Vision misses small text in a big frame, so a
careful reading splits a frame more than 800 pixels across or high into overlapping tiles, each at most 800 pixels or
half its longer side. Every reading reads again only the parts of the frame that changed since they were last read, in
any colour, and what it found counts as still there for as long as the pixels under it stay the same. A line that runs
off the side of a part read is read again across a wider band, so text typed a key at a time or longer than a tile is
read whole. While the picture keeps changing, a careful reading reads the whole frame every 5 seconds. A tile or part
that looks as it did when last read, with no colour moved more than compression noise does, isn't read again: what it
read then still counts. Then the frames where text went missing are read again carefully, around where it was seen,
until nothing new turns up, in small groups handed to workers as they free up. So are frames that got only a quick
reading but stayed on screen, since a recording skips frames where nothing moves, and each clip's last frame. A worker
that fails, or writes nothing for a minute (five while recording), is stopped and its chunk read again once. If that one
stalls too, the search stops with a message rather than waiting forever. The first search after the app moves to a new
place starts with one worker alone for a minute or more, while Vision prepares its models. The places are kept per text
in `~/Library/Caches/Screen Stitch/Redactions`, so a relaunch doesn't search again. The cache key includes a version
number, and a clip is searched again if its file changes. Rotated video isn't searched, and combining stops with a
message. Text matches with spaces, dashes and brackets ignored, and dots, commas and slashes where the text has them, so
4242424242424242 also finds 4242 4242 4242 4242 but 9611 doesn't find $96.11. Text of eight characters or more with
spaces or punctuation in it matches a character off for every eight.

A box stays up through frames where its text went unread. Within a second of readings on both sides it stays whatever
the picture shows, as when the text fades or is highlighted. Otherwise it starts half a second early, or up to 10
seconds early for text that sat still, and stays only where the picture matches the text as it was read. Text that jumps
between two readings, as a page does when scrolled a notch, gets one box over both places until the second. Each box
reaches a few pixels past its text, but stops halfway to the next word on the line.

Text and drawn boxes are covered as FFmpeg compresses, so no copy of a clip is written first. Screen Stitch decodes each
clip that has something to cover, fills the boxes in, scales the frame to its size in the video on the graphics chip, or
on the processor if the chip can't, and sends it to FFmpeg uncompressed through a named pipe, with its own time. FFmpeg
reads that in place of the clip's picture and takes the sound from the clip itself. No original pixels remain under the
boxes, so they can't be recovered from the saved video. If a frame can't be read or covered, Screen Stitch stops FFmpeg
and the save fails, so an uncovered frame never goes out. Clips with nothing to cover go to FFmpeg as they are. The
original clips are never modified.

**Combine Without Compressing** copies each clip's video and audio as they are (H.264 or HEVC, with AAC) into an MP4,
so none of this applies to it. With text to redact, it's offered only once the search shows the text isn't in any clip,
since the boxes have to be drawn into the video.

## Export queue

**Combine & Compress**, **Compress** and **Combine Without Compressing** each add an export to a queue. An export
holds a snapshot of the list: the clips and title cards in order, the size and quality, and the checked text to redact.
Later changes to the list don't affect it. Exports run one at a time, oldest first, so each has the whole Mac. An export
that needs text searched also waits for that search, and searches for waiting exports run before the session's own.
While an export is waiting or running, the button says **Save Another**, and the arrow offers **Save Another Without
Compressing**.

Each clip has one search, shared by the session and every export, so a clip isn't read twice for the same text. Text
added while a clip is being searched is looked for in a second read of the clip, once the first is done.

Clips a running or waiting export reads from can't be moved to the Trash, and **Clear Session** leaves them alone. A
finished export is added to the session's saved videos only if the session hasn't been cleared since it started.

A video is written to a hidden file in the folder it's going to (`.screen-stitch-saving-….mp4`), and gets its name in one
step once it's whole, so a failed or canceled one never looks finished. Naming it never replaces a file: if the name has
been taken meanwhile, the video is numbered. A hidden file a crash leaves behind is deleted from the recordings folder at
the first launch a day or more later.

While you record, searches and FFmpeg don't pause. They move into macOS's background priority band, which runs them at
low priority, mostly on the efficiency cores and with their disk use throttled. They finish later but leave the
recording what it needs, and they move back out when it stops. Covering does pause until the recording stops, and FFmpeg
waits for its frames.

The Export Log keeps the last 3000 lines of what searches and exports did, in memory only. It's empty after a relaunch.

## Kept originals

When a recording made from the list has its MP4, Screen Stitch writes the recording down in
`~/Library/Application Support/Screen Stitch/originals.json`: where it is, its file number, size and dates, the MP4's file
number, the text the MP4 covers and when to delete it. It looks for ones whose week is over at launch, once the session is
back, then as each week ends, whenever the list shows or the app comes to the front, and at least every hour.

That file is the only thing that says what to delete. No folder is searched. A file is deleted only if it's still at its
written place with the same file number, size and dates, so one that has been replaced, edited or moved stays. So does
one that's in the stitch or the saved session, or that an export or a search is reading, until it isn't. If the file
isn't there, as on a drive that isn't connected, it's remembered for 90 days and deleted if it comes back. A drive that
gives files new numbers each time it connects, as some network drives do, keeps its originals.

An MP4 is matched to its original by file number too, so renaming or moving the MP4 doesn't separate them. The list
matches them when it's read again or an original is kept or deleted, not as it draws. The right-click menu checks the
disk as it opens, and again when you choose **Show Original in Finder** or **Copy Original**.

## Saved session

Screen Stitch writes the session to `~/Library/Application Support/Screen Stitch/session.json` whenever it changes, and
reads it back on the next launch. It holds the clip list in order, the title cards with their text, length and style,
whether you've reordered by hand (see [Order](#order)), which clips were recorded in the session and the videos saved
from it, with the text each one redacted and where. The list of text to redact and which page was showing aren't in this
file. They're kept in the app's settings. Clips are files, so only their paths are saved. Each is read again on launch,
and any that were moved, deleted or can't be read are left out with a warning. **Clear Session** empties the file,
except for the videos in **Stitched Videos** and what they redact.

## Command line

The same app runs without a window:

```sh
"$HOME/Applications/Screen Stitch.app/Contents/MacOS/ScreenStitch" --cli \
  [--size original|1440|1080|720] [--quality high|standard|small] OUTPUT.mp4 INPUT...
```

- `--size` defaults to `1080` and `--quality` to `standard`. `small` is the **Smaller File** setting.
- Inputs are combined in recording order (see [Order](#order)), whatever order you list them in. Unreadable inputs are
  skipped.
- An existing `OUTPUT.mp4` is overwritten.
- Text redaction isn't available here. The command line never redacts text.
- The path above is where `./build.sh --install` puts the app by default. For a plain `./build.sh`, use
  `build/Screen Stitch.app/Contents/MacOS/ScreenStitch`.
