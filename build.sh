#!/bin/bash
# Builds build/Screen Stitch.app. Pass --install to copy it into ~/Applications (or the folder given after it). A running
# copy keeps running and offers Restart to Update.
set -euo pipefail
cd "$(dirname "$0")"

# The certificate from make-signing-cert.sh gives every build the same identity, so macOS keeps its Screen
# Recording and microphone permissions; without it, builds are signed ad hoc. Installing from a terminal offers to
# create it once, and .no-signing-cert records a "no".
identity="Screen Stitch Local Signing"
if [[ "${1:-}" == "--install" && -t 0 && ! -e .no-signing-cert ]] && ! security find-certificate -c "$identity" >/dev/null 2>&1; then
  echo "macOS forgets Screen Recording permission each time an ad hoc signed app is rebuilt."
  read -r -p "Create a local signing certificate (adds one to your login keychain) so it survives updates? [y/N] " answer ||
    answer=""
  if [[ "$answer" =~ ^[Yy] ]]; then
    ./make-signing-cert.sh
  else
    touch .no-signing-cert
    echo "OK, signing ad hoc. Run ./make-signing-cert.sh any time to set it up."
  fi
fi

app="build/Screen Stitch.app"
rm -rf build
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/AppIcon.iconset

swiftc -O -wmo -swift-version 5 -parse-as-library -target arm64-apple-macos15.0 \
  Sources/*/*.swift -o "$app/Contents/MacOS/ScreenStitch"
plist="$app/Contents/Info.plist"
cp Info.plist "$plist"
# The build number counts the commits up to this one, so it grows with main. Restart to Update compares the commit, and
# Check for Updates pulls and builds in this folder.
plutil -replace CFBundleVersion -string "$(git rev-list --count HEAD 2>/dev/null || echo 1)" "$plist"
if commit=$(git rev-parse HEAD 2>/dev/null); then
  plutil -replace ScreenStitchCommit -string "$commit" "$plist"
  plutil -replace ScreenStitchSource -string "$(pwd -P)" "$plist"
fi
# What Restart to Update lists, from the running build's commit to this one.
git log -n 100 --format='%H %s' > "$app/Contents/Resources/Changes.txt" 2>/dev/null || true

swiftc -O make-icon.swift -o build/make-icon
build/make-icon build/icon.png
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" build/icon.png --out "build/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) build/icon.png --out "build/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns build/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"

if security find-certificate -c "$identity" >/dev/null 2>&1; then
  codesign --force --sign "$identity" "$app"
else
  codesign --force --sign - "$app"
fi

if [[ "${1:-}" == "--install" ]]; then
  apps="${2:-$HOME/Applications}"
  mkdir -p "$apps"
  # As a running copy's path has it, with any symlinks resolved.
  apps=$(cd "$apps" && pwd -P)
  target="$apps/Screen Stitch.app"
  # Move it into place whole, so a running copy never finds half a build where it runs from.
  staged="$apps/.Screen Stitch.app.installing"
  replaced="$apps/.Screen Stitch.app.replaced"
  rm -rf "$staged" "$replaced"
  cp -R "$app" "$staged"
  if [[ -e "$target" ]]; then
    mv "$target" "$replaced"
  fi
  mv "$staged" "$target"
  rm -rf "$replaced"
  echo "Installed $target"
  # Matches the app alone, not its text-finding workers, which run the same executable with arguments.
  if pgrep -f "^$target/Contents/MacOS/ScreenStitch\$" >/dev/null; then
    echo "Screen Stitch is open. Click Restart to Update in its window to use this build."
  fi
fi
