# EdKest Narrator

Record a few sentences. Paste a script. Listen to a paragraph in your own voice before committing to a whole chapter.

A local narration editor for Apple silicon Macs. The desktop app and command line share a Python engine built around Qwen3-TTS and MLX Audio. English and Russian are available as separate scripts. You supply the text for each language.

**Source alpha.** The current installer builds an Electron app on your Mac. You need development tools for setup. No AI assistant, API key or speech subscription is required. There is no standalone signed download yet.

## Build on a Mac

Use a native arm64 Terminal session. Install Node.js 24 with npm, uv and the Apple command line tools. If you have Homebrew, `brew install node@24 uv` installs the two packages. Put Node 24 on PATH if your package manager has not already done so. Use `xcode-select --install` if the Apple tools are missing.

From the unzipped source folder or a checkout, run

```sh
zsh Install.command
```

The installer creates a separate Python 3.12 runtime, installs desktop dependencies, builds the app and opens it. Copy the built app from `desktop/dist/EdKest Narrator-darwin-arm64/` into Applications if desired. Transferring that app alone to another Mac will not set up the Python runtime there.

The first generation downloads [the model](https://huggingface.co/mlx-community/Qwen3-TTS-12Hz-0.6B-Base-bf16/tree/1eccf1cb2519b5a4e8a95b5f0544f3303568164f), about 2.5 GB. Leave extra disk space for dependencies, application builds, saved recordings and generated takes.

## Try a reading

1. Choose **Record**. Read the suggested lines naturally and stop after 10–15 seconds. Or use **Import** and type the exact spoken words. The reference must be 3–30 seconds long. WAV is the simplest import format.
2. Save your voice and press **Preview passage**. Select a different sentence to preview just that selection. The text editor accepts pasted text and imported UTF-8 files.
3. Adjust **Pace** or **Paragraph pause** to change timing. Increase **Take** for a fresh performance. Saved passages can be reused when the text, voice, transcript, language and take still match.
4. Choose **Generate chapter**, or use its arrow to read the entire project in the selected language. After stopping, run the same job again to reuse completed passages.
5. Compare recordings under **Takes**. Export MP3 or 24 kHz mono WAV. Whole-project renders with multiple chapters also save each chapter separately.

Review the output for missed words, incorrect stress and unexpected repetitions. Only use voices you have permission to reproduce. Tell listeners when a recording is synthetic.

## Command line

After a desktop install you can use the same runtime. Replace the three example paths with files on your Mac.

```sh
py="$HOME/Library/Application Support/EdKest Narrator/Runtime/bin/python"
"$py" engine/cli.py --voice ~/Music/voice.wav --transcript ~/Music/voice.txt \
  --lang en --pace 0.95 --pause 0.6 --take 1 ~/Documents/chapter.txt
```

For a CLI-only install, use `uv venv --python 3.12 .venv` and `uv pip install --python .venv/bin/python -r engine/requirements.txt`. Set `py=.venv/bin/python` in the example. Pass several chapter files in the order you want them read.

## Where the files go

The app keeps drafts, transcripts, reference audio, generated passages and finished takes under `~/Library/Application Support/EdKest Narrator/`. The CLI also stores a converted reference WAV. The folder button opens **Takes**. Model files normally live in the Hugging Face cache. These files are local and unencrypted. Keep them out of source control and use care when sharing backups or logs.

Software setup and model downloads use the internet. Speech generation runs on the Mac. The app has no audio upload step. Removing the app leaves its data on disk. Quit before moving data and back up any recordings you want to keep.

## Development

- [Engine and client interface](docs/engine.md)
- [Release checks](docs/release.md)
- [Third-party software](THIRD_PARTY.md)

The project source is available under the [MIT License](LICENSE).
