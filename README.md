# mysli

A local macOS meeting recorder for 1:1 calls. It records your mic and the
call audio as two separate tracks, shows a live transcript while you talk,
and writes a "me / them" transcript to disk when you stop. Nothing leaves
the Mac.

mysli is a fork of [quill](https://github.com/humanitas-labs/quill) (MIT).
On top of quill it adds:

- **Live transcript** in a floating panel that doesn't steal focus and is
  hidden from screen sharing.
- **Echo filter**, so that when you're on speakers the other person's words
  don't also show up as yours.
- **Scoped system audio**: media players (Spotify, Music and so on) are left
  out of the "them" track by default, or you can record only named apps.
- **Custom vocabulary** for names the model doesn't know (protocols, tokens,
  people, companies).
- **Parakeet v3** as an option for Finnish and 24 other European languages.
- **Structured transcripts** (versioned JSON with word timings and talk-time
  stats, Markdown with front matter) and **exports** to any synced folder
  (Google Drive, Dropbox, iCloud, an Obsidian vault) and to a Notion
  database.

## Install

```sh
scripts/make-app.sh --install     # ~/Applications/Mysli.app and the mysli command
mysli doctor                      # permissions, models, vocabulary, exports
```

The command is linked at `~/.local/bin/mysli`, so that folder needs to be on
your `PATH`. Quit mysli before installing. The app is signed ad hoc, so macOS
asks for its permissions again after every install.

`scripts/make-app.sh --icon-only` puts the current icon on an app that's
already installed without rebuilding it. The icon is drawn in
`Resources/icon.svg` (`icon-small.svg` for 16 and 32 px); after editing, run
`swift scripts/make-icon.swift` to make `Resources/Mysli.icns` again.

To start mysli at login, either add the app under System Settings → General →
Login Items, or install the bare binary and its login agent:

```sh
swift build -c release
sudo cp .build/release/mysli /usr/local/bin/mysli
mysli install --launch-at-login
```

Requires macOS 15+ and Apple Silicon. `swift test` runs the unit tests for
the transcript logic (needs Xcode, since the Command Line Tools alone may not
ship XCTest).

## Use

1. Run `mysli`. The window opens and the feather appears in the menu bar.
2. When the call begins, pick its language: **English** (⌘E) or
   **Finnish / other** (⌘F), in the window or the menu bar menu. Each
   language is transcribed with its own model, so there's no default to
   forget to change. The first run asks for microphone and System Audio
   Recording permission. In English the live transcript panel opens; the
   live model only knows English, so other languages get their transcript
   after the call.
3. Press **Stop** (⌘R) when the call ends. The meeting shows as transcribing in
   the list and the transcript appears a few seconds later.

To ask an LLM about the call while it's still going, press **Copy transcript
so far** at the bottom of the live panel, in the meeting's header or in the
menu bar menu, and paste. It copies every line so far plus what each person
is in the middle of saying, under a short header that names the meeting,
says who "Me" is and warns that it's a rough live draft.

The window lists meetings by day. Selecting one shows its transcript with
timestamps, a talk-time bar, **Copy transcript** (as Markdown) and the
**Export** menu, which picks where this meeting's transcript goes (see
Exports). Under those, the meeting's folder on this Mac and every finished
export (the file in your Drive folder, the Notion page) are listed; click
one to show it in Finder or open it.

**Who's on the call.** When a recording starts and the calendar has no
invite with guests, a small panel in the top right asks who you're
talking to (it stays off screen shares, and **Who's on this call…** in the
menu bar menu brings it back). Type a name and press Return, or click
someone from earlier calls; Return on an empty field or **Done** saves.
One name replaces "Them" everywhere (live panel, transcript, Markdown,
Notion); with several, "Them" stays, since the call audio is one mixed
track, and the names are listed. Under a meeting's title you can add or
remove people any time, also after the call. Turn the question off in
settings or with `"meetings": { "ask_who": false }`.

**Automatic titles.** A meeting without a calendar event is named after
who it was with and what was said, once it's transcribed: "Chat with Anna
on Hyperliquid and EigenLayer". With Apple Intelligence on (macOS 26,
System Settings → Apple Intelligence & Siri), the on-device model sums up
the topic; nothing leaves the Mac. Without it, a topic is only added when
one name or vocabulary term runs through the whole call (said ten times or
more, in most of the call), since a product that came up along the way
isn't what the call was about; usually there's none and the title is just
"Chat with Anna". With
no topic it's "Chat with Anna", and with nobody named just the topic, or
the time. The names come from the people you named, so adding someone
after the call updates the title. `transcribe.log` says how the topic was
made. Redo transcript makes a
new one. Your own title and the calendar's always win; turn this off with
`"meetings": { "auto_title": false }`.

**Titles and labels.** The pencil next to a meeting's title renames it;
saving it empty goes back to the calendar event's title, the automatic
one, or the time. Under
the title, type a label and press Return, or pick one you've used before
from the arrow. Labels show in the list, and the menu above the list shows
only the meetings with one label. Your title and labels go into
`transcript.md` (front matter `title`, `tags` and `participants`),
`transcript.json` (`session.title`, `session.tags`, `session.participants`), export file names, and new Notion pages
(labels into a multi-select column named Tags or Labels, if the database has
one). Renaming after a transcript was exported rewrites the copy in each
export folder under its new name; the old file is removed unless you edited
it since. Notion pages that already exist keep their title. The gear button opens settings for language, live transcript, echo
removal, export folders and Notion; they apply from the next recording.
Closing the window leaves mysli in the menu bar, where **Open mysli…** brings
it back. When mysli starts at login it stays in the menu bar.

Each session lands in `~/Recordings/<yyyy.MM.dd-HHmm>/`:

| File | Contents |
|---|---|
| `mic.caf` | your side (default input device, AAC) |
| `system.caf` | the call audio (AAC) |
| `live.md` | the live draft, written as you go |
| `transcript.md` | the final transcript with YAML front matter |
| `transcript.json` | the same with word timings and stats (`mysli.transcript/2`) |
| `calendar.json` | the calendar event the recording matched, if any |
| `exports.json` | where the transcript was exported, or why it failed |
| `destinations.json` | export destinations switched off for this meeting, if any |
| `labels.json` | your title, labels and people for the meeting, and its automatic title, if any |
| `transcription.json` | the meeting's language, picked when recording starts or changed by Redo transcript |
| `meta.json` | start/end times, per-track start offsets |
| `transcribe.log` | what the transcription pass did, echo filter and vocabulary included |

The audio stays on disk, so you can re-run a better model over old meetings
later. Delete a session's `transcript.json` and restart mysli to redo it.

**Device changes mid-call.** AirPods connecting or switching to your
phone, headphones plugged in, or a call app putting a headset into call mode
all change the Mac's audio devices, and macOS stops capture when they do.
mysli rebuilds capture on whatever device is current and keeps writing into
the same files, filling the moments in between with silence so the two
tracks stay in step. A watchdog also restarts a track that stops getting
audio for five seconds for any other reason, and if it still hears nothing
after 30 seconds you get a notification. Each restart is noted in
`transcribe.log`.

If mysli crashes, is force-quit or the Mac loses power mid-call, the audio up
to that moment is still in the session folder, only `meta.json` is missing.
The next launch rebuilds it from the folder's dates (marked
`"recovered": true`) and the meeting transcribes as usual; `transcribe.log`
notes the recovery. Folders written to in the last two minutes are left
alone in case they are still recording.

## How the transcript is made

Your mic is always "me" and the system audio is always "them", so a 1:1 needs
no speaker-recognition model.

**While recording**, each track streams through Parakeet EOU 120M, a small
English streaming model that commits a line when the speaker pauses. The
panel shows those lines plus what each person is saying right now. It's a
draft and less accurate than the final pass.

**After you stop**, both files go through Parakeet TDT 0.6B, which takes
roughly 20 seconds per hour of audio. Then:

1. The optional vocabulary pass fixes names (see below).
2. The echo filter removes mic words that repeat system words within about a
   second. It only removes runs of three or more matching words, or a whole
   utterance of two or more, so your own "yeah" and words you say over them
   are kept.
3. Words are grouped into sentences and the two tracks are merged by time.

On headphones the echo filter has nothing to do. On laptop speakers it
handles the bleed, and `mic_voice_processing: true` adds Apple's echo
canceller on top (see the config notes).

**Calls in other languages.** The English model turns a call in Finnish,
German or Swedish into English-sounding nonsense, so a recording started
with **Finnish / other** is transcribed with the multilingual model
(25 European languages, downloaded the first time, about 600 MB). The
choice is saved in `transcription.json` when recording starts. If you
picked the wrong one, **Redo transcript** in the meeting's header
transcribes it again in the other language and updates `transcription.json`. Copies in
export folders are replaced with the new transcript. If the redo fails, the
old transcript is kept.

## Calendar

When a recording starts, mysli looks for the calendar event it belongs to in
macOS Calendar, so any iCloud, Google or Exchange account added there works
without a separate sign-in. It picks a non-all-day event that is running, or
starts within 10 minutes, preferring events with guests over solo blocks.

The event gives the meeting its title in the window, the transcript, file
names and Notion. In a 1:1 invite (you plus one other person), "Them"
becomes that person's name everywhere: live panel, transcript, Markdown and
Notion. Group meetings keep "Them", since the system audio is one mixed
track. When no event matches, `transcribe.log` says why: no Calendar access,
lookup turned off, or no event at that time. The first recording asks for Calendar access; turn the feature off
in settings or with `"calendar": { "enabled": false }`.

## Transcript format

`transcript.json` is the canonical record, meant for scripts and LLM
pipelines:

```json
{
  "schema": "mysli.transcript/2",
  "session": { "id": "2026.09.26-1400", "title": "Meeting 2026-09-26 14:00",
               "started_at": "2026-09-26T14:00:03+02:00", "ended_at": "…",
               "duration_seconds": 1805, "timezone": "Europe/Berlin" },
  "engine": { "name": "parakeet", "model": "parakeet-tdt-0.6b-v2-coreml",
              "vocabulary": true, "echo_filter": true, "echo_words_removed": 42 },
  "speakers": [
    { "id": "me", "label": "Me", "source": "microphone",
      "talk_seconds": 712.4, "talk_share": 0.46, "word_count": 1893, "segment_count": 120 },
    { "id": "them", "label": "Them", "source": "system_audio", "…": "…" }
  ],
  "segments": [
    { "id": 0, "speaker": "them", "start_ms": 1200, "end_ms": 3400,
      "text": "How is the launch going?",
      "words": [ { "text": "How", "start_ms": 1200, "end_ms": 1380 }, "…" ] }
  ],
  "created_at": "2026-09-26T14:31:10+02:00"
}
```

`transcript.md` carries the same session and speaker fields as YAML front
matter above the readable transcript, so Obsidian, Notion imports and LLMs
get the metadata without parsing JSON.

## Exports

Every new transcript is copied to the destinations under `exports` in the
config, unless you switch some off for that meeting. Each session's `exports.json` records the result per destination; a
failed export (sync app not running, offline, Notion down) is retried the
next time mysli starts, and a finished one is never repeated.

**Google Drive, Dropbox, iCloud, Obsidian:** add the folder to
`exports.folders`. mysli writes `<session> <meeting title>.md` and `.json` there and
the sync app does the rest, so no Google account setup is needed. With Google
Drive for desktop the path looks like
`~/Library/CloudStorage/GoogleDrive-you@gmail.com/My Drive/Meetings`. The
folder must exist; mysli won't create it, so a stopped sync app shows up as a
failed export instead of files landing in a dead folder. Audio is never
exported.

**Notion:** each transcript becomes a page in a database, titled with the
meeting time, with the summary line and the timestamped transcript as the
page body. If the database has a date property, the meeting's start and end
go there.

1. Create a database (any title property works; add a Date property if you
   want dates, a multi-select called Tags for labels), open its `…` menu →
   Connections, and add the integration from step 2.
2. Create an internal integration at notion.so/profile/integrations and
   copy its secret with the copy icon next to the API token (it starts with
   `ntn_`; copying the page's link instead is the usual mistake).
3. In mysli's settings (gear button), put the database id (the
   32-character id in its URL) under Notion, paste the secret and press
   **Save key**. mysli stores it in the Keychain and asks Notion right away:
   the Status line says "Connected to <database>", or what's wrong (not a
   secret, a key Notion rejects, or a database the integration can't see).
   Once Notion accepts the key, meetings whose export failed are sent again.

From a terminal, `security add-generic-password -U -s mysli.notion -a notion -w`
stores the secret too (it prompts, so it stays out of shell history).

**Per meeting:** the **Export** menu in a meeting's header lists every
configured destination. Untick one to keep this meeting out of it (a
personal call out of the work Notion, say); you can do this while recording.
Ticking one for a meeting that's already transcribed sends it right away,
and **Export now** sends an older meeting to destinations it never went to.
A finished export can't be switched off, since the copy is already there.
The choice is saved in the session's `destinations.json`, and
`mysli export` respects it.

`mysli doctor` checks that export folders exist and the token is present.
Adding a destination later doesn't upload old meetings; run
`mysli export ~/Recordings/*` to backfill.

## Custom vocabulary

Parakeet takes no prompt, so a name it hasn't seen comes out as its nearest
English guess ("hyper liquid", "Igan layer"). Put the names in
`~/.config/mysli/vocabulary.txt`, one per line, optionally with known
mishearings after a colon:

```
Hyperliquid: hyper liquid
EigenLayer: eigen layer
Ethena
```

`examples/vocabulary.txt` has a starting list. On the first transcription
with a vocabulary, mysli downloads a small CTC model that checks each term
against the audio. A term replaces the transcript's words only when the
audio supports it better, so extra terms don't hurt. If short terms start
replacing ordinary words, launch mysli with `FLUID_SPOTTER_RESCUE=0` in its
environment to make the matching stricter.

## Config

Optional, at `~/.config/mysli/config.json`. Every key is optional; these are
the defaults:

```json
{
  "recordings_dir": "~/Recordings",
  "transcription": {
    "enabled": true,
    "model": "v2",
    "echo_filter": true,
    "vocabulary": "~/.config/mysli/vocabulary.txt"
  },
  "live": { "enabled": true, "show_window": true },
  "calendar": { "enabled": true },
  "meetings": { "auto_title": true, "ask_who": true },
  "system_audio": {
    "exclude_apps": ["com.spotify.client", "com.apple.Music", "com.apple.podcasts",
                     "com.apple.TV", "com.apple.QuickTimePlayerX", "org.videolan.vlc",
                     "com.colliderli.iina"],
    "only_apps": []
  },
  "exports": {
    "folders": [],
    "notion": { "database_id": null }
  },
  "mic_voice_processing": false,
  "on_stop": null
}
```

- `transcription.model`: `"v2"` is English-only and the most accurate on
  English. `"v3"` covers 25 European languages including Finnish and German
  and detects the language per recording. The live view is English-only
  either way.
- `transcription.echo_filter`: turn off only if you suspect it's eating your
  own words; `transcribe.log` says how many words it dropped.
- `live.enabled`: turn off to skip the live pass (saves some CPU and battery).
  `live.show_window: false` keeps the panel closed until you open it.
- `system_audio.exclude_apps`: bundle-id prefixes left out of the "them"
  track. Prefixes match helper processes too, so `com.google.Chrome` covers
  `com.google.Chrome.helper`.
- `system_audio.only_apps`: if set, record only these apps, for example
  `["us.zoom.xos", "com.google.Chrome"]`. Safari plays audio from
  `com.apple.WebKit.GPU`, so list that for calls in Safari. Check a test
  recording before relying on this mode: if the meeting app's audio process
  isn't matched, the "them" track is silent.
- `mic_voice_processing`: Apple's echo canceller on the mic. Useful on
  speakers; while it runs, macOS ducks other playback slightly.
- `on_stop`: shell command run with the session folder as its argument once
  the transcript exists. Wire it to summaries, filing or indexing.

## CLI

```sh
mysli                        # open the window and menu bar (^C to quit)
mysli run --background       # menu bar only (what the login agent runs)
mysli run --out <dir>        # custom recordings root
mysli doctor                 # check permissions, models, vocabulary, exports
mysli export <session>...    # export older sessions to the configured destinations
mysli install --launch-at-login
mysli install --uninstall
```

## Layout

- `Sources/MysliCore`: echo filter, sentence segmenter, vocabulary
  alignment, the transcript document and Notion payloads. Plain Foundation code with unit tests in `Tests/`.
- `Sources/mysli/Audio`: mic capture (AVAudioEngine) and system capture
  (Core Audio process tap), both streaming AAC into CAF so a crash loses
  nothing already written.
- `Sources/mysli/Live`: resampling feeds, the streaming recognizer and the
  live transcript model.
- `Sources/mysli/Transcription`: the batch queue, the Parakeet engine and
  vocabulary boosting.
- `Sources/mysli/Export`: folder and Notion exports.
- `Sources/mysli/UI`: menu bar and live panel.

All models run through [FluidAudio](https://github.com/FluidInference/FluidAudio)
on the Neural Engine and download on first use.
