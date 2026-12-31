#!/bin/zsh
# Builds "EdKest Narrator.app" under native/dist. Needs Xcode or its command line tools.
set -eu
cd -- "${0:A:h}"
root="$PWD/dist"
mkdir -p "$root"
app="$root/EdKest Narrator.app"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
new="$work/EdKest Narrator.app"
mkdir -p "$new/Contents/MacOS" "$new/Contents/Resources" "$work/icon.iconset"

swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx14.0 \
  -o "$new/Contents/MacOS/Narrator" Sources/*.swift &
compile=$!
swift icon.swift "$work/icon.png"
for s in 16 32 128 256 512; do
  sips -z $s $s "$work/icon.png" --out "$work/icon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$work/icon.png" --out "$work/icon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$work/icon.iconset" -o "$new/Contents/Resources/Narrator.icns"
wait $compile

plist="$new/Contents/Info.plist"
plutil -create xml1 "$plist"
set_key() { plutil -insert "$1" -string "$2" "$plist"; }
set_key CFBundleExecutable Narrator
set_key CFBundleIdentifier com.edkest.narrator.swiftui
set_key CFBundleName "EdKest Narrator"
set_key CFBundlePackageType APPL
set_key CFBundleShortVersionString 0.2.0
set_key CFBundleVersion 2
set_key CFBundleIconFile Narrator
set_key LSMinimumSystemVersion 14.0
set_key NSMicrophoneUsageDescription "Narrator records voice samples to use for your narration. They stay on this Mac."
cp ../engine/{narrator.py,native_worker.py,singing.py,melody.py,requirements.txt,marker-prompt.txt,setup.zsh} "$new/Contents/Resources/"
plutil -insert NSHighResolutionCapable -bool true "$plist"
codesign --force --sign - "$new"
codesign --verify --deep "$new"
if [[ -e "$app" ]]; then
  # Only replace our generated build, never an unrelated app or project folder.
  [[ -f "$app/Contents/Info.plist" && "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == com.edkest.narrator.swiftui ]] || exit 1
  mv "$app" "$work/previous.app"
fi
mv "$new" "$app"
echo "Built $app"
