# Changelog

## Unreleased

### Narrator

- Follow a countdown and live syllable cues when humming. Preview a take, remove extra notes, split long notes or restore missing cues before accepting. Replace one phrase or a whole melody, fit lyrics by line, adjust octave, key and timing, and undo the last accepted take before further edits.
- Keep held final hummed notes within the backing, validate whole-song and phrase guide imports, and exclude cues that cannot render.
- Keep repeated short paragraphs separate and follow the original voice and reading when a duplicate is pasted. Stopping a new take restores the previous choice even if the original moved.

- Choose the current chapter or entire project in either inspector layout. Preview a selection or the first passage, and use ⌘Return for the main action.
- Keep singing clips in their saved order after reopening. Song JSON imports restore default and per-phrase singer profiles that exist in the library.
- Keep narration shortcuts in Narration. Block deletion during active work and stop playback for deleted items.
- Limit suggested trims to the editor range. Undo tempo restores the previous BPM, offset and beat grid.
- Preview a selected word with manual timing, volume and duration controls.
- Keep every reading of a passage after the style, expressiveness or voice changes. Older takes stay playable, show what made them and can be picked again. Update reads only the passages that use earlier settings.
- Start from a narration style: Neutral, Calm storytelling, Clear instruction or Energetic announcement. Your own settings stay available under Custom.

### Studio

- Fix the single-passage export buttons, which did nothing in chapters with more than one passage.
- Fix **Copy AI prompt** in the marker guide.

### Shared engine

- **Try another** preserves the rhythm of edited phrases when syllables still match and checks timing before returning the variation.

### Earlier changes in this source alpha

- Export a single passage as WAV or MP3. Use pause markers and the marker guide to prepare scripts.
- Preserve speaker assignments through edits. Narrator flags ambiguous matches for review.
- Refine tracked beats and ask before replacing an existing melody in Narrator.

See [PR #31](https://github.com/ed-ke-st/edkest-narrator/pull/31) and [PR #27](https://github.com/ed-ke-st/edkest-narrator/pull/27) for verification details and outstanding checks.
