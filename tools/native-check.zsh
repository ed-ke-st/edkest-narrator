#!/bin/zsh
# Compile and verify this checkout without starting either client or opening the mic.
set -eu
set -o pipefail
cd -- "${0:A:h:h}"
if [[ $(uname -s) != Darwin || $(uname -m) != arm64 ]]; then
  print -u2 "Native checks require an Apple silicon Mac in arm64 mode."
  exit 2
fi
# Mask normal macOS user and temporary paths in build output before reporting it.
(
echo "Checking Swift compiler and macOS SDK"
xcrun swiftc --version
xcrun --sdk macosx --show-sdk-version
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library -target arm64-apple-macosx14.0 \
  native/Sources/Engine.swift native/Sources/Store.swift native/Sources/Karaoke.swift tests/NativeSmoke.swift \
  -o "$work/NativeSmoke"
node tests/test_karaoke_web.cjs "$work/phone.zip"
NARRATOR_PHONE_ZIP="$work/phone.zip" "$work/NativeSmoke"
zsh native/build.sh
app="$PWD/native/dist/EdKest Narrator.app"
plutil -lint "$app/Contents/Info.plist"
test -n "$(plutil -extract NSMicrophoneUsageDescription raw "$app/Contents/Info.plist")"
test -x "$app/Contents/MacOS/Narrator"
codesign --verify --deep --strict "$app"
for file in narrator.py native_worker.py singing.py melody.py requirements.txt marker-prompt.txt setup.zsh; do
  cmp "engine/$file" "$app/Contents/Resources/$file"
done
echo "Native build, local signature, microphone description and resources verified."
) 2>&1 | sed -E 's|/Users/[^/]+/|~/|g; s|(/private)?/var/folders/[^/]+/[^/]+/|<temp>/|g'
