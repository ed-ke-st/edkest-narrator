# Singing workspace

Both desktop apps include a **Singing** tab alongside **Narration**, backed by `engine/singing.py`. It fits supplied vocal syllable clips to a timed melody and mixes them with a backing track, with draggable start/end waveform trimmers for clips and backing audio, plus visual phrase/note editing and JSON import/export.

## Singing from text

1. Choose a narration sample with its exact transcript or a syllable clip as your default singer. You can override the singer for each phrase. A longer, clean narration sample gives the model more information about the voice.
2. Import a backing track. The app estimates BPM and beat zero when it finds a steady pulse. Check the result against the track, especially if it has a pickup, a changing tempo or a half-time feel.
3. Enter lyrics, one phrase per line. The app suggests spelling divisions for English and Russian words and fits each piece to one note. These are approximate and may not match pronunciation. Review and edit the notes, or insert hyphens in a word to specify your own divisions. **Fit lyrics to notes** keeps the existing notes in order, adds one-beat notes as needed and removes unused notes. **Render mix** can fit pending lyrics for a single empty phrase. For multi-phrase songs, review the target and fit the words before rendering.
4. Adjust pitch, timing and singer in the note editor. Without an existing melody, new notes use the suggested or starting pitch. For fitted lines of 2–24 syllables up to 250 characters, the model tries the whole line locally. The engine estimates boundaries using quiet points and falls back to individual pieces for uncertain splits or edited labels. Mixed-language lines may need separate phrases. Exact matching clips take precedence. Drag notes in the piano roll vertically by semitones or horizontally in quarter beats. The waveform follows the backing trim and tempo. Use the note fields for precise lengths. The first render of new words can take time. Later renders reuse cached audio.

5. After changing lyrics, tempo or the track trim, check the timing before **Render mix**. Use **Timing tools → Fix overlaps** for the whole song or **Fit timing** on a single phrase. It places overlapping notes in sequence, limits each note to 0.1–12 seconds and shortens rests and notes if needed. It keeps existing pitches and phrase singers. If there is less than 0.1 second per note after beat zero, extend the trim, move beat zero earlier or shorten the lyrics.

Score JSON refers to local singers by ID. Import on the same installation to reuse them. Check singer assignments on another machine or in another client. The file does not include voice audio.

The app suggests trim boundaries and a pitch when it finds a clear voiced sound. It flags peaks near full scale as possible clipping. Use the trim button to apply the suggestion, or adjust the markers manually. Backing timing is recalculated relative to the suggested trim when you apply it.

## Create or import a melody

- **Create melody** analyzes the backing and drafts a tune for the lyrics. Use **Preview tune** to hear a synthesized tone over the track. Edit the key or chords, then apply the changes. **Try another** varies the tune and retains edited notes when their syllable positions still match.
- **Timing tools → Melody from a sung guide…** imports a solo vocal up to three minutes long. Align its start with the trimmed backing. The detector smooths vibrato, estimates overall tuning and looks for volume dips between repeated pitches. The confirmation shows the note count and reports tuning offsets above 30 cents. Review the roll before fitting words. A continuous repeated pitch may appear as one note.
- **Narrator → Timing tools → Hum the melody…** lets you practice a line with the backing before recording. Use headphones to keep the backing out of the microphone.

### Hum one line in time

1. Under **Melody to replace**, choose the phrase you want to redo. Check the target times and syllables. Times start at zero at the beginning of the trimmed backing, even if you selected a later phrase.
2. Choose **Practice**. The backing plays after four clicks with the microphone off. Wait through the countdown. At **Hum now**, follow the large syllable and the bar showing how long to hold it. **Rest** means to leave a gap. **Stop humming** marks the end of the line. Choose **End practice** to return.
3. Choose **Start recording**. Stay quiet until your cue. Hum one distinct note for each existing syllable. If two notes have the same pitch, separate them with a slight break. At the end of a selected line, stay quiet. Playback stops half a second after the last cue, subject to the track trim. For a whole melody choose **Finish recording** when done.
4. In **Review your take**, compare **Play recording** with **Play edited notes**. The second version plays tones at the edited pitches and times. Use the play button on a row to hear that part of the recording.
5. For a line with lyrics, match the note count to the syllables. **Remove** deletes a detection without moving later notes. **Split** divides a long note into equal durations. **Add missing cue** restores an original note when its time slot is clear. Change pitch with the stepper. **Undo edit** reverses the last change. **Another take** discards this attempt and starts a fresh count-in.
6. **Use this take** becomes available when the notes fit. It opens the final confirmation. Leave the pitch and timing controls unchanged to keep what you sang, or try a different octave, key or half-beat correction. Cancelling the confirmation returns to the editable take. Cancelling the review discards it. **Replace phrase** keeps the neighboring phrases. Listen with **Preview tune**. To revert, use **Undo melody** before making any other edit or quitting.

If the take crosses a neighboring phrase, compare the detected times with the target. An early start can come from sound picked up before the first cue. If the end is late, release the last note earlier. If the note count differs, listen for extra detections or two syllables that sounded like one long note. Device latency can affect alignment.

For **Whole melody**, existing notes are a guide. With a new song, hum freely and leave about half a second of silence between lines. After accepting the take, enter one lyric line per detected phrase and choose **Fit lyrics to notes**.


## Beat grid and tempo

Use **Update tempo…** to analyze the current trim and preview a new tempo for an older song. Accepting it changes the timing of existing notes. **Half time** and **Double time** adjust the pulse. **Undo tempo** restores the previous timing during the current session. Entering a BPM manually switches to a fixed grid.

The roll, guide import, preview and render use the saved beat times. Beat zero is measured from the trim start. Check the first beat and the end of the song by ear. A steady pulse can be easier to detect than the first beat of a bar.

## Recording and importing clips

Open **Record a voice → Karaoke**, choose a singer and a pack, and use headphones. **Start karaoke** plays reference pitches and saves accepted takes to the singer’s clip group. **Stop** ends the run. Review saved clips before rendering.

For a phone session, open the [recorder page](../web/karaoke.html) in a browser with microphone access over HTTPS. Save the ZIP and transfer it to your Mac. Choose **Import from phone…** in Karaoke and select the ZIP or the recorder’s WAV with embedded take information. Select the destination singer before importing. A reading can supply a missing voice sample. An existing sample takes priority. Check the import count and audition the clips.

Use **Select** in the sidebar to choose several clips. Command-click toggles individual clips, Shift-click selects a range and **Select group** selects a singer’s clips. Use **Assign** to move them to another singer or Unassigned. Choose the trash button and confirm the count to move the selected clips to the Trash. Lyrics and notes stay in the song.

## Recording tips

- **Syllable clips:** Use one clean, isolated syllable per clip (aim for 0.3–1.2 seconds) with a clear, steady vowel and minimal vibrato.
- **Trimming:** Drag the orange start and end markers tightly around the syllable to remove silence, mouth clicks, and breaths.
- **Backing alignment:** Set BPM and Beat 0 offset (seconds) to match the trimmed backing track.
- **Pitch range:** Stay within roughly 5–7 semitones of the clip's natural spoken pitch for the most natural tone.
- **Narration samples:** Use the same waveform trimmer on recorded or imported narration clips (aim for 10–15 seconds in a quiet room) and match the transcript word-for-word to the trimmed slice.

## Engine upgrades

The engine now uses formant-preserving multi-frame TD-PSOLA synthesis:

- Finds the strongest contiguous voiced vowel run and pitch-synchronous glottal epoch marks instead of looping one static cycle.
- Anchors onset and coda consonant edges directly to the detected vowel with smooth cosine/sine crossfades (no hard dip to zero).
- Traverses real vowel epochs across sustained notes (with gentle vibrato only on notes longer than 0.55 s) and avoids resampling/compressing grains on upward pitch shifts.
- Supports optional `backingStart`, `backingEnd`, `backingGain`, `vocalGain`, and per-clip `{file, start, end}` trimming, with clipped stereo mixing and WAV/MP3 export.

## Command-line usage

Save a score as `Local/singing/score.json` beside the voice clips (`Local/` is gitignored so test files and takes stay out of Git). This example tests two singers on the same pitch with a rest between them.

```json
{
  "bpm": 60,
  "offset": 0,
  "defaultVoice": "one",
  "voices": {
    "one": {"light": "one.wav"},
    "two": {"свет": "two.wav"}
  },
  "phrases": [
    {"notes": [{"beat": 0, "beats": 1, "midi": 60, "lyric": "light"}]},
    {"voice": "two", "notes": [{"beat": 2, "beats": 1, "midi": 60, "lyric": "свет"}]}
  ]
}
```

From the project directory, run the command with a backing track at least three seconds long:

```sh
py="$HOME/Library/Application Support/EdKest Narrator/Runtime/bin/python"
"$py" engine/singing.py Local/singing/score.json Local/singing/backing.wav Local/singing/first-take
```

The command writes a mono `Vocal.wav` and a stereo `Mix.wav` at 24 kHz. Both cover the (optionally trimmed) backing track. Choose a new folder for each take. Additional modes: `--stdin` (JSON `{score, backing, output, baseDir?}` on stdin) and `--export` (JSON `{source, dest, title?, author?}` on stdin).

The engine accepts one vocal line at a time, with notes of 0.1–12 seconds and MIDI pitches 40–81. Set `bpm` between 30 and 300 and `offset` in seconds from the trimmed start. An optional `beatGrid` array contains increasing times in seconds relative to beat zero, starting at zero. For example, `[0, 0.48, 1.01]` places beats 0, 1 and 2 at those times. Without a grid the engine uses the BPM. Text rendering uses the cached Qwen3-TTS model for English and Russian pronunciation.

### Transcript suggestions

The syllable clip editor can suggest an editable transcript of an imported or recorded voice using the locally installed Whisper base model and `whisper-cli`. Review the text before relying on it. The transcript describes the original recording and is saved with the clip. This does not yet align words to the audio or automatically create clips. Transcription accepts recordings up to three minutes.

### Extract several clips from one recording

Import or record audio in the syllable clip editor. The original waveform stays visible while you select and play a range. Enter a syllable and choose **Add selected region**, then repeat. You can also choose **Suggest regions** to start with audible passages. Those suggestions are not syllable labels or aligned speech. Select each row, listen, adjust its boundaries and enter its syllable. Start and end fields let you set precise times. Use **Update selected** after changing a selected range, then **Save selected clips**.

Clips saved together form a group. Choosing any clip from that group as the singer makes the group's labeled clips available by their exact lyrics. If multiple clips have the same lyric, the first is used. Each clip must be 0.15–10 seconds long. Suggested passages longer than 10 seconds are shortened to the first 10 seconds, so adjust or divide them before saving.

### Use a recorded lyric directly

Choose a narration voice whose complete sample contains the words you want to sing. Enter its exact transcript, then fit those same words in Singing. A short line of up to 24 syllables with clear pauses works best. For several lines recorded together, assign the same singer throughout. The engine first uses exact labeled clips, then tries to separate the matching recording at pauses or quiet points, and finally uses connected-speech alignment (spectral flux, voicing, and phonetic duration weights) when boundaries remain clear. It falls back to local synthesis when words differ or boundaries are unclear.

After rendering, each note row displays a source pill (`Recording`, `Clip`, `TTS phrase`, or `TTS word`) and the side panel summarizes the counts so you can verify whether your own recording or TTS was used.

### Align transcript to regions in the clip editor

In the syllable clip editor, after entering or suggesting a transcript, **Align transcript** estimates labeled syllable boundaries using silence detection or connected-speech alignment (`--align-regions`). Always audition and adjust the suggested boundaries before saving.

### Optional external Seed-VC refinement

Both apps include a collapsible **Voice refinement (External Seed-VC)** section in the Singing panel. It is strictly optional and **never bundles Seed-VC** (which is GPL-3.0) or any checkpoints:

1. Point **Seed-VC folder** to your own local checkout containing `inference.py` (when available, `../seed-vc-env/bin/python` or `.venv/bin/python` is auto-filled for **Seed-VC Python**).
2. Choose **Steps** (10–50, default 35), **Pitch shift** (-12 to +12 semitones), and leave **Offline only** enabled when your `checkpoints/hf_cache` folder already contains the model files.
3. Optionally pick a separate **Guide vocal** file; otherwise the engine refines the current take's rendered `Vocal.wav`.
4. Click **Refine with Seed-VC** (cancellable via **Stop**). The engine invokes `inference.py` with `--f0-condition True`, decodes the 44.1 kHz float32 output to 24 kHz mono `Vocal.wav`, validates finite/nonzero audio, and mixes it with your trimmed backing track into a new take's `Mix.wav`.

CLI mode: `singing.py --refine-seedvc` accepts a JSON object on stdin with `sourceVocal`, `targetVoice`, `backing`, `output`, `seedvcPython`, `seedvcDir`, and optional `steps`, `semiToneShift`, `cfgRate`, `backingStart`, `backingEnd`, `backingGain`, `vocalGain`, and `offline`.

### Interactive controls, pinch-to-zoom & Spacebar playback

- **Active focus area:** Clicking inside **Syllable clips**, **Backing track**, or **Phrases & melody** highlights that area with a strong orange border (no extra shadow). Clicking outside an active text input unfocuses it.
- **Singer-grouped syllable clips:** Default and per-phrase singer pickers show only **Voices**. Syllable clips are grouped under collapsible Singer sections (plus **Unassigned**), so clips assigned to a Singer are reused automatically across songs and phrases. Drag clips by their grip handle to reorder them or drop onto another Singer header to reassign them. Clip lookup is case-insensitive (`do` matches `Do`).
- **Targeted lyrics & per-phrase timing:** When a song has multiple phrases, use the **Lyrics** target picker (`All phrases`, `Phrase 1`, `Phrase 2`, …) to limit **Fit lyrics to notes** to the chosen phrase. Each phrase card has its own **Fit timing** button (fitting only between neighboring phrases), while **Fix overlaps** resolves overlaps and overflow across the song. It leaves valid timing alone.
- **Collapsible & draggable phrases and syllables:** Collapse phrases to keep longer songs tidy, drag phrase cards by their grip handle to reorder (automatically reflowing beats with a 0.5-beat gap), and drag syllable note rows to reorder within a phrase or move between phrases.
- **Spacebar playback:** When keyboard focus is outside text fields, dialogs and clip selection controls, pressing **Space** toggles playback for the active area (sequential clip playback for **Syllable clips**, trimmed backing preview for **Backing track**, or playhead-synced mix/backing preview for **Phrases & melody**).
- **Syllable clip transport:** **Previous**, **Play/Pause**, and **Next** buttons sit above the clip list and support sequential playback across clips.
- **Piano roll pinch-to-zoom & pill highlight:** Use a trackpad pinch gesture (or `−` / `%` / `+` buttons) to zoom continuously from 50% to 250%. The currently playing note pill highlights as the playhead crosses it, and a **Mix outdated** notice appears after edits until you re-render.
- **Word-aware alignment:** When reusing a multi-word phrase recording or phrase TTS output, the engine now aligns word boundaries before splitting multi-syllable words via phonetic DP and uses a 10 ms RMS envelope trim in `sing_syllable` so stray clicks do not shift syllables late relative to their pills.

### Guided syllable recording (do–re–mi & auto-cleanup)

Choose **Record a voice** under **Syllable clips** to practice a pack. Common choices include

- **Solfege (do–ti):** `do`, `re`, `mi`, `fa`, `so`, `la`, `ti` with optional reference pitch playback (`C4`–`B4`).
- **Core vowels:** `ah`, `eh`, `ee`, `oh`, `oo`, `la`, `na`, `mm`.
- **Song's missing syllables:** Unique lyrics from your current song that do not yet have a matching clip.

Each recording is automatically cleaned via `clean_clip` (`singing.py --clean-clip`): DC offset and sub-bass rumble (< 75 Hz) are removed, leading/trailing silence is trimmed, vowel presence is validated, gentle fades are applied, and peak level is normalized to -2 dBFS. Clips recorded in one guided session share a group ID so selecting any clip from the pack exposes all of its syllables.

### Adding singers & longer reading samples in Singing

- **Add a new singer directly:** Both normal recording and guided recording include **`+ New singer…`** in the **Singer** dropdown (and in **Default singer**). Enter a name to create a clip-only singer profile (`(clips)`) immediately; recording a longer sample upgrades that same singer ID into a full voice reference usable across both Singing and Narration.
- **Syllables vs. Longer sample (3–30 s):** Both recording dialogs include a mode toggle. **Longer sample** shows selectable reading prompts (**English**, **Russian**, **My own words**) and trims 3–30 s with the waveform trimmer instead of syllable auto-cleanup. In Guided mode, **Save & continue to syllables →** saves the reference sample and immediately switches to syllable recording for that singer.
- **Collapsible side panes:** Both **Narration** and **Singing** support collapsing the left sidebar and right inspector into compact 48 px icon-only rails (with expand and quick-action icons). Collapse state persists across launches.

## First timing pass

Fit the lyrics first. Place the first note near the intended entrance, then choose **Spread over backing**. Review the tempo and vocal range before applying. This replaces manual rests and durations across the trimmed track, keeping pitches and singers. The engine tracks changes in the pulse, groups lines near four-beat boundaries, and leaves room to breathe. It assumes the lyrics fill the remaining backing. For an instrumental break, unusual meter or a particular tune, use a guide melody or adjust the notes manually.

## Singing from a reading

Choose a Narration voice with a clean reading and accurate transcript. Enable **Prefer whole phrases** to try connected speech before isolated clips for that singer. Keep lines to 24 syllables or fewer and fit the lyrics again after changing the words. A matching performance can supply the words directly. Otherwise the local model speaks the line in the reference voice. If a slice is unusable, the renderer still tries a matching clip or individual synthesis. A solfege scale can supply sustained vowels but cannot teach the pronunciation of new words by itself.

## Keep sections instrumental

New backing imports can suggest quiet opening and closing bars and a quieter break. For an existing backing, click **Suggest** with an empty list. These are estimates based on relative loudness in four-beat groups. Review the orange shading, edit start and end in seconds from the original file, or use **Add at playhead**. Clear removes the whole list. Trimming keeps the marks anchored to the source recording.

Apply **Spread over backing** to redistribute the notes around those regions, then render again. Only whole beats outside the marked areas are used, so gaps can extend slightly beyond the marks. Manual edits and Fix overlaps can still place notes in those areas.

## Singer profile

1. Select an existing Narration voice with a clear spoken reading and its accurate transcript. To create a new voice, one possible reading is “Early this morning, a cool breeze shook the leaves. We walked slowly past the old stone bridge and watched the river turn gold.”
2. Open **Record a voice** and select **Singer profile** and that voice. Sing ah, eh, ee, oh and oo at a comfortable steady pitch for one to two seconds each. Each take needs at least half a second of continuous detected voicing. The check cannot verify which vowel you sang.
3. Choose that singer in the song. Enable **Prefer whole phrases** for connected speech and **Use sung vowels** to blend the profile into long generated vowels. Render again. Compare with the latter option off.

The five recordings are ordinary singer clips labeled sustain-ah through sustain-oo. Keep these labels. The last matching profile clip in the singer list wins. The renderer compares broad frequency bands and blends a similar sample into the middle of a stretched vowel. Short notes, direct recordings and isolated lyric clips bypass the blend. The spoken reading still supplies pronunciation. This process does not train a model.

## Record a missing sound during a render

If the model cannot produce a usable syllable after two tries, or a note has no usable clip or reference, the render pauses. The recorder shows the assigned singer, note number, target pitch, original lyric and a pronunciation suggestion. For example, sing “eye” for “I” or add a short “ah” after “s”. The original lyric stays unchanged.

Press **Record** to start the microphone, stop when ready, then preview or re-record. **Save & resume** saves the cleaned clip for this singer and retries the paused note. The same singer can reuse that sound later in the song. **Cancel render** discards unfinished output. Keep the app open while paused. Completed notes are held in memory and do not survive quitting the app.
