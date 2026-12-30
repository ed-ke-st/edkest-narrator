#!/bin/zsh
set -eu
cd -- "${0:A:h}"
umask 077
export PATH="$PATH:/opt/homebrew/bin:/opt/homebrew/opt/python@3.12/bin:/usr/local/bin:$HOME/.local/bin"
unset PYTHONHOME PYTHONPATH
home="$HOME/Library/Application Support/EdKest Narrator"
mkdir -p "$home"
runtime="$home/Runtime"
if [[ $(uname -s) != Darwin || $(uname -m) != arm64 ]]; then
  echo "Use an M-series Mac in native arm64 mode."
  exit 1
fi
if [[ -x "$runtime/bin/python" ]] && cmp -s requirements.txt "$runtime/.ready" && "$runtime/bin/python" -B -c 'from mlx_audio.tts.utils import load_model; import imageio_ffmpeg, numpy, pyphen'; then
  exit 0
fi
if command -v uv >/dev/null; then
  if [[ ! -x "$runtime/bin/python" ]]; then uv venv --python 3.12 "$runtime"; fi
  uv pip install --python "$runtime/bin/python" -r requirements.txt
else
  if [[ ! -x "$runtime/bin/python" ]]; then
    for candidate in python3.12 python3.13 python3.11 python3; do
      if command -v "$candidate" >/dev/null && "$candidate" -c 'import sys, platform; sys.exit(not ((3,11)<=sys.version_info[:2]<=(3,13) and platform.machine()=="arm64"))'; then
        "$candidate" -m venv "$runtime"
        break
      fi
    done
  fi
  if [[ ! -x "$runtime/bin/python" ]] || ! "$runtime/bin/python" -m pip --version; then
    echo "Install uv (brew install uv) or a native Python 3.12 with pip and try again."
    exit 1
  fi
  # Older bundled pip versions can reject dependency extra markers such as "music".
  "$runtime/bin/python" -c 'import pip; exit(0 if int(pip.__version__.split(".")[0]) >= 25 else 1)' || \
    "$runtime/bin/python" -m pip install --no-input "pip==26.3.1"
  "$runtime/bin/python" -m pip install --no-input --upgrade-strategy only-if-needed -r requirements.txt
fi
"$runtime/bin/python" -B -c 'from mlx_audio.tts.utils import load_model; import imageio_ffmpeg, numpy, pyphen'
cp requirements.txt "$runtime/.ready"
