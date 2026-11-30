# Amanu — personal fork

A personal fork of [gsamat/amanu](https://github.com/gsamat/amanu), a macOS
meeting recorder, kept for two jobs: recording research meetings and capturing
voice notes. It is macOS only, built from source, and nothing in it reports
home or updates itself.

## What this fork changes

| Change | Why |
| --- | --- |
| **No automatic updates.** Sparkle, its update feed and the "Check for updates…" menu items are removed. | The feed and its signing key belonged to upstream, so any update would have replaced this build with theirs. A new version is whatever you build from this repository. |
| **No product analytics.** The usage reporter, installation identifier, `amanu analytics` command and the setting are removed. | A personal tool; nothing in it should report on its user. A leftover `analytics` key in an old config is ignored. |
| **Record voice note** in the menu bar (⌘N). | A thought at the Mac is one click away, and is summarized as a note rather than as a meeting. |
| **Voice-note inbox** (`import.inbox`). | A Voice Memo saved from the iPhone into an iCloud Drive folder arrives as a session on the Mac without opening it. |
| **Voice-note summaries** (`summary.note_template`). | A monologue has no decisions or action items. Notes get their own prompt: the idea, the reasoning given, how it could be tested, the next step, open questions — and nothing proposed that the speaker did not say. |
| **Ask your recordings** (menu bar, ⌘K; `amanu ask "…"`). | A question answered from every transcript and summary, with numbered citations that open the recording they came from. Passages are ranked on this Mac (BM25, no embeddings); only the best-matching ones go to the summary model, under the same rules as a summary. |
| **Write up as…** styles (recordings window; `amanu summarize <folder> --style <name>`). | `brief`, `actions` and `research` are built in; any `<name>.md` in `~/.config/amanu/templates/` adds or replaces one. Written beside the summary as `summary.<name>.md`, so trying one costs nothing. |
| **Mind maps** (`summary.mind_map`). | Ends each summary with a Mermaid mind map, which Obsidian and GitHub render. |
| **Pocket recorder** (`import.pocket_folder`). | Recordings pulled off a Pocket by [pocket-libre](https://github.com/shahcolate/pocket-libre), over Bluetooth or the device's Wi-Fi, become sessions dated when they were recorded. No vendor app or cloud. |
| **Export all…** (menu bar; `amanu export [--audio] [--to file.zip]`). | Every session's summary, transcript, speaker names and details in one zip, audio optional. |
| Builds with Xcode 26.3 / Swift 6.2.4. | One capture callback was rejected by the newer compiler's data-race checks. |

Everything else — automatic recording, separate mic and call tracks, local and
cloud transcription, speaker naming, crash recovery, the recordings window — is
upstream's work, described below.

## Install

Requires full Xcode (not only the Command Line Tools) and CMake.

```sh
xcode-select -p    # must print /Applications/Xcode.app/Contents/Developer
brew install cmake

git clone https://github.com/kevinj24fr/amanu.git ~/Developer/amanu
cd ~/Developer/amanu && make app

osascript -e 'quit app "Amanu"' 2>/dev/null
rm -rf /Applications/Amanu.app && cp -R .build/Amanu.app /Applications/ && open /Applications/Amanu.app
```

To update: `git pull && make app`, then the last two lines again.

- Clone outside an iCloud-synced folder such as `~/Documents`: iCloud tags the
  bundle with attributes that `codesign` refuses ("resource fork, Finder
  information, or similar detritus not allowed").
- If several signing identities share a name, `make app` stops with
  "ambiguous"; pass the valid one's hash: `make app SIGN_ID=<hash>` (see
  `security find-identity -v -p codesigning`). Microphone and system-audio
  permission follow the signing identity, so keep using the same one. Without
  any certificate the build is signed ad hoc and macOS asks for permission
  again after each rebuild.
- "redefinition of module" errors from the SDK mean stale SDK symlinks in
  `/usr/local/include`; move them aside and rebuild.

`swift test` runs the test suite.

## Voice notes

**At the Mac:** menu bar icon → **Record voice note**, speak, then **Stop
recording**. The menu bar icon and the Dock icon are both chosen in first-run
setup (`menu_bar_icon`, `dock_icon`).

**From the iPhone:** create a folder in iCloud Drive, for example `Amanu Inbox`,
and set it as the voice-note inbox in Settings, or in the config file:

```json
{ "import": { "inbox": "~/Library/Mobile Documents/com~apple~CloudDocs/Amanu Inbox" } }
```

Then Voice Memos → Share → Save to Files → `Amanu Inbox`. Amanu imports any
audio or video file that has sat untouched for ten seconds, asks iCloud to
download files it has not fetched yet, and afterwards moves each file into
`Imported/` (or `Failed/`) inside the inbox.

Both routes mark the session `"kind": "note"` in `meta.json`, and its
`summary.md` follows the note template instead of the meeting one. Edit it in
Settings → Voice-note template.

A voice note recorded at the Mac still captures system audio; anything playing
at the time appears in the transcript as a second speaker.

## What Amanu does (from upstream)

- **Records meetings automatically.** Amanu notices when a call app is using
  the microphone, adds optional calendar context, and stops when the call
  ends. Manual controls are always there too.
- **Produces a speaker-attributed transcript.** Your microphone and the other
  side of the call remain distinct, with diarization inside each side when the
  transcription engine supports it.
- **Puts names to voices**, from evidence in the transcript and optional
  calendar participants, accepting a name only when confidence is high.
- **Writes a summary** with the model you choose: Claude Code, Codex, the
  Anthropic or OpenAI APIs, an OpenAI-compatible server, or a local Ollama.
- **Transcribes locally or in the cloud.** Parakeet, Whisper and GigaAM run on
  Apple Silicon; AssemblyAI, OpenAI and ElevenLabs are the cloud options. An
  optional live transcript always runs locally.
- **Keeps one folder per session.** Audio, transcript, speaker names, summary,
  metadata and processing logs are ordinary files.

Recording always happens on the Mac. What leaves it depends on the
transcription and summary backends chosen; see the [privacy notice](PRIVACY.md).

## What a session leaves behind

A typical retained session looks like this:

```text
~/Recordings/2026.09.02-1400 Weekly sync/
├── audio.m4a          # optional: microphone left, call audio right
├── transcript.md      # readable transcript with speaker names
├── transcript.json    # timed segments and engine provenance
├── speakers.json      # names, confidence, and supporting evidence
├── summary.md
├── meta.json          # timing, devices, trigger, and processing state
└── transcribe.log
```

Audio can be discarded automatically after a successful transcript. If
transcription fails, Amanu keeps the source recording so it can be tried again.
The recordings window shows what is complete, pending, or failed for every
session.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="landing/assets/shots/en/recordings-dark.png?v=5653cdc661de">
  <img alt="Amanu for macOS meeting library with an open transcript" width="860" src="landing/assets/shots/en/recordings-light.png?v=0174ba514607">
</picture>

*Meeting library on macOS.*

## Requirements

- macOS 14.2 or later.
- Apple Silicon for local transcription and the live transcript. The build is
  universal, but upstream has not validated it on Intel hardware; see
  [Old Macs](docs/old-macs.md).

Before changing capture, packaging or permissions, read [`CLAUDE.md`](CLAUDE.md)
and [Things that will bite](docs/pitfalls.md).

## CLI

First launch creates `~/.local/bin/amanu`, pointing into the installed app so
scripts use the same signed program as the UI.

```sh
amanu doctor                 # check permissions, engines, and configuration
amanu record start           # ask the running app to start recording
amanu record stop
amanu sessions               # list recordings and outstanding work
amanu process <folder>       # finish or retry one meeting
amanu format-transcripts     # rebuild AssemblyAI Markdown from saved transcripts
amanu setup                  # reopen first-run setup
```

Run `amanu --help` or `amanu <command> --help` for the complete command-line
interface. Most people never need it: recording and post-processing are
automatic, and the app exposes the same controls.

## Configuration

Settings writes `~/.config/amanu/config.json`. The file is optional and stores
only values that differ from the defaults. A compact example:

```json
{
  "recordings_dir": "~/Recordings",
  "keep_audio": false,
  "interface_language": "auto",
  "transcription": {
    "enabled": true,
    "engine": "auto",
    "cloud": "assemblyai",
    "language": "ru",
    "assemblyai": { "api_key_path": "~/.config/amanu/keys/assemblyai" }
  },
  "auto_record": {
    "enabled": true,
    "mic_activity": true,
    "calendar": false,
    "start_delay_seconds": 12,
    "stop_delay_seconds": 15,
    "min_duration_seconds": 45,
    "silence_stop_minutes": 10,
    "max_duration_minutes": 300,
    "apps": ["us.zoom", "com.google.Chrome"],
    "ignore_apps": []
  },
  "summary": {
    "enabled": true,
    "backend": "auto",
    "language": "ru"
  },
  "on_stop": "my-hook"
}
```

- `recordings_dir` selects the session folder; `keep_audio` retains the compact
  stereo archive after a successful transcript; `on_stop` is a shell command
  run after processing.
- `import.inbox` names a voice-note inbox, off when unset. Amanu watches the
  folder and imports any audio or video file that has sat untouched for ten
  seconds, then moves it into `Imported/` (or `Failed/`) inside the folder.
  Point it at a folder in iCloud Drive and a Voice Memo saved there from the
  iPhone share sheet becomes a session on the Mac. Sessions that arrive this
  way are marked `"kind": "note"` in `meta.json` and are summarized with
  `summary.note_template` instead of the meeting template.
  Recordings from other apps (Voice Memos, a phone recorder) come in the same
  way: export or share the audio into the folder.
- `import.pocket_folder` names the folder where
  [pocket-libre](https://github.com/shahcolate/pocket-libre) saves a Pocket
  recorder's MP3s (`~/Pocket Libre` by default), off when unset. Amanu imports
  each recording once pocket-libre has verified its download, dates it from its
  file name, and never changes the folder — pocket-libre downloads again
  anything missing from it. What has been imported is remembered in
  `~/.config/amanu/pocket-imported.json`.
- `on_stop` gets the session folder as its only argument and runs once per
  transcript, after naming and summarizing have had their pass — done,
  turned off, failed, or deferred for want of a model (a summary that arrives
  later does not run it again). It never runs while an amanu is still
  finishing the session, and a crash in between is made good by the next
  launch. With transcription off it runs once the recording is archived; a
  recording that could not be transcribed does not run it.
- `transcription.*` covers `enabled`, `engine`, `cloud`, `local_engine`, `model`, and `language`.
  `local_engine` is `parakeet` by default, `whisper`, or `gigaam`; Whisper
  downloads about 550 MB once. GigaAM v3 downloads about 260 MB and runs
  locally through Handy's `transcribe.cpp` Metal/CPU runtime. It is Russian-only;
  Amanu splits long recordings into 20-second pieces to stay inside its trained
  utterance window.
  Provider overrides are `transcription.openai.model`,
  `transcription.openai.api_key_path`,
  `transcription.assemblyai.api_key`,
  `transcription.assemblyai.api_key_path`, and
  `transcription.assemblyai.speech_model`, plus
  `transcription.elevenlabs.api_key` and
  `transcription.elevenlabs.api_key_path`. Choose `elevenlabs` as
  `transcription.cloud` or `transcription.engine` to use Scribe v2. It sends
  the microphone and system channels separately, with speaker diarization on
  each; a mono import uses the same diarization. Set `ELEVENLABS_API_KEY` or
  save a key in `~/.config/amanu/keys/elevenlabs`. `live_transcription.enabled`
  controls the on-device preview.
- `auto_record.*` covers `enabled`, `mic_activity`, `calendar`,
  `start_delay_seconds`, `stop_delay_seconds`, `min_duration_seconds`,
  `max_duration_minutes`, `silence_stop_minutes`, `apps`, and `ignore_apps`.
  On macOS, `apps` accepts app names (such as `Comet` or `Comet Helper`) as
  well as bundle-id prefixes; browser helpers resolve to the whole browser
  for audio capture. `auto_record.any_app` (off by default) records microphone
  activity from apps outside this list too. Dictation tools and `ignore_apps`
  still stay excluded. Turn it on in Advanced settings; turning it off restores
  the configured call list. An explicit `apps: []` in the config also accepts
  any app, while clearing the list field in Settings restores the standard list.
- `speaker_names.*` covers `enabled`, `backend`, and `model`. Naming sends
  the transcript wherever `summary.backend` does, and to no model when
  summaries are off, unless `speaker_names.backend` names a backend of its own.
- `summary.*` covers `enabled`, `backend`, `language`, `model`,
  `openai_model`, `openai_base_url`, `ollama_model`, `ollama_base_url`,
  `template`, `api_key_path`, `openai_api_key_path`, and
  `openai_compatible_api_key_path`. The two Base URLs
  allow OpenAI-compatible servers and a non-default Ollama host; only a
  loopback Ollama URL keeps the transcript on your computer, and any other host
  must be reached over https — plain http is refused for remote servers. The OpenAI
  key is only ever sent to OpenAI: `summary.openai_api_key_path` names it for
  summaries while `openai_base_url` is OpenAI's own, and
  `transcription.openai.api_key_path` names it for transcription (an older
  config's `summary.openai_api_key_path` still counts for transcription while
  the summary talks to OpenAI). The key for any other server is
  `summary.openai_compatible_api_key_path`, or one pasted in Setup, which is
  kept in `~/.config/amanu/keys/openai-compatible`. `amanu doctor` walks the configured summary backend,
  including whether Ollama is answering and has the chosen model. `template` contains
  the complete summary instructions and starts with Amanu's built-in default;
  `summary.note_template` does the same for voice notes from `import.inbox`.
  `summary.mind_map` (off by default) adds a Mermaid mind map to the end of
  every summary.
  In Settings → Setup → My own key, choose OpenAI, Anthropic, or
  OpenAI-compatible. The compatible option exposes the server URL and uses its
  own key. `summary.openai_compatible: false` selects OpenAI’s API while keeping
  a saved custom URL; `true` selects that URL. Older configs infer the choice
  from `openai_base_url` when the setting is absent.
- `mic_voice_processing` enables Apple's capture-time voice processing;
  `offline_echo_cancellation` (on by default) instead cleans a copy of the mic
  after recording, using system audio as the playback reference. It never
  opens a playback device or changes the archived source audio. Transcription
  uses a separate cache for cleaned audio; the first re-transcription of an
  older recording therefore needs a new provider request. Reference silence
  before playback and after a one-second acoustic-tail holdoff keeps the
  original microphone samples exactly. If playback occurs later, the model
  still consumes leading silence from the start so its delay-estimation clock
  remains aligned with the recording; an entirely silent reference is detected
  first and skips the model;
  `transcript_echo_filter` removes proven duplicate far-end speech later;
  `system_audio` is `app` or `all`; `calendar` controls meeting context; and
  `user_name` replaces “me” in named transcripts.
- `interface_language` is `auto`, `en`, or `ru`. `dock_icon`, `menu_bar_icon`,
  and `window` control where Amanu appears.

Inline and file-based API keys remain supported for compatibility, but the UI
never displays an inline secret. Environment variables take precedence.


## Credits and license

Amanu is by [Samat Galimov](https://github.com/gsamat) and contributors, and
began as a fork of [digimata/quill](https://github.com/digimata/quill) by Andrew
Jones; [FORK.md](FORK.md) records that history. Upstream also publishes a
Windows edition, which is not part of this fork. This fork keeps upstream's
[MIT license](LICENSE) and copyright notices; dependency licenses are listed in
[third-party notices](THIRD-PARTY-NOTICES.md).
