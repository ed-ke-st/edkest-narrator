# EdKest Narrator

Your words. Your voice. Your machine.

EdKest Narrator is an open-source voice cloning and narration editor for Apple silicon Macs. Record a short sample, enter its transcript and paste a script. Qwen3-TTS runs locally through MLX Audio. Both desktop apps can also arrange a vocal melody over a backing track.

No subscriptions. No generation credits. No uploading your voice to somebody else's server.

Record a few sentences. Paste a chapter. If the last line of a joke lands badly, give just that passage another take.

**Source alpha for macOS 14 or newer.** This repository contains two desktop apps and a command-line tool. Building from source needs developer tools. A standalone notarized download is still on the [release checklist](docs/release.md).

![Narration in EdKest Narrator: chapters on the left, the script in the middle, voice and delivery settings on the right](docs/images/narration.png)

![Singing in EdKest Narrator: syllable clips, backing track, lyrics and mix levels](docs/images/singing.png)

<sub>Screenshots of the SwiftUI app with made-up demo content.</sub>

## Where it stands

This is early software, shared while it still has rough edges. Expect bugs.

- **Narration** is the more established part. Listen through every reading before you use it.
- **Singing is experimental.** Automated checks use synthetic tones, so they say nothing about how natural a voice sounds.
- **Microphone features need more real-world testing**, especially humming a melody, karaoke recording and phone import, and Bluetooth headphones.
- **Not built yet:** taking a melody from a song that already has vocals, and a stronger pitch tracker for noisy guides.
- **No ready-made download.** You build the apps from source.
- **Some hands-on checks are unfinished**, including a clean Mac setup, speech in every offered language and VoiceOver. The [release checklist](docs/release.md) shows what has been checked and what is left.

See the [changelog](CHANGELOG.md) and [open issues](https://github.com/ed-ke-st/edkest-narrator/issues). [Bug reports](https://github.com/ed-ke-st/edkest-narrator/issues/new?template=bug_report.yml) are welcome. Please leave recordings and private scripts out of them.

## Choose an app

| | EdKest Narrator · SwiftUI | EdKest Studio · Electron |
| --- | --- | --- |
| Best for | Editing long readings passage by passage | Comparing complete takes and exporting chapter files |
| Build | Apple command line tools | Apple command line tools, native Node 24 and npm |
| Scripts | English, Russian, German, French, Spanish, Italian, Portuguese | English and Russian |
| Delivery | Style presets, pace, pause multiplier, final pause, sampling controls | Pace, paragraph pause in seconds, take number |
| Retakes | Audition a single passage and switch between every earlier version | Preview selected text or render a fresh take |
| Files | WAV or MP3 with optional author and cover art | WAV and MP3, with separate WAVs for a multichapter job |

Both use the same model and Python runtime. They keep separate libraries of projects, references and takes. Switching language opens another edition of a script. Supply the translation yourself.

## Quick start on a Mac

1. Install Apple's command line tools if needed with `xcode-select --install`.
2. Install [uv](https://docs.astral.sh/uv/getting-started/installation/) or use an existing arm64 Python 3.11–3.13 with pip. For Homebrew users, `brew install uv` is the simplest route.
3. Download and unzip the source or clone the repo. Open Terminal in the folder containing this README and run

```sh
zsh Install.command
```

If the build reports missing SwiftUI macros, install Xcode and retry with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer zsh Install.command`.

The installer builds and opens **EdKest Narrator**. Click **Set Up** if prompted. The app installs its Python dependencies inside your user account. Its first reading downloads the [pinned model](https://huggingface.co/mlx-community/Qwen3-TTS-12Hz-0.6B-Base-bf16/tree/1eccf1cb2519b5a4e8a95b5f0544f3303568164f), about 2.5 GB. Leave extra space for the runtime, audio cache and exports.

For the Electron edition, install native Node.js 24 with npm and run

```sh
zsh Install.command electron
```

You can copy the generated apps to Applications on the same Mac. The native build is under `native/dist/` and the Electron build is under `desktop/dist/EdKest Studio-darwin-arm64/`. Each app contains its worker scripts. Electron requires its installer to prepare the Python environment on each machine.

## First reading

1. Choose **Record**. Speak the suggested lines naturally for 10–15 seconds in a quiet room. Or import a 3–30 second recording. WAV is a good starting format. Check that the transcript matches every word and save it.
2. Type or import a script. Separate paragraphs with blank lines. Select one paragraph and choose **Preview selection**. Try a line that was absent from the reference recording.
3. Generate a chapter. In Narrator, open **Passages** to audition a line, make a new take or export that passage as WAV or MP3. Repeated lines using the default voice share a take choice. An assigned voice has its own take choice. Adjusting pace and pauses reuses generated speech.
4. In Narrator, choose **Entire project** at the bottom of the right inspector. If the inspector is collapsed, open the **Chapter** or **Project** menu there. In Studio, use the scope menu beside Generate. If you stop, rerun with the same settings to reuse finished passages. Choose **Export** in Narrator or open **Takes** in Studio.

In Narrator, open **Marker guide** for examples and a copyable prompt. Insert `[[pause:0.5]]` between phrases for a half-second pause at the default setting. The **Pauses** slider scales the duration.

To use several voices, add a sample and transcript for each speaker. Set the project’s **Default voice**, then open **Passages** in Narrator or **Passage voices** in Studio. Choose a voice for each line that needs a different speaker. Choose **Default** to follow the project voice again.

Choose **Preview word** on a generated passage. Select the text, then set the start and end by ear. Compare the original with a quieter or longer version. The preview is temporary and leaves the saved take intact.

Repeated lines can have different speakers. Separate repeated paragraphs with blank lines so Narrator can keep each copy in its own passage. After an edit, check the resulting voice choices. Narrator flags passages where more than one speaker could match.

Older projects may have a single reading for several short paragraphs. Narrator keeps that grouping when splitting it would lose a voice assignment. If a combined reading splits into separate passages, you may need to generate them again.

Listen through for mispronunciations and missed or repeated words. Only reproduce voices you have permission to use. Tell listeners when the narration is synthetic.

## Make a song

Open **Singing** in either app. Import a backing track, choose a singer and enter one line of lyrics per phrase. Choose **Create melody** to draft a tune from the track’s harmony, then use **Preview tune** to hear the notes over the backing. You can also import a solo vocal guide or, in Narrator, hum along to the backing with headphones.

In Narrator, choose **Whole melody** or one phrase before humming. Choose **Practice** to follow the cues without using the microphone. The backing starts at the beginning of the trim. For a single phrase, choose **Start recording**, wait for **Hum now**, then follow the syllables until **Stop humming**. The line stops automatically. Listen to the recording, edit the detected notes or try another take before replacing anything. For a whole melody, leave a gap of at least 350 ms between lines and enter one lyric line per detected phrase.

Before accepting the notes you can change the octave, adjust pitches to the key or move starts near a half beat onto the grid. **Undo melody** restores the song from before the last accepted hum or guide. Use it before making another edit or closing the app.

Use **Record a voice** to collect syllables in Karaoke mode or import a phone recording. **Render mix** produces the vocal and backing mix. Use only recordings and voices you have permission to use. The [singing guide](docs/singing.md) covers timing, editing, phone import and score files.

## Command line

After either app completes setup, use the shared runtime from the source folder. Replace the three paths with your files.

```sh
py="$HOME/Library/Application Support/EdKest Narrator/Runtime/bin/python"
"$py" engine/cli.py --voice ~/Music/voice.wav --transcript ~/Music/voice.txt \
  --lang en --pace 0.95 --pause 0.6 --take 1 ~/Documents/chapter.txt
```

For CLI-only use, run `zsh engine/setup.zsh` first. The CLI accepts English and Russian. Pass several UTF-8 chapter files in reading order for a complete project.

## Privacy and storage

Software installation and model downloads use the internet. The app processes your scripts and voice locally. Data lives under `~/Library/Application Support/EdKest Narrator/` in ordinary files. The model weights normally live in the Hugging Face cache.

- **Narrator Library**, **Cache** and **Output** hold native projects, voices, log, cached passages and default exports.
- **Projects.json**, **Voices**, **Passages** and **Takes** hold Studio data, CLI references and renders. Takes include script copies.
- **Narrator Library/Singing** holds native song data. Studio keeps song settings in **Projects.json** and audio in **Singing**.
- **Runtime** holds Python and its dependencies. Removing an app leaves these files behind. Deleting a reference in the native library does not erase converted copies, generated passages or exports.

Older project folders are left untouched. Reimport your voice and chapter files to use them here. Keep private recordings, scripts, exported audio and unredacted logs out of public issues and Git history.

## Development

Read the [contribution guide](CONTRIBUTING.md), [code of conduct](CODE_OF_CONDUCT.md) and [security policy](SECURITY.md). For optional coding assistants, see [Start here](docs/team/START-HERE.md).

[Shared engine and worker protocols](docs/engine.md) · [Release checks](docs/release.md) · [Third-party components](THIRD_PARTY.md)

[Accessibility statement](ACCESSIBILITY.md)

Run `zsh tools/doctor.zsh` for preflight, `zsh tools/check.zsh` for portable tests and `zsh tools/native-check.zsh` for native smoke tests and packaging. For a Studio build without launching it, run `EDKEST_NO_OPEN=1 zsh Install.command electron`. The portable suite uses Node 24, Python 3.12, NumPy, Pyphen and FFmpeg or imageio-ffmpeg. The synthetic tests cover timing and file handling. Check microphone capture and voice quality on a Mac with real recordings.

## Team credits

- **Edward Stewart** leads the project, sets product direction and tests the apps on Mac.
- **OpenAI Codex** integrates changes, maintains the shared engine and verifies builds and tests.
- **Claude Code** develops and reviews SwiftUI features for Narrator.
- **Google Antigravity** independently reviews usability, implementation and test coverage.

The original project source and documentation are available under the [MIT License](LICENSE). Model weights and third-party binaries are acquired separately under their own terms.
