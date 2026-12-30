# Third-party components

The MIT license in this repository covers the original project code and documentation. No model weights, voice samples or vendor binaries are distributed in this source tree.

| Component | Purpose | Upstream information |
| --- | --- | --- |
| Qwen3-TTS 0.6B Base, MLX BF16 | Speech generation | [Pinned snapshot, Apache-2.0](https://huggingface.co/mlx-community/Qwen3-TTS-12Hz-0.6B-Base-bf16/tree/1eccf1cb2519b5a4e8a95b5f0544f3303568164f) |
| MLX Audio | Model loading and synthesis | [Python release, MIT](https://pypi.org/project/mlx-audio/0.6.13/) |
| Electron and Electron Packager | Desktop runtime and local builds | [Electron](https://github.com/electron/electron), [Packager](https://github.com/electron/packager) |
| Pyphen | English and Russian lyric splitting | [Python release](https://pypi.org/project/pyphen/0.17.2/) |
| FFmpeg and imageio-ffmpeg | Audio conversion, timing and MP3 output | [FFmpeg licensing](https://ffmpeg.org/legal.html), [Python distribution](https://pypi.org/project/imageio-ffmpeg/0.8.2/) |

The engine prefers an installed FFmpeg executable and otherwise uses the one provided by imageio-ffmpeg. Check the actual binary, build flags, linked codecs and bundled notices before distributing a compiled app. Preserve the licenses and notices for the exact versions shipped. This table lists direct dependencies. A binary release needs a full inventory.
