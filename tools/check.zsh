#!/bin/zsh
set -eu
cd -- "${0:A:h:h}"
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin"
runtime="$HOME/Library/Application Support/EdKest Narrator/Runtime/bin"
if [[ -x "$runtime/python" ]]; then
  export PATH="$runtime:$PATH"
elif [[ -x .venv/bin/python ]]; then
  export PATH="$PWD/.venv/bin:$PATH"
fi
if ! command -v python >/dev/null || ! python -c "import numpy" 2>/dev/null; then
  echo "Run zsh engine/setup.zsh first, or use a Python environment with NumPy and FFmpeg."
  exit 1
fi
bash tests/check.sh
