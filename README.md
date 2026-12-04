# Saezuri

[简体中文](README.zh-CN.md)

Read floating Japanese captions for M4B audiobooks, podcasts, and videos on your Mac. Requires Apple silicon and macOS 26 or later.

Download `Saezuri-macOS-arm64.zip` from the newest build on the [Releases page](https://github.com/HuangAntimony/Saezuri/releases).

## Build and run

Install Xcode or Command Line Tools with Swift 6.2 or later, then run this command from the project directory.

```sh
make run
```

This builds and opens `.build/Saezuri.app`. To build the app on its own, run `make app`. Saezuri uses the system AVPlayer, AppKit, and Speech frameworks.

The interface follows your macOS preferred languages. Saezuri supports English and Simplified Chinese, with English as the fallback.

## Open an audiobook

- Choose both an M4B and an SRT in **Open Files…** to follow along using the SRT timestamps.
- Choose just an M4B and Saezuri generates Japanese captions from the beginning of the book while you listen. On first use, macOS may need to download its Japanese speech recognition model.
- Choose an M4B and an EPUB to see the original book text aligned with the narration. Captions stay blank during announcements and narration that do not appear in the EPUB. Switch to **Japanese Transcription** to read those passages.
- Drag an M4B onto the bluebird icon in the menu bar to switch books. Drop an SRT or EPUB onto the same icon to import a caption source for the current book. You can also drop the caption file first and then open the M4B.

## Live captions for other apps

Choose **Start Live Captions** in the library or the bluebird menu, then play Japanese audio in another app. Allow system audio recording when macOS asks. Saezuri listens to apps on the default output device and uses the on-device Japanese speech model. Close the main window to keep watching, or choose **Show Live Transcript** from the bluebird menu to review the current session.

Starting live captions pauses your audiobook. Stopping clears the session transcript and leaves the book paused at its saved position. The **Live Captions** settings control how long a finished caption stays on screen (5 seconds by default). Turn off automatic clearing to keep it until the next line. **Hide Captions When Paused** applies only to audiobooks.

## Library and local data

Saezuri opens to the full-window library. Select a book to expand **Now Playing**, resume where you left off, and restore the caption source and any generated captions. Click **Back to Library** or press Esc to collapse the player. Click the cover, title, or up arrow in the mini player to expand it again. The mini player shows elapsed time and total duration and lets you play or pause. In the expanded player, use the full-width progress bar to seek. Embedded M4B artwork also appears in macOS Now Playing.

| File | What Saezuri saves | Keep the original file? |
| --- | --- | --- |
| M4B | A reference to the original file, playback position, and a cover thumbnail | Required for playback and future transcription |
| SRT | The start time, end time, and text of each caption | Can be deleted after import is confirmed |
| EPUB | Body text extracted in reading order, matched captions, and a checkpoint for resuming alignment | Can be deleted after import is confirmed. Alignment can continue afterward. |

A book can retain both an imported SRT and an EPUB. Use **Caption Source** to switch between imported sources at any time. Transcripts, extracted text, alignment results, and cover art are stored in `~/Library/Application Support/moe.antimony.saezuri/`.

The transcription cache stores the text, start time, and end time of each token returned by Apple Speech. When aligning an EPUB, Saezuri uses those timings to align individual characters in the original text, then splits captions at the original punctuation. If the narration differs from the text, estimated character timings are marked as such. The same transcript can be reused with a different EPUB. Reopening the same audiobook and edition loads the saved alignment.

## Playback and floating captions

Follow along sentence by sentence in **Now Playing**. The current sentence is highlighted during playback. Click any sentence to jump to its start. After scrolling manually, click **Back to Playback Position** to resume automatic scrolling.

Use macOS Now Playing controls or the keyboard media keys to pause, resume, or jump to the previous or next sentence. Set the playback speed from 0.5× to 3× in the player or the menu bar. You can seek to a part of the book whose captions are still pending while Saezuri continues processing the book in order.

Click **Settings** in the upper-right corner or press **⌘,** to adjust text orientation, font, font size, and color. Vertical Japanese text is arranged in columns from right to left. Press **⌥⌘L** from any app to show or hide captions while audio continues playing.

The caption window is locked by default, so mouse clicks pass through to the app underneath. Turn off **Lock Caption Window** in the menu bar or **Settings**, then drag inside the window to move it or drag an edge or corner to resize it. You can begin resizing from either side of the border. When **Hide Captions When Paused** is enabled, resuming playback shows the current caption again. Captions hidden manually with the shortcut stay hidden.

## Verification

Run `make test` for the caption timeline and Japanese alignment regression tests. The full acceptance suite uses local M4B, EPUB, and SRT fixtures in the Git-ignored `testdata/` directory. Run `make acceptance` to load all three fixtures, verify real SRT seek points, and process the full book using the same transcription and alignment code as the app. Existing local transcripts are reused.

[Initial acceptance test notes (Chinese)](docs/acceptance.md)
