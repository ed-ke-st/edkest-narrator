#!/bin/zsh
set -eu
cd -- "${0:A:h}"
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin"
if [[ $(uname -s) != Darwin || $(uname -m) != arm64 ]]; then
  echo "This build requires an Apple silicon Mac. Run from a native Terminal session."
  exit 1
fi
case "${1:-native}" in
  native)
    zsh native/build.sh
    target="$PWD/native/dist/EdKest Narrator.app"
    ;;
  electron)
    if ! command -v npm >/dev/null || ! node -e 'process.exit(Number(process.arch!=="arm64" || parseInt(process.version.slice(1))<24))'; then
      echo "Electron requires Node 24+ with npm. Omit the electron flag for SwiftUI."
      exit 1
    fi
    zsh engine/setup.zsh
    cd desktop
    if [[ -f package-lock.json ]]; then
      npm ci --no-fund --no-audit
    else
      npm install --no-fund --no-audit
    fi
    node build.mjs
    target="$PWD/dist/EdKest Studio-darwin-arm64/EdKest Studio.app"
    ;;
  *) echo "Usage: zsh Install.command [native|electron]"; exit 2 ;;
esac
echo "Built $target"
if [[ "${EDKEST_NO_OPEN:-0}" != 1 ]]; then open "$target"; fi
