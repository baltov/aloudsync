# aloudsync

Listen to an audiobook on your Kindle while the page follows the narrator.

<a href="docs/demo.mp4"><img src="docs/demo.png" width="309" alt="A page of Alice's Adventures in Wonderland on a Kindle, with the sentence being read underlined"></a>

**[Watch the demo with sound](docs/demo.mp4)** (1 min 47 s): the first
chapter of *Alice's Adventures in Wonderland*, played at 0.8× on a Kindle
Paperwhite 5. The picture is the Kindle's screen, recorded while the plugin
ran; the sound is the same recording, at the position the player was
playing. Text from [Project Gutenberg](https://www.gutenberg.org/ebooks/11),
reading by StudioMike for
[LibriVox](https://archive.org/details/alicesadventuresinwonderland_1902_librivox),
both in the public domain.

aloudsync is a KOReader plugin for jailbroken Kindles. It plays an audiobook
through the Kindle's Bluetooth headphones, turns the page when the narrator
does, and underlines the sentence being read. Everything runs on the Kindle:
no phone, no server and no special edition of the book are needed. You use
the EPUB and the audiobook you already have.

Kindles cannot do this on their own. Amazon's Immersion Reading highlights
text only in the Kindle and Audible apps and on Fire tablets, not on e-ink
Kindles.

## What it does

- Plays the audiobook inside KOReader, from the page you are on, at 0.8× to
  2× speed without changing the narrator's pitch.
- Turns the page with the narrator and underlines the sentence being read
  (or shades it grey, or shows nothing).
- After a pause, picks up again at the start of the sentence you were
  hearing.
- Starts the audio at any word: long-press it and choose "Play from here".
- Works with the play/pause button of your headphones.
- Reconnects the headphones when the Kindle has dropped them. The Kindle
  disconnects Bluetooth after a few minutes without sound and does not
  reconnect by itself.
- Can turn Wi-Fi off while keeping Bluetooth on, which KOReader's own Wi-Fi
  switch does not do on a Kindle.
- Speaks English, and Bulgarian when KOReader is set to Bulgarian.

To follow the text, the plugin needs a small timing file for each book. You
make it once on a Mac from the EPUB and the audiobook (see
[Prepare a book](#prepare-a-book)). On an M4 Pro Mac this takes about 20
seconds per 20 minutes of audio. Without the timing file the audiobook still
plays, but the page does not follow it.

## What you need

- A jailbroken Kindle with Bluetooth audio, and KOReader installed on it
  ([installation guide](https://github.com/koreader/koreader/wiki/Installation-on-Kindle-devices)).
  aloudsync has been tested on a Kindle Paperwhite 5 (firmware 5.19.2) with
  KOReader v2026.07.1. Other Kindles with Bluetooth audio should work, but
  nobody has tried them yet.
- Bluetooth headphones paired with the Kindle.
- A static ARM build of `ffmpeg`, which plays the audio on the Kindle (step 2
  below).
- The book as an EPUB and the audiobook as a single file (M4B, M4A, MP3, OGG
  or Opus), of the same edition.
- To prepare books: a Mac with [Homebrew](https://brew.sh/).

## Install on the Kindle

1. Download `aloudsync-kindle.zip` from the
   [Releases](../../releases) page. Connect the Kindle to your computer and
   unzip the file at the top level of the Kindle's storage, the folder that
   holds `documents`. This puts the plugin in
   `koreader/plugins/aloudsync.koplugin`.

2. Download the ARM static build of ffmpeg,
   [`ffmpeg-release-armhf-static.tar.xz`](https://johnvansickle.com/ffmpeg/releases/ffmpeg-release-armhf-static.tar.xz)
   from [johnvansickle.com/ffmpeg](https://johnvansickle.com/ffmpeg/), and
   unpack it. Copy the file called `ffmpeg` from it to the Kindle as
   `aloud/bin/ffmpeg-armhf`. Create the `aloud` and `bin` folders next to
   `documents`.

3. Copy the audiobook anywhere on the Kindle, up to four folders deep, and
   give it the same name as the EPUB: `The Book.epub` goes with
   `The Book.m4b`. If you would rather keep another name, set the path in
   the plugin's menu instead.

4. Copy the book's two timing files, `The Book.words.txt` and
   `The Book.words.bin`, to `koreader/settings/aloudsync/` on the Kindle.

5. Restart KOReader.

## Prepare a book

The timing files say when each word of the book is spoken. They are made by
transcribing the audiobook with
[whisper.cpp](https://github.com/ggml-org/whisper.cpp) and matching the
transcript to the text of the EPUB.

Install the tools once:

```sh
brew install whisper-cpp ffmpeg
```

Then use either the app or the command.

**The app.** Download `Aloud-Sync-mac.zip` from the [Releases](../../releases)
page, unzip it and move **Aloud Sync** to your Applications folder. Drop the
EPUB and the audiobook on it, or open it and choose both files. It then asks
where to save the timing files: the book's folder is offered, and the
dialog's New Folder button makes a new one. The work runs in a Terminal
window, where you can follow it, and the folder opens in Finder when it is
done. The first time, macOS asks whether Aloud Sync may control Terminal:
allow it.

The app is not signed by a registered developer, so macOS refuses to open it
the first time. Right-click it and choose Open, or allow it in System
Settings under Privacy & Security.

**The command.** From a copy of this repository:

```sh
make install                       # puts aloudsync-build in ~/.local/bin
aloudsync-build "The Book.epub" "The Book.m4b"
```

The two files may come in either order. If the audiobook sits next to the
EPUB under the same name, you can leave it out.

The command writes `The Book.words.txt`, `The Book.words.bin` and
`The Book.report.txt` next to the EPUB (add `-o FOLDER` to put them
elsewhere). The report says how many of the book's words were found in
the audio. Above 90 % the page follows well; much less usually means that
the EPUB and the audiobook are different editions.

The speech model (`base.en`, 141 MB) is downloaded on first use into
`~/Library/Caches/aloudsync/`. The transcript is cached there too, in
20-minute pieces, so a run that was stopped continues where it stopped.

For a book in another language, use the multilingual model:

```sh
aloudsync-build --model base --lang de "Das Buch.epub"
```

The page can only follow books in the Latin alphabet, though (see
[Limits](#limits)).

On Linux, `aloudsync-build` should work with whisper.cpp's `whisper-cli` and
ffmpeg on the PATH, but it has not been tried.

## Use

Open the book in KOReader, open the top menu and choose
**Audiobook (Aloud sync)**:

- **Play / pause** starts at the first word of the page you are on.
- **Stop**, **Back 30 seconds**, **Forward 30 seconds**.
- **Speed**, from 0.8× to 2×.
- **Follow the text** turns the page with the narrator. It is on by default.
- **Mark the sentence being read**: underline (the default), grey background
  or off. On e-ink the grey background flashes black for a moment each time
  it moves; the underline does not.
- **Wi-Fi (Bluetooth stays on)** turns Wi-Fi off or on without touching
  Bluetooth.
- **Show Wi-Fi and Bluetooth in the top status bar**.
- **Audiobook path**, for an audiobook that is not named like the book.

To start at a particular word, long-press it and choose **Play from here**.
Play/pause, back, forward and play from the selected word can also be put on
gestures, in KOReader's Gesture manager under Reader.

The play/pause button on the headphones works while a book is open. If the
Kindle has dropped the headphones during a long pause, their button can no
longer reach it. Press Play in the menu instead, and the plugin reconnects
them before it plays.

## Limits

- Following the text needs a reflowable book (EPUB, FB2 and the like), not a
  PDF.
- The page is matched on Latin letters and digits only, so books in
  Cyrillic, Greek and other scripts play but are not followed.
- The audiobook has to be one file. An audiobook split into many MP3 files
  needs to be joined first.
- The sound still on its way to the headphones is taken into account: 1.15 s,
  measured on a Paperwhite 5. The delay inside the headphones themselves is
  not, and it varies between models.
- The plugin checks the position once a second.

## How it works

- `aloudplayer.sh` (run by busybox on the Kindle) decodes the audiobook with
  ffmpeg, changes the speed with ffmpeg's `atempo` filter, and feeds the
  sound to the Kindle's own GStreamer player (`gst-launch` with
  `mixersink`), which sends it to the headphones.
- `aloudsync-build` transcribes the audiobook with whisper.cpp, with a time
  for every word, and lines the transcript up with the book's words. It
  writes the book's words one per line (`words.txt`) and, for each of them,
  the millisecond at which it is heard (`words.bin`).
- On the Kindle, the plugin joins the book's words into one long string of
  letters and finds the first letters of each page in it. The word being
  heard therefore points to its page exactly, whatever the font, margins or
  images.
- The heard position is the playback position minus the sound still
  buffered on its way to the headphones, converted back to book time by the
  speed.

## Development

```sh
make test    # Lua, shell and Python tests; needs luajit, and ffmpeg for some
make app     # builds dist/Aloud Sync.app
make dist    # builds the two release zips in dist/
```

- `plugin/aloudsync.koplugin/`: the plugin. `main.lua` is the KOReader side.
  `aloudsync_text.lua` (matching the text), `aloudsync_clock.lua` (the audio
  position) and `aloudsync_l10n.lua` (translations) are plain Lua and are
  tested without KOReader. `aloudplayer.sh` is the player.
- `tools/build_sync.py` makes the timing files (Python 3.9 or later, no
  packages needed). `bin/aloudsync-build` runs it, and
  `mac/AloudSync.applescript` is the app around it.
- `tools/package.py` builds a zip to unpack on the Kindle. Besides the
  plugin it can include ffmpeg, timing files and audiobooks; run it with
  `--help`.
- `tests/`: `lua/run.lua` tests the Lua modules, `lua/smoke.lua` runs
  `main.lua` against stand-ins for KOReader, `test_player.sh` tests the
  player with stand-ins for the Kindle's tools, and `test_*.py` test the
  Python tools.

To translate the plugin into another language, add a table to
`aloudsync_l10n.lua`. `tests/lua/run.lua` checks that the Bulgarian table
covers every string of the menu and messages.

## Credits and licence

aloudsync is released under the MIT licence (see [LICENSE](LICENSE)).

It runs inside [KOReader](https://github.com/koreader/koreader) (AGPL-3.0)
and relies on tools that are not part of this repository and keep their own
licences: [FFmpeg](https://ffmpeg.org/) (the static builds from
johnvansickle.com are GPL-3.0),
[whisper.cpp](https://github.com/ggml-org/whisper.cpp) (MIT) and the
[Whisper](https://github.com/openai/whisper) speech models (MIT).
