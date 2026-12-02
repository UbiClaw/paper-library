#!/bin/zsh
set -euo pipefail

repository_root="$(cd "$(dirname "$0")/.." && pwd)"
source "$repository_root/shared/updates/link-macos-sdk.sh"
destination_root="${1:-$repository_root/dist}"
app_bundle="$destination_root/Paper Library.app"
zip_path="$destination_root/Paper-Library.zip"
temporary_directory="$(mktemp -d)"
staged_app="$temporary_directory/Paper Library.app"
staged_zip="$temporary_directory/Paper-Library.zip"
scratch_directory="$temporary_directory/swift-build"
trap 'rm -rf "$temporary_directory"' EXIT

cd "$repository_root"
release_version="$(python3 -c 'import json; print(json.load(open("scripts/release.json"))["version"])')"
release_build="$(python3 -c 'import json; print(json.load(open("scripts/release.json"))["build"])')"
swift_build_arguments=(--disable-keychain -c release --scratch-path "$scratch_directory")
# Allow a stable SDK when a beta Command Line Tools SDK is incomplete.
if [[ -n "${MACOS_SDK_PATH:-}" ]]; then
  swift_build_arguments+=(--sdk "$MACOS_SDK_PATH")
fi
swift build "${swift_build_arguments[@]}" "${macos_sdk_link_flags[@]}"

mkdir -p "$destination_root"
mkdir -p "$staged_app/Contents/MacOS" "$staged_app/Contents/Resources" "$staged_app/Contents/Frameworks"

cp "$scratch_directory/release/PaperLibrary" "$staged_app/Contents/MacOS/PaperLibrary"
ditto "$scratch_directory/release/Sparkle.framework" "$staged_app/Contents/Frameworks/Sparkle.framework"
cp "$scratch_directory/artifacts/sparkle/Sparkle/LICENSE" "$staged_app/Contents/Resources/Sparkle-LICENSE"
cp "$repository_root/LICENSE" "$staged_app/Contents/Resources/LICENSE"
cp "PaperLibrary/Info.plist" "$staged_app/Contents/Info.plist"
ditto "Sources/PaperLibrary/Resources/LibrarySeed" "$staged_app/Contents/Resources/LibrarySeed"

if ! otool -l "$staged_app/Contents/MacOS/PaperLibrary" | grep -q '@executable_path/../Frameworks'; then
  install_name_tool -add_rpath '@executable_path/../Frameworks' "$staged_app/Contents/MacOS/PaperLibrary"
fi

/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable PaperLibrary" "$staged_app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier ${BUNDLE_ID:-com.hoonably.PaperLibrary}" "$staged_app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleName Paper Library" "$staged_app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${APP_VERSION:-$release_version}" "$staged_app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER:-$release_build}" "$staged_app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion 14.0" "$staged_app/Contents/Info.plist"

iconset="$temporary_directory/AppIcon.iconset"
swift "$repository_root/shared/icons/render-app-icon.swift" \
  "$repository_root/website/assets/product-icon.svg" "$iconset"
iconutil -c icns "$iconset" -o "$staged_app/Contents/Resources/AppIcon.icns"
/usr/libexec/PlistBuddy -c "Delete :CFBundleIconName" "$staged_app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$staged_app/Contents/Info.plist"
xattr -cr "$staged_app"

codesign --verify --deep --strict --verbose=2 "$staged_app/Contents/Frameworks/Sparkle.framework"
uv run --no-project python -B "$repository_root/shared/signing/persistent.py" sign \
  "$repository_root" "$staged_app" --entitlements "PaperLibrary/PaperLibrary.entitlements"

codesign --verify --deep --strict --verbose=2 "$staged_app"
if ! otool -L "$staged_app/Contents/MacOS/PaperLibrary" | grep -q '@rpath/Sparkle.framework/Versions/B/Sparkle'; then
  print -u2 "The app executable is not linked to Sparkle."
  exit 65
fi
if [[ "${PAPER_LIBRARY_APP_ONLY:-0}" == 1 ]]; then
  if [[ -n "${PAPER_LIBRARY_SPARKLE_TOOLS:-}" ]]; then
    mkdir -p "${PAPER_LIBRARY_SPARKLE_TOOLS:h}"
    ditto "$scratch_directory/artifacts/sparkle/Sparkle/bin" "$PAPER_LIBRARY_SPARKLE_TOOLS"
  fi
  [[ ! -e "$app_bundle" ]]
  ditto --norsrc "$staged_app" "$app_bundle"
  codesign --verify --deep --strict "$app_bundle"
  exit 0
fi

# Keep the exact resolved Sparkle tools after the isolated Swift scratch build is removed.
ditto "$scratch_directory/artifacts/sparkle/Sparkle/bin" "$destination_root/.sparkle-tools"
rm -rf "$app_bundle"
rm -f "$zip_path"
ditto -c -k --sequesterRsrc --keepParent "$staged_app" "$staged_zip"
cp "$staged_zip" "$zip_path"

# DMG is the human-facing installer; the exact ZIP remains the Sparkle payload.
"$repository_root/scripts/build-mac-dmg.sh" "$staged_app" "$destination_root"

ditto --norsrc "$staged_app" "$app_bundle"
xattr -cr "$app_bundle" || true
# Some File Provider-backed folders attach Finder metadata shortly after a
# bundle appears. Verify again after that window and keep only the ZIP if the
# destination changed the signed app.
sleep 1
if codesign --verify --deep --strict --verbose=2 "$app_bundle" 2>/dev/null; then
  print "Built and verified $app_bundle"
else
  rm -rf "$app_bundle"
  print "Skipped the loose app because the destination modified its signature; use the verified ZIP instead"
fi
print "Created verified archive $zip_path"
