#!/bin/zsh
set -eu
cd -- "${0:A:h}"
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin"
unset PYTHONHOME PYTHONPATH
if [[ $(uname -s) != Darwin || $(uname -m) != arm64 ]]; then
  echo "This build needs an M-series Mac running a native arm64 Terminal session."
  exit 1
fi
if ! command -v uv >/dev/null || ! command -v npm >/dev/null || ! node -e 'process.exit(Number(process.arch!=="arm64" || parseInt(process.version.slice(1))<24))'; then
  echo "Use a native Node.js 24+ with npm, plus uv. With Homebrew, run brew install node uv."
  exit 1
fi
home="$HOME/Library/Application Support/EdKest Narrator"
mkdir -p "$home"
chmod 700 "$home"
echo '1/3 · Preparing the local Python runtime'
if [[ ! -x "$home/Runtime/bin/python" ]]; then
  uv venv --python 3.12 "$home/Runtime"
fi
uv pip install --python "$home/Runtime/bin/python" -r engine/requirements.txt
"$home/Runtime/bin/python" -B -c 'from mlx_audio.tts.utils import load_model; import imageio_ffmpeg, numpy'
echo '2/3 · Installing desktop build tools'
cd desktop
if [[ -f package-lock.json ]]; then
  npm ci --no-fund --no-audit
else
  npm install --no-fund --no-audit
fi
echo '3/3 · Building the app'
node build.mjs
target="$PWD/dist/EdKest Narrator-darwin-arm64/EdKest Narrator.app"
echo "Built $target"
if [[ "${EDKEST_NO_OPEN:-0}" != 1 ]]; then open "$target"; fi
