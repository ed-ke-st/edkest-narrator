#!/bin/zsh
set -u
cd -- "${0:A:h:h}"
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin"
echo "EdKest Narrator  /  local development check"
echo "System   $(uname -sm)"
if [[ $(uname -s) == Darwin ]]; then
  sw_vers -productVersion
  xcode-select -p || echo "Apple command line tools missing"
  xcrun swiftc --version || echo "Swift unavailable"
else
  echo "Native builds and MLX generation require an M-series Mac."
fi
for tool in git node npm uv python3 claude; do
  if command -v "$tool" >/dev/null; then
    echo "$tool   $("$tool" --version 2>/dev/null | head -1)"
  else
    echo "$tool   missing from this shell"
  fi
done
if command -v claude >/dev/null; then
  if claude auth status >/dev/null 2>&1; then
    echo "Claude Code authentication reported ready."
  else
    echo "Check Claude Code in Terminal with claude auth status. Sign in with claude auth login if needed."
  fi
fi
py="$HOME/Library/Application Support/EdKest Narrator/Runtime/bin/python"
if [[ -x "$py" ]]; then
  echo "Narrator runtime   $("$py" --version)"
else
  echo "Narrator runtime   not set up yet"
fi
echo "Git checkout   $(git rev-parse --short HEAD)"
git status --short --branch
