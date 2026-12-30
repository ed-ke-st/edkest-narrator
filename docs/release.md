# Release checklist

## Before making the source public

- [ ] Run `bash tests/check.sh` with Node 24, Python 3.12, NumPy, Pyphen and FFmpeg or imageio-ffmpeg. The tests use artificial tones. They cannot establish speech quality.
- [ ] Build both clients on a clean M-series Mac. Move the apps to Applications, rename the checkout, then relaunch both. Verify the app can start with an empty voice library, accept a denied mic request, import a WAV and play back a real recording.
- [ ] Check the first download and a fresh generation in each offered language. Compare a native single-passage retake with a full Electron take. Disconnect the network and render a novel sentence from the cached model.
- [ ] Try a two-chapter project. Stop midway, resume and check both exported formats in a separate player. Compare fresh and cached takes.
- [ ] In both apps, import a drifting backing track, update the tempo, undo it and reopen the saved song. Compare the roll, tune preview and rendered mix near the end. Verify that **Try another** preserves an edited pitch.
- [ ] Check solo guide import, including M4A in Studio. In Narrator, test humming with wired and Bluetooth headphones, cancellation and device changes. Check the count-in against beat zero.
- [ ] Record a Karaoke pack and import a phone ZIP. Check cancellation, failed saves, existing singer samples and clip assignment. Verify multi-selection, keyboard focus, VoiceOver and moving clips to the Trash.
- [ ] Review and commit the npm lockfile from a trusted clean build and lock the tested Python dependency graph. Confirm contributor permissions for both clients and the shared engine.
- [ ] Inspect all tracked files and Git history for recordings, scripts, artwork, credentials, machine paths and third-party material. Keep user projects outside the repository. Only attach redacted diagnostic output to issues.
- [ ] Review the MIT attribution, the README and any branch protection settings. The optional GitHub Actions Mac build is manual and uses a hosted runner.

## Before offering a standalone download

- [ ] Make the Python runtime self-contained or provide guided first-run installation. Test on a second Mac without Node, Python, Homebrew, uv or an AI assistant.
- [ ] Review the actual dependency licenses and ship required notices and any corresponding source or offers. Check the FFmpeg binary separately. Review each client’s bundled resources.
- [ ] Sign and notarize the release, verify microphone permissions after updates, and test the download on a clean account.
- [ ] Publish clear system requirements, measured setup size, known limitations and a sample generated with permission.
