# Shared engine

Both Mac apps use the same Qwen checkpoint and model wrapper in `engine/narrator.py`. They deliberately have separate project formats, text segmentation, seeds and take caches. A shared lock serializes generation. Quit one app before long jobs in the other if memory is tight.

## SwiftUI worker

The native app keeps `engine/native_worker.py` alive, sends JSON lines and listens for events by request ID. The worker handles narration, singing, analysis, lyric fitting, audio export and cancellation. It unloads the model after five idle minutes. Each app build includes a copy of the engine source (including `singing.py` and `melody.py`), so rebuild both after changing Python. See `tests/test_native.py` for executable examples.

Native default-voice retakes are keyed by passage text within a project. An explicit assignment has its own take choice. Expressiveness adjusts the sampling temperature. It cannot guarantee a particular emotional delivery. Playback and export use a pause multiplier.

Each chapter can carry an optional `assignments` array. Each entry contains the planned `text`, zero-based `occurrence` among identical passages in that chapter, a `voice` object with audio path and transcript, and a `variant` number. The same mapping applies to plan, generate and export. A single-passage request can use `onlyIndex` for the index in the plan.

A native plan lists the saved `takes` of each passage for the current voice and settings. `variants` and `counts` give the chosen take and how many may exist. If the chosen number has no audio, the latest saved take is used. `readings` maps passage text to a `pin` or `last` file name, and an assignment can carry the same fields. A `pin` is a reading the user picked. It wins over the current settings and is not generated again. A `last` reading is used only when the current settings have none, and generating replaces it. A request with `onlyIndex` reads the exact take and ignores both. In a plan, `current` is false when the file comes from other settings or another voice.

Cache file names are hashes, so the project records the voice, settings and take of each reading. `search` in a plan lists settings and voices to try, which finds readings made before the project kept that list.

After an edit, Native can send the previous chapter as `previousText` alongside the original assignments. The plan returns updated assignments. Studio accepts a parallel `previousTexts` array with one previous chapter or null per chapter. Both workers match unchanged and moved passages and carry the speaker forward on one-to-one replacements and splits.

Native may also send `kept`, an array of `[oldStart, newStart, length]` spans in Unicode code points describing text the editor observed surviving unchanged between `previousText` and `text`. Validated spans can distinguish an insertion before one repeated passage from an insertion after it. The same chapter fields apply to planning, generation, preview and export. Missing, invalid or insufficient spans use the existing conservative matching and review warnings. A client must only send spans from trustworthy edit events; matching strings alone cannot identify which identical passage was inserted.

Native planning keeps repeated blank-line paragraphs separate from adjacent short paragraphs. Existing voice assignments on a combined passage retain the older layout when splitting it would remove that assignment. Other previously combined readings can need generation for the new, separate text. Studio and CLI grouping are unchanged.

A repeated or merged line can leave more than one possible speaker. The native plan then keeps the likeliest one and lists those passages in `review` as `text` and `occurrence` pairs. Native saves the list with the chapter and sends it back as `review` on later edits, so a flag follows its line until the user picks or keeps a voice. Studio uses the same matching and does not show the list yet.

## Singing and melody

Both clients send a score with a BPM, a beat-zero offset in seconds from the trimmed start and an optional `beatGrid`. The grid starts at zero and stores the time of each beat relative to beat zero. `BeatTimeline` in `engine/singing.py` interpolates fractional beats and extends the first or last interval beyond the grid. Older scores use the fixed BPM.

| Native operation | Studio worker mode | Result |
| --- | --- | --- |
| `analyze` | `--analyze` | Suggested trim, pitch or backing tempo and beat times |
| `melody` | `--melody` | Guide notes and estimated tuning in cents |
| `timing` | `--timing` | Repaired notes, tracked timing or tempo changes |
| `compose` | `--compose` | Phrases, key, chords and the grid used for composition |
| `melody_preview` | `--melody-preview` | A tone preview mixed with the backing |

Studio passes JSON to `engine/singing.py` through the main process. The engine reads the backing from the local library. Composition and preview use `engine/melody.py`. A generated melody is editable before rendering. The native humming sheet records a temporary guide and sends it through the same detection operation as an imported file.

Run `tests/test_singing.py` for guide, timing and render checks and `tests/test_melody.py` for harmony, variation and preview checks. Both use synthetic audio.

## Electron and CLI worker

The Electron renderer sends one job through a restricted Electron preload bridge. The main process starts a local Python worker. The CLI calls the same rendering functions directly.

### Calling the Electron worker

Run `engine/render.py` with the narration Python runtime. Write one UTF-8 JSON object to stdin and close the stream. The worker expects a mono 24 kHz PCM16 reference WAV at `Voices/<voice>.wav` under the application data directory. Use a short lowercase ID with letters, digits or hyphens. The CLI shows how to convert a local reference using FFmpeg. Use an isolated `EDKEST_HOME` directory for testing.

```json
{
  "id": "1800000000000",
  "mode": "preview",
  "title": "First reading",
  "voice": "my-sample",
  "transcript": "Replace this with the exact words in the sample.",
  "lang": "en",
  "texts": ["The weather looked perfectly reasonable until I opened the door."],
  "take": 1,
  "pace": 1.0,
  "pause": 0.45
}
```

Use a fresh 13-digit Unix timestamp in milliseconds for every job. The desktop history uses that format to identify take folders. Pass one string per chapter. Supported modes are preview, chapter and book. Language is en or ru. Pace runs from 0.75 to 1.25, paragraph pauses from 0 to 2 seconds and takes from 1 to 99.

Studio accepts an optional `assignments` array with one list per chapter. Each entry contains the planned `text`, zero-based `occurrence` and sample ID as `voice`. Supply a `transcripts` object keyed by assigned sample ID. To get the passage list, run `python -B engine/render.py --plan` with a JSON string containing one chapter on stdin. For a mixed-voice preview, send the full chapter and a `preview` object with the selected `text` and preceding `prefix`. A single-voice preview can send just the selected text.

Stdout carries one JSON record per line. Progress includes done, total and message. A successful result names the completed folder inside Takes. Failure emits an error and exits nonzero. Read stderr separately for model and dependency messages. Stop the worker process group to cancel. Completed passages survive a stop. A single writer lock protects concurrent rendering. Each client should own its own draft store unless they coordinate edits.

## Comparing clients

Keep the WAV bytes, transcript, text, chapter boundaries, language, take, engine revision and model revision fixed. Test a new cache first, then repeat with saved passages. Compare the prepared text, pitch, pace, pauses and output metadata. Identical audio can come from cache reuse or the same seeded generation. It cannot establish that two clients use identical code.

To add another interface, keep its code in a separate directory and run the same tests against the worker. Compare the UX on a clean account, including first recording, editing, offline use, export and recovery from cancellation.
