# User guide

[The list](#the-list) · [Recording](#recording) · [Shortcuts](#shortcuts) · [Stitching](#stitching) ·
[Adding clips](#adding-clips-you-already-have) · [Arranging clips](#arranging-clips) · [Removing clips](#removing-clips) ·
[Title cards](#title-cards) · [Redacting text](#redacting-text) · [Combining](#combining) ·
[Starting over](#starting-over) · [Screenshots](#screenshots) · [Troubleshooting](#troubleshooting)

The first time you open Screen Stitch, it shows [the list](#the-list) of everything you've made, newest first. After
that, it opens on the list or the [stitch](#stitching), whichever was showing when it last closed. From the list, each
recording is compressed to a small MP4 as soon as you stop, and each screenshot you keep shows there too, ready to drag
into a form or a message. To make one video from several takes, click **Stitch** in the toolbar (see
[Stitching](#stitching)).

**Redact Text**, at the right end of the toolbar, covers the text you choose in everything you save. While it's on,
the button names that text in color (see [Redacting text](#redacting-text)). Once a newer build is installed,
**Restart to Update** shows in the toolbar too.

## The list

The list has everything you've made, newest first, under **Today** and **Earlier**: your recordings, the videos
you've [stitched](#stitching) together, and your screenshots. It shows the newest MP4s in the recordings folder and PNGs
in the screenshots folder, and anything else you saved this session, wherever it is.

Each recording made from the list is compressed as soon as you click **Stop**, with no save dialog. It shows at the top of the list while it
compresses, with a button to cancel it, then as a video ready to share. The MP4 goes in the recordings folder, named
after the recording (`Screen Stitch 2026-12-02 at 9.14.08 AM.mp4`). You can record again while one compresses.
Recordings wait their turn.

A video you've just saved, a recording or a [combined video](#combining), is easy to find. While it saves, it's at the top
of the list with its progress and a button to cancel it. Then the same row becomes the video: highlighted for a few
seconds and marked **Saved**, with **Show in Finder** and, if it redacts something, **Check Redactions…**, in blue until
you've checked. Drag it straight out. The mark stays until you save another. If a sheet such as **Draw Redactions…** is
open when it finishes, a notice over the sheet offers **Show**, which closes the sheet and goes to the video, and **Show
in Finder**. If saving fails, the row says why until you dismiss it.

- Click a row to select it, and ⌘-click or ⇧-click to select more. Drag any selected row into Slack, Mail, a form or any
  app that takes files, and they all go, oldest first. Double-click a row to open it.
- Rest the pointer on a row for a bar of buttons at its right end: the eye opens Quick Look, the next copies the file (a lone
  screenshot as a picture too, for pages that take a paste), and the trash can moves it to the Trash. On a selected row,
  they act on every selected one. Space opens Quick Look too, and ⌘⌫ moves the selected files to the Trash.
- After **Move to Trash**, a notice offers **Put Back** for about 8 seconds. **Undo Move to Trash** (⌘Z) in the Edit
  menu works until you quit or take clips out of the stitch, one step at a time. A recording takes its
  [original](#original-recordings) with it, and both come back. The files go back where they were, and
  a stitched video goes back in **[Stitched Videos](#combining)** too. If another file has taken a name by then, yours
  stays in the Trash and a message says so. After you quit, use **Put Back** in the Finder's Trash.
- Right-click for **Open**, **Quick Look**, **Show in Finder**, **Copy**, **Share…**, **Rename…** and **Move to Trash**,
  a way to stitch the videos, **Check Redactions…** for a video that redacts something, and **Search Again**, **Show
  Original in Finder** and **Copy Original** for a recording that still has its [original](#original-recordings). A file outside the
  recordings and screenshots folders, such as one saved before you changed the folder, also has **Remove from List**,
  which leaves the file where it is.
- **Rename…** turns the row's name into a text field and renames the file. Press Return to finish, or Esc to leave it as it
  was. It never replaces another file: if the name is taken, Screen Stitch says so and you can type another. A file that's
  also a clip in the stitch can't be renamed.
- A file Screen Stitch named reads as **Recording**, **Stitched Video**, **Compressed Video** or **Screenshot**, with when you made it, a screenshot's size in
  pixels, and how big it is. A video's length is on its picture. Point at a row for the file's name. A video that redacts text says what.
- A recording that still has its [original](#original-recordings) gives both sizes and how long the original is kept:
  "Compressed 6 MB · Original 48 MB, kept until Dec 30". In a narrow window, "Compressed" goes first, then how long.
- **Record Again** reuses the last window, display or area while Screen Stitch is open. Its arrow offers **Record
  Something Else…**. The microphone beside it turns your voice on or off for new recordings.
- Each recording's [original](#original-recordings) is kept for a week after its MP4 is saved, or for good if you choose. If
  compressing fails or you cancel it, the recording stays in the recordings folder. Settings also sets the video's size
  and quality, which the stitch uses too.
- Each recording is redacted as it's compressed, with the text on the [Redact Text](#redacting-text) list.
- To make one video from several, select them and click **Stitch 3 Videos** in the toolbar, which counts the ones you've
  selected. If [the stitch](#stitching) already has clips, the button says **Add 3 to Stitch** and puts them with those
  clips. The right-click menu has the same, for a single video too. Screenshots in the selection are left out, and so are
  videos already in the stitch.
- Adding or dropping videos opens the stitch with them, since there's nothing to do with a video you already have but
  stitch it.

### Original recordings

A recording's original is the `.mov` its MP4 was made from. It stays beside the MP4 in the recordings folder. In the list
it has no row of its own: the recording's row gives its size and how long it's kept. **The original isn't redacted**, so
share the MP4, which is what dragging, **Copy**, **Share…** and Quick Look use. A week after the MP4 is saved, Screen
Stitch deletes the original, or does so the next time you open it. One that's in the stitch, or in a video being saved,
waits until it isn't, and its row says **kept while in use**.

To keep originals, turn on **Keep original recordings for good** in Settings. Any whose MP4 is saved, or whose week ends,
while it's on is never deleted, even if you turn it off later. Their recordings' rows say **kept for good**.

While a recording has its original:

- **Search Again** makes the MP4 again from it, for when Redact Text missed something. Add the text to
  [Redact Text](#redacting-text) the way it's written in the video, then right-click the recording and choose **Search
  Again**. It searches afresh for the checked text, and still covers what the video already did. The new video takes the
  old one's name and place, the old one goes to the Trash, and the original gets another week.
- **Stitch** uses the original, so text you've added since is covered too. The stitch covers only what's checked in Redact
  Text when you combine. If something the recording covers isn't checked when you stitch it, the MP4 goes in instead,
  boxes and all.
- **Show Original in Finder** and **Copy Original**, in the right-click menu, are for the original itself. If the
  recording was to redact anything, the second reads **Copy Unredacted Original**. With several files selected, both act
  on the ones that have an original and say how many, as in **Copy 2 Unredacted Originals**, which it says if even one of
  them is unredacted.
- **Move to Trash** takes the original too. Moving the MP4 to the Trash in the Finder doesn't.

Screen Stitch deletes only originals it recorded and kept for the week. If you rename, move or change one, it's yours:
it's never deleted, the recording's row and menu no longer offer it, and **Search Again** and **Stitch** no longer use it.

## Recording

### Pick what to record

Click **Record Screen** (⌘R). The "Choose what to record" sheet shows your windows and displays. Pick one, or choose
**Select Area** and drag out part of the screen (Esc cancels). Windows that are minimized, hidden or on another desktop
are listed under **Not on Screen**, and picking one tries to bring it back.

### Get ready

Screen Stitch's window hides and a floating bar appears at the top of the screen, saying what you're about to record. A
dashed outline shows exactly what will be recorded. If you picked a window, its app comes to the front so you can set
it up.

- The bar has a **Start** button. An area has one below it too, and so does a window when there's room.
- You can still move and resize an area: drag inside it, or drag an edge or corner.
- **Change…** picks something else, and **Cancel** backs out. Esc doesn't: it goes to the app you're about to record.
- Drag the bar by its label to move it.
- The microphone button turns your voice on or off.

### Record

Click **Start**. A clapperboard flashes up to mark the start, the bar turns red and shows the elapsed time, and the
outline becomes a red frame. When you're done, click **Stop**, either in the bar or next to the window or area you're
recording. Screen Stitch comes back. From [the list](#the-list), the recording is compressed and shows at its top. From
[the stitch](#stitching), it's added as a clip.

The bar, the outline, the buttons and the clapperboard don't appear in the recording. While you record, the menu bar
also shows the elapsed time ("Stop · 0:42") and the Dock icon shows **REC**.

> [!TIP]
> To skip the clapperboard, turn off **Briefly show “Recording” when recording starts** in Settings (⌘,).

If you resize the window during the recording, the clip keeps the size it started with. A window that gets smaller is
centered with black bars around it, and one that gets bigger is scaled down to fit.

### Record another take

Once the stitch has clips, **Record Again** reuses the last window, display or area and goes straight to the floating
bar, as it does on the list. "Same as last time" next to the button shows what it will reuse. To record something else,
click the arrow on **Record Again** and choose **Record Something Else…** (⇧⌘R), or click **Change…** in the floating bar.

If that window or display is gone, the sheet opens instead. Clearing the session or quitting forgets the last choice, so
the next recording starts at the sheet.

### Microphone

The microphone is off by default, and Screen Stitch remembers your choice. Turn on **Record Microphone** in the sheet,
in Settings, beside **Record Again** in the list or in the stitch's toolbar (once it has a clip), or click the microphone in the floating bar before you start. Only
your voice is recorded, not the sound your Mac plays.

### Where recordings go

Recordings save to `~/Movies/Screen Stitch` unless you change it. Settings shows the folder, with **Change…**, **Show in
Finder**, and **Use Default** once you've changed it. Click the folder path in the sheet for **Show in Finder** or
**Change Folder…**. **File › Show Recordings Folder** opens it in the Finder.

## Shortcuts

| Shortcut | What it does |
| :--- | :--- |
| ⌃⌥R | From any app: each press opens the floating bar, then starts recording, then stops it |
| ⌃⌥S | From any app: brings Screen Stitch to the front |
| ⌥⌘S | From any app: [takes a screenshot](#screenshots) |
| Esc | From any app, while you drag out an area: cancels the area selector |
| ⌘R | **Record Screen**, or **Stop Recording** while you record |
| ⇧⌘R | **Record Something Else…** |
| ⌘O | **Add Videos…** |
| ⇧⌘O | **Redact Image…** |
| ⌘] | **Show Stitch** |
| ⌘[ | **Back** to the list |
| Space | Preview the selected clips or files in Quick Look, the macOS preview window |
| ⌘Z | Undo **Move to Trash**, or a clip's **Remove from List** |
| ⌘N | **Clear Session** |
| ⌘, | Settings |

⌃⌥R opens the sheet instead of the bar when there's nothing to reuse. Once the floating bar is up, Esc goes to the app
you're recording as usual, so use the bar's **Cancel** to back out.

The "From any app" shortcuts work whenever Screen Stitch is open, even when it's hidden. They can't launch Screen
Stitch, though. To open it with a key, use the Shortcuts app's **Open App** action with a keyboard shortcut.

To change a "From any app" shortcut, open Settings, click it and press the new keys (Esc cancels). A shortcut needs a key
plus at least two of ⌃ ⌥ ⇧ ⌘. A function key (F1–F20) works with or without ⌃ ⌥ ⇧ ⌘. **Use Defaults** restores all
three. Turn off **Use from any app** to disable them and the Esc that cancels the area selector.

## Stitching

Click **Stitch** in the toolbar of the list, or press ⌘], to open the stitch: the clips you record or add there, in the
order they'll play. **Back** (⌘[) at the top left goes back to the list, and the stitch keeps its clips for when you
come back, even after you quit. If the stitch is showing when you quit, Screen Stitch opens on it next time, even with
no clips. Neither button works while you record, since where the recording goes on **Stop** follows what's showing.

A **session** is the stitch's clips plus the videos and screenshots you save while you work on it. Record or add clips,
put them in order, then combine them. Everything you save shows in [the list](#the-list). When you're done, click
**Clear Session** to start the next one (see [Starting over](#starting-over)).

Before you have any clips, the stitch shows a big red **Record Screen** button, with **Add Videos…** below it, and
**[Add 3 Recordings from Today](#adding-clips-you-already-have)** beside that if you've recorded from the list today. After
that, it shows its clips. **Title Cards** is in the header above them, and the **⋯** beside it has **Sort by Date** and
**Clear Session**. **Record Again** is just below the clips, with **Take Screenshot** on the right. The bottom bar,
below that, is where you choose the resolution and quality and combine the clips. Its status line shows one message at a time: an error
first, then a note about what you just did, then the video being saved, then the [video you saved](#combining),
then the folder being watched, and otherwise a summary of the session. A long error shows its first line, with **Details…** for the rest, and ⓧ puts it away. The
toolbar at the top has **Back**, **Record Microphone**, **Watch for Recordings** and **Add Videos…**, and
**[Stitched Videos](#combining)** once you've combined something. Until you have a clip, **Watch for Recordings** is only in
the File menu.

## Adding clips you already have

- Select videos in [the list](#the-list) and click **Stitch 3 Videos** in the toolbar.
- Before the stitch has any clips, click **Add 3 Recordings from Today** to add what you've recorded from the list
  today, in the order you recorded it. It counts the recordings still in the list that you haven't used in a video saved
  from the stitch, and it's there only when there are some. Each goes in as its [original](#original-recordings) when
  **Stitch** would use that. One still being compressed counts too and goes in as its original, unless it's redacting
  something that's no longer checked in Redact Text. Then it isn't counted until its MP4 is saved.
- Click **Add Videos…** (⌘O) or drop video files on the window or the Dock icon. The stitch opens with them, even from
  the list. Anything that isn't a readable video is skipped, with a warning.
- While the stitch shows, choose **Watch for Recordings** in the File menu, or click it in the toolbar once you have clips, to pick up
  recordings from the macOS Screenshot toolbar (⇧⌘5). The list can be empty. Each recording is added as soon as it
  finishes. Screen Stitch watches the folder the toolbar saves to (its Options › Save to setting, which is
  the Desktop unless you've changed it) and ignores videos already there. While it watches, the bottom bar says "Watching
  Desktop" and has **Change…** to watch a different folder and **Stop Watching**.

## Arranging clips

- New clips are placed by when they were recorded (see [Order](how-it-works.md#order)). Drag rows to reorder them, and
  the video follows the list from top to bottom. **Sort by Date** puts the clips back in recording order.
- Each row shows the clip's picture with its length, then when it was recorded, its size in pixels and on disk, and
  what it redacts, for example "Redacts “9611” in 3 places · 2 boxes drawn". Click a
  row to select it, ⌘-click or ⇧-click to select several, and ↑ and ↓ to move.
- Rest the pointer on a row for its buttons, at its right end: **Quick Look** (the eye), **Draw Redactions…** (the dashed box) and **Remove
  from List** (⊖). Space opens Quick Look on the selected rows too, as in the Finder, and while it's open, ↑ and ↓ switch
  clips. Double-click a clip's picture to open it.
- Drag a clip's picture out of the window for its file, or the files of every selected clip. Dragging anywhere else on
  the row moves it.
- Right-click a row for **Quick Look**, **Draw Redactions…**, **[Search Again](#redacting-text)**, **Show in Finder**,
  **Remove from List** and **Move to Trash**. If the row is one of several selected, the row's buttons and menu act on all of them. See
  [Removing clips](#removing-clips).

## Removing clips

Point at a row and click ⊖, select rows and press Delete (⌫), or choose **Remove from List** in the row's menu. The clips leave the
list, but their files stay where they are. The bottom bar says what was removed and offers **Undo**. It also offers
**Move to Trash** when every removed clip was recorded in Screen Stitch this session.

**Move to Trash** (⌘⌫, the row's menu or the Edit menu) moves the clips' files to the Trash and takes their rows out of
the list. A clip recorded in this session, or the original of a recording, goes straight away. A video you added from elsewhere asks first, since Screen
Stitch didn't make it. **Remove from List** is the default choice there.

A clip that a video still being saved uses can't be moved to the Trash. The bottom bar says so, and you can try again
once the video is done.

After that, **Put Back** in the bottom bar brings the files and their rows back. ⌘Z does the same as **Undo** or **Put
Back**, and all of them last until the message fades (about 8 seconds) or the list changes. After that, use **Put Back**
in the Finder's Trash.

## Title cards

Title cards put text between clips. Add them from **Title Cards** in the list header, above the clips:

- **Before & After** appears when the list has exactly two clips. It adds a "Before…" card above the first clip and an
  "After…" card between the two clips, to show a change. Choose it again to remove them.
- **Add Title Card** adds a card after the selected row, or at the end.

A card is a row you can drag like a clip. Type its text, set how many seconds it shows (0.25 to 10) and choose **Dark**
or **Light**. Point at the row for its buttons: the eye shows the card in Quick Look as it will look in the video, and ⊖ removes it. In the video, it fills the frame with large, centered text and has no sound.

Title cards aren't files, so they don't survive **Clear Session**.

## Redacting text

To redact something from the video, such as the last four digits of a card, click **Redact Text** at the right end of
the toolbar (or choose **Redact Text…** in the Edit menu). A small sheet opens. Type the text and click **Add** (or press
Return). Pasting several lines adds each one. Screen Stitch then looks through every clip for it, even as the page
scrolls, and covers each place it finds with a solid black box when you combine. The button is there on the list and
on the stitch, before you have any clips, so you can set it up before you record.

The boxes are permanent in the saved video. The covered pixels are replaced, not overlaid, so no one can remove a box to
see what was under it. Your original recordings are unchanged, so share only the saved video.

The sheet lists your text with a checkbox on each. A checked entry is redacted, and the status beside it says how often
it was found. Uncheck an entry to stop redacting it for now, or click ⓧ (**Stop Redacting**) to remove it. Screen Stitch
remembers the list between sessions. While anything is redacted, the toolbar button names it in color, for example
"9611 and 9820". Click it to reopen the sheet. On the stitch, while the search runs, the bottom bar says so, for example
"Redacting 9611 and 9820 · Looking through clip 2 of 5… 40%".

Text that isn't found isn't covered. When that happens, the status turns orange and the bottom bar says "If it's in the
video, it won't be covered.", with **Redact Text…** to open the sheet. If you can see the text in a clip, add it again
the way it's written there, or [draw a box over it](#drawing-redactions).

The switch at the top right of the sheet turns redaction off. That keeps your list but redacts nothing, the list turns
grey, and the toolbar button goes back to its plain symbol. **Clear List…** at the bottom left removes every entry,
after asking first.

The search runs by itself in the background, one clip at a time. It takes about half a minute per minute of video, so
about 10 minutes for 20 minutes, and short clips are quick. It keeps going while you record, but slower, so it doesn't get in
the recording's way. Screen Stitch remembers the places it found for each text, so it doesn't search a clip again for text it
has already searched. A new piece of text is searched for in every clip. If a search missed something, right-click the
clip and choose **Search Again**. Screen Stitch forgets what it found in that clip, or in every selected clip, and
searches it afresh for the checked text. Its row shows the search as usual, and the next combine uses what it finds. The first search after installing Screen
Stitch takes about a minute longer while it gets text recognition ready, and the line says so. A clip's row says what it redacts, for example "Redacts “9611” in 3
places", and "Looking for text to redact…" while it's being searched. The boxes go into the video you save, not into the clip's file, so **Quick Look** still shows the
text.

When you click **Combine & Compress**, Screen Stitch waits for any search still running, then redacts the text as it
compresses. **Stitched Videos** and the bottom bar show each step, such as "Looking through clip 2 of 5", then "Redacting and combining".
The search counts as the first part of the save.

If a clip can't be searched, the bottom bar says why, then "Couldn't search “clip name”" once you dismiss that. Combining tries the search
again first. If it still fails, combining stops and the message says to combine again. If the clip can never be read,
for example because it's rotated, the message says to remove it from the list.

Before you share the video, click **Check Redactions…** under it in **Stitched Videos**, or on its row in
[the list](#the-list). It's also in the Edit menu, on the video's right-click menu, and beside **Saved** in the stitch's bottom bar. A sheet, nearly as big as the window,
shows the saved video and lists every spot where text was redacted, and every box you drew, each with a picture of its
box. Click one, or
use the arrows, and the video stops on the moment the text first shows, with that box outlined in yellow. Check the box
covers the text, then press play to watch it through. If you can still read something, click **Still see something?**,
then **Redact More Text…**, add the text the way it appears, and combine again. That searches every clip for the new
text, so it takes a while. For a recording in the list, choose **[Search Again](#original-recordings)** on it instead. If you add text after saving, the bottom bar says "“4242” isn't redacted in the saved video.
Combine again to redact it."

If some text wasn't found, the bottom bar says so beside **Saved**, with an orange warning, for example "3 not found:
9820, Smith, and Jones". A long list is cut short to fit, and pointing at it shows the whole list. **Check
Redactions…** is there even when nothing was redacted. Play the video through to check the text really isn't in it before you share.

- Type the text as it appears on screen. Capital letters don't matter.
- Text that wraps onto a second line is found only one line at a time, so add each line as its own entry.
- Text needs at least 2 characters. Text under 4 characters matches only as a separate word, so "MN" covers "MN 55407"
  but not the letters inside "column". A letter next to a digit still counts as the edge of a word, so "MN55407" matches.
- Very small text, such as inside a scaled-down picture of another screen, can't be read reliably, so it may not be
  found.
- Text in rotated video can't be found yet. Screen Stitch says so instead of skipping the clip.

### Drawing redactions

To pick what to redact by pointing at it in the video, point at the clip's row and click the dashed box, or right-click
the clip and choose **Draw Redactions…**. The clip opens in a player nearly as big as the window. Find a moment where the thing
shows, then pause. Space plays and pauses, and ← and → step one frame.

A round magnifying glass follows the pointer, so small print is easy to read and click, even while the video plays.
Its cross is where a click lands. Clicking a word while the video plays pauses it, and the word is redacted once the
paused frame has been read. To turn the glass off or on, click the magnifying glass beside the timeline, or press M.
Without it, a click while the video plays only pauses it.

**Click a word** to redact it wherever it shows. Pointing at a word outlines it, and clicking covers it at once with a
box that follows it, as below. It also adds the word to the Redact Text list, as it was read, so the search covers it in
every frame and every clip. Click the next word along to make the two one phrase, under one box. The list beside the
player shows each one, and where the search found it is covered in the player too.
- The box stays for the whole clip, even where the search covers the word too, so a frame the search misses, such as
  one blurred by scrolling, is still covered. Where both cover it, the two black boxes make one a little bigger.
  **Done** waits until the box has followed it through the clip.
- If you delete its box and the search didn't find it where you clicked, the text is outlined in orange. Click
  **Draw a Box** to cover it again.
- Clicked text stays on the Redact Text list for later videos too. Click × beside it to take it off, with its box.
- The search covers it only while Redact Text is on. If it's off, only its box does, and the list beside the player
  says so and offers **Turn On**.

**Draw a box** for anything the search misses, such as a phone number it can't read, or something that isn't text at
all.

1. Drag over it. The box covers the whole clip to start with, so nothing slips through.
2. To cover only part of the clip, go to where it first shows and click **Start Here**, then to where it goes and click
   **End Here**. You can also drag the ends of the box's bar under the timeline. **Whole Clip** puts it back.

A box is black while it covers the frame on screen, and a dashed outline when it doesn't. Click one to pick it, and
**Delete** (or ⌫) removes it. The clip's row says how many boxes it has. They're burned into the video you save, as
found text is, and kept with the session. **Check Redactions…** lists them as "Box 1, drawn by hand" and so on, each
shown on the frame you drew it on.

If the thing moves, as when a page scrolls, pick its box and turn on **Follow it as it moves**. Screen Stitch finds it in
every frame, starting from the one you drew the box on, and the box moves with it, even off the edge of the frame.
Where it loses the thing, as under a page's header, an orange mark shows under the timeline, so check those frames and
draw another box if it shows there. **Done** waits until following is finished.
- Only what's on screen is redacted. Sound isn't changed.

## Combining

Choose a resolution and quality from the menu beside **Combine & Compress**, which shows the current choice, for
example **1080p · Standard**. The defaults suit most videos, and
[How it works](how-it-works.md#resolution-and-quality) explains the options. Screen Stitch remembers both for next time.
Then click **Combine & Compress**. With only one clip, the button says
**Compress**. While a video is saving, it says **Save Another**: it saves the list as it is now as another video,
which starts once the ones ahead of it are done.

Combining doesn't lock the window. Screen Stitch takes a snapshot of the list as it is now and saves the video in the
background, so you can clear the session, record and combine again while it works. Videos are saved one at a time, in
the order you started them.

**Stitched Videos**, the arrow in a circle in the stitch's toolbar, is where they go, like a browser's downloads. A ring
around the arrow fills as a video saves. When it's done, the list drops down with the video at the top. Drag it into
Mail, Messages, a form or any other app that takes files. It doesn't drop down while you type, record or have a sheet
open, and if you're in another app, it waits until you come back.

- Click the button to open it any time. A video being saved shows what it's doing, for example "Combining and compressing ·
  40% · about 2 minutes left", and ⓧ to cancel it, which deletes the unfinished file. The time left shows once the bar has
  been moving for half a minute. If saving fails, its row says why.
- A saved video has buttons to copy it and show it in the Finder, and **Check Redactions…** under the newest if it redacts
  anything. Double-click it to open it, or right-click it for the same menu as in [the list](#the-list).
- **Clear** empties it and leaves the files where they are. Until then, your videos stay there after you clear the session
  or quit.

The same videos show in [the list](#the-list) too. They go in the recordings folder, named for when you combined them
(`Stitched 2026-12-22 at 10.41.12 AM.mp4`, or `Compressed …` for one clip). Right-click one and choose **Rename…** to call
it something else.

The bottom bar shows the video being saved too, with **Cancel**, and **Details** when the window is wide enough, which opens
**Stitched Videos**. **Export Log** in the Window menu lists what searches and exports did, with the time of each step,
which helps when something is slow or fails. **Copy All** copies it and **Clear** empties it.

If you clear the session before a video is done, the video is still saved and shows in **Stitched Videos**, but it isn't part of
the new session. A video being saved also keeps its clips in place. See [Removing clips](#removing-clips).

Before it starts, Screen Stitch checks that every clip's file is still there. If one was moved, renamed or deleted, the
bottom bar names it. Remove it from the list, or add it again from where it is now.

When it's done, the bottom bar says **Saved** with the video's size compared with the clips, and **Check Redactions…** if it
redacts anything. You can drag the line out too. The bar goes back to the session's summary once you change the list.

> [!TIP]
> With two or more clips that all have the same size and format, an arrow next to **Combine & Compress** offers
> **Combine Without Compressing**. It joins the clips as they are, so it's much faster and loses no quality, but the
> file is about as big as the clips put together. Recordings of the same window or area usually qualify, as long as the
> microphone was on for all of them or off for all of them. The option disappears while the list has title cards. If you
> have [text to redact](#redacting-text), it waits until the search shows the text isn't in any clip.

## Starting over

Your session is saved as you go, so closing the window or quitting doesn't lose it. The next time you open Screen
Stitch, the stitch's clips, the text to redact, the title cards, the order and the videos and screenshots you saved are back. A clip that was moved or deleted, or can't
be read any more, is left out, and a warning names it.

Click **Clear Session** (⌘N) to empty the stitch and begin a new session. It's in the **⋯** in the header above the
clips, and in the File menu while the stitch shows. Screen Stitch asks what to do with the files first:

| Choice | What happens |
| :--- | :--- |
| **Keep Files** (the default) | Every file stays where it is. |
| **Move Clips to Trash** | Every clip in the list goes to the Trash, including ones you added from elsewhere. The dialog says how many of those there are. |
| **Move Everything to Trash** | The clips go to the Trash, along with the videos and screenshots you saved in this session that are still where you saved them, and any [originals](#original-recordings) kept for them. It's only offered when there are some. |
| **Cancel** | Nothing changes. |

If the list is empty but you saved videos or screenshots in this session, the choices are **Keep Files** and one that
moves them, such as **Move Video to Trash** or **Move Files to Trash**. Nothing else is touched, and you can put anything back from the Trash.

Clips that a video still being saved uses stay where they are, whatever you choose, and the bottom bar says how many.
That video keeps saving after the session is cleared.

If you quit while a video is still being saved, Screen Stitch asks first. Quitting stops it and deletes the unfinished
file, so you'd combine again.

## Screenshots

Press ⌥⌘S in any app, or click **Take Screenshot**, and drag over the area you want, as with the Mac's own screenshots.
The bar near the bottom of the screen also offers a window (click it), a whole display, or the last area you took. Esc
cancels.

The screenshot opens in an editor, with text on your [Redact Text](#redacting-text) list already covered. To cover
something else, click a word. Click the word next to it and the box grows to cover both, so a few clicks cover a phrase.
Pointing at a word outlines what a click would cover. You can also drag over anything, or type text and click **Redact**
to cover every place it appears. Click a box to take it off.

- **Copy** puts it on the clipboard, saves it in the screenshots folder, adds it to [the list](#the-list), and closes
  the editor.
- **Save** saves it there without closing. Saving again after a change saves over the same file.
- **Delete** closes it without keeping anything, and moves the saved file to the Trash if you saved it.
- Closing the window keeps only what you saved.

The boxes are burned into what's copied and saved, so no one can remove them. Screenshots are named for when they were
taken (`Screenshot 2026-12-04 at 9.24.56 AM.png`) and save to Pictures › Screen Stitch. Choose another folder in
Settings.

To redact an image you already have, click **Redact Image…** (or choose it in the File menu) or drop the image on the
window. It opens in the same editor. The original isn't changed: saving makes a copy named after it (`Receipt
redacted.png`) in the screenshots folder.

## Troubleshooting

### "FFmpeg isn't installed"

Install FFmpeg (`brew install ffmpeg`), then click **Quit & Reopen**. Screen Stitch looks for `ffmpeg` and `ffprobe` in
`/opt/homebrew/bin`, `/usr/local/bin`, `/opt/local/bin` and `/usr/bin`, in that order, and uses the first folder that
has both.

### The sheet asks for Screen Recording permission

The sheet needs the permission to list windows and displays. Click **Open System Settings**, turn Screen Stitch on, then
click **Quit & Reopen**.

Or click **Use macOS Picker…**, which doesn't need the permission. Recording starts as soon as you pick a window, app or
display there, without the clapperboard, and you can't record an area this way.

### Permissions are gone after an update

macOS forgets Screen Stitch's permissions after each update unless you set up the
[signing certificate](development.md#signing). To fix it:

1. Open System Settings › Privacy & Security › Screen & System Audio Recording.
2. Select the old Screen Stitch entry and click **−**.
3. Open Screen Stitch and try to record. Grant the permission again when it asks.

If you'd also turned on Accessibility (Device Control and Data Access in macOS 27), remove that entry the same way. To
turn it back on, see [Another window covers the one you picked](#another-window-covers-the-one-you-picked).

### The window you picked isn't on screen

The floating bar asks you to click the app's icon in the Dock, or the window itself there if it's minimized. **Start**
won't record until the window is back.

### Another window covers the one you picked

The floating bar says so and offers **Bring to Front**, so you can see the window while you record. A covered window
still records normally.

To bring that exact window forward, Screen Stitch needs Accessibility permission. Until you turn it on, **Bring to
Front** opens the right page in System Settings: Privacy & Security › Accessibility, or Device Control and Data Access
in macOS 27. Turn Screen Stitch on there. You don't need to relaunch. Without the permission, Screen Stitch can only
bring the whole app forward, so a different window of the same app may end up in front. Either way, it can't reach a
window on another desktop.

### A shortcut doesn't work

If macOS or another app already uses the keys, Settings says so in red and the shortcut won't work. macOS's own
shortcuts always win, so to use one of them (such as ⇧⌘5), turn it off in System Settings first. **Open Keyboard
Settings…** in Screen Stitch's Settings takes you there. Settings can't see shortcuts that only work inside another
app's menus, so it can't warn you about those.
