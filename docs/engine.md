# Shared engine

The desktop renderer sends one job through a restricted Electron preload bridge. The main process starts a local Python worker. A second client can use the same worker without installing Electron or running a web service.

## Calling the worker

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

Use a fresh 13-digit Unix timestamp in milliseconds for every job. The desktop history uses that format to identify take folders. Pass one string per chapter. For preview or chapter mode, send just the selected text. Supported modes are preview, chapter and book. Language is en or ru. Pace runs from 0.75 to 1.25, paragraph pauses from 0 to 2 seconds and takes from 1 to 99.

Stdout carries one JSON record per line. Progress includes done, total and message. A successful result names the completed folder inside Takes. Failure emits an error and exits nonzero. Read stderr separately for model and dependency messages. Stop the worker process group to cancel. Completed passages survive a stop. A single writer lock protects concurrent rendering. Each client should own its own draft store unless they coordinate edits.

## Comparing clients

Keep the WAV bytes, transcript, text, chapter boundaries, language, take, engine revision and model revision fixed. Test a new cache first, then repeat with saved passages. Compare the prepared text, pitch, pace, pauses and output metadata. Identical audio can come from cache reuse or the same seeded generation. It cannot establish that two clients use identical code.

To add another interface, keep its code in a separate directory and run the same tests against the worker. Compare the UX on a clean account, including first recording, editing, offline use, export and recovery from cancellation.
