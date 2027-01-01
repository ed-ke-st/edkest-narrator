# Release checklist

## Source release

The source is public as an alpha. Ticked items were reviewed on 1 January 2027 at 359573a. Repeat them when the affected files or settings change.

- [x] Run `bash tests/check.sh` with Node 24, Python 3.12, NumPy, Pyphen and FFmpeg or imageio-ffmpeg. The tests use artificial tones. They cannot establish speech quality. The [Source checks workflow](https://github.com/ed-ke-st/edkest-narrator/actions/workflows/checks.yml) runs them on every pull request and push to main.
- [x] Commit the npm lockfile from a clean build. Studio was built with the current lockfile in [PR #37](https://github.com/ed-ke-st/edkest-narrator/pull/37).
- [x] Inspect all tracked files and Git history for recordings, scripts, artwork, credentials, machine paths and third-party material. Keep user projects outside the repository. Only attach redacted diagnostic output to issues. The review covered every published branch and pull request, using a file listing and pattern searches. The only media files are the two README screenshots, which show demo content.
- [x] Review the MIT attribution, the README and any branch protection settings. Changes to main need a pull request and a passing portable check. Force pushes and deletion are blocked. The optional GitHub Actions Mac build is manual and uses a hosted runner.

## Still to check in the source alpha

These checks were not all finished before the source became public. Ticked items passed hands-on checks on local test builds in late December 2026 and have not all been repeated on the current main. Tick an item only when every part of it has been checked.

- [ ] Build both clients on a clean M-series Mac. Move the apps to Applications, rename the checkout, then relaunch both. Verify the app can start with an empty voice library, accept a denied mic request, import a WAV and play back a real recording.
- [ ] Check the first download and a fresh generation in each offered language. Compare a native single-passage retake with a full Electron take. Disconnect the network and render a novel sentence from the cached model.
- [ ] Try a two-chapter project. Stop midway, resume and check both exported formats in a separate player. Compare fresh and cached takes.
- [x] In Narrator, import a drifting backing track, update the tempo, undo it and reopen the saved song. Verify that **Try another** preserves an edited pitch.
- [x] In Studio, update the tempo and undo it.
- [ ] In Studio, check the beat grid against a drifting backing track, reopen the saved song and verify that **Try another** preserves an edited pitch.
- [ ] In both apps, compare the roll, tune preview and rendered mix near the end of a drifting song.
- [x] Import a solo guide in both apps, including M4A in Studio. Cancel once, then replace the melody.
- [x] In Narrator, hum a melody with headphones. Check the note timing and cancel during the count-in, recording and confirmation.
- [ ] In both apps, check by ear that a held guide note stays whole and repeated notes stay separate.
- [ ] In Narrator, repeat humming with both wired and Bluetooth headphones and with device changes. Check the count-in against beat zero.
- [x] In Studio, record a Karaoke pack, stop it midway and import a phone ZIP.
- [x] In both apps, select several clips, assign them together and move clips to the Trash.
- [x] In Studio, select clips from the keyboard and with VoiceOver.
- [ ] In Narrator, record a full Karaoke pack, import a phone ZIP, and check clip selection from the keyboard and with VoiceOver.
- [ ] In both apps, cancel a phone import, check failed saves and confirm that an existing singer sample is kept. In Studio, check keyboard focus after assigning clips.
- [ ] Lock the full Python dependency graph. `engine/requirements.txt` pins the main packages, but not everything they install.
- [ ] Confirm contributor permissions for both clients and the shared engine.

## Before offering a standalone download

- [ ] Make the Python runtime self-contained or provide guided first-run installation. Test on a second Mac without Node, Python, Homebrew, uv or an AI assistant.
- [ ] Review the actual dependency licenses and ship required notices and any corresponding source or offers. Check the FFmpeg binary separately. Review each client’s bundled resources.
- [ ] Sign and notarize the release, verify microphone permissions after updates, and test the download on a clean account.
- [ ] Publish clear system requirements, measured setup size, known limitations and a sample generated with permission.
