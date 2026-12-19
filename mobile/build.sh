#!/usr/bin/env bash
# Mac: bash build.sh [device|simulator]. For device builds from Linux, set
# IOS_SYSROOT to a local iOS SDK and put clang++ and ld64.lld in PATH.
set -euo pipefail
cd "$(dirname "$0")"
mode=${1:-device}
case "$mode" in
  device)    sdk=iphoneos; target=arm64-apple-ios16.0; base=build/device/Payload ;;
  simulator) sdk=iphonesimulator; target="$(uname -m)-apple-ios16.0-simulator"; base=build/simulator ;;
  *) echo "Choose device or simulator" >&2; exit 2 ;;
esac
out="$base/KhaledHQ.app"
mkdir -p "$base"
rm -rf "$out"
mkdir "$out"
cp Resources/* Licenses/* "$out/"
cp iOS/Info.plist "$out/Info.plist"
flags="-std=c++17 -fobjc-arc -fblocks -O2 -fvisibility=hidden -Wno-deprecated-declarations -Wall -Wextra"
frameworks=""
for fw in Foundation UIKit QuartzCore PhotosUI UniformTypeIdentifiers AVFoundation AudioToolbox CoreGraphics CoreImage CoreMedia CoreVideo CoreFoundation Accelerate; do
  frameworks="$frameworks -framework $fw"
done
if [[ "$(uname -s)" == Darwin ]]; then
  root="$(xcrun --sdk "$sdk" --show-sdk-path)"
  if [[ "$mode" == simulator ]]; then
    flags="$flags -DHQ_SIM_TEST=1"
    cp Tests/Clips/* "$out/"
    /usr/libexec/PlistBuddy -c "Set :CFBundleSupportedPlatforms:0 iPhoneSimulator" "$out/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.raad67.khaledhq.mobile.simcheck" "$out/Info.plist"
    /usr/libexec/PlistBuddy -c "Delete :UIRequiredDeviceCapabilities" "$out/Info.plist"
  fi
  xcrun --sdk "$sdk" clang++ -target "$target" -isysroot "$root" $flags \
    Core/*.cpp iOS/*.mm $frameworks -Wl,-dead_strip -o "$out/KhaledHQ"
  plutil -convert binary1 "$out/Info.plist"
  if [[ "$mode" == simulator ]]; then
    codesign --force --sign - "$out"
  fi
else
  [[ "$mode" == device && -d "$IOS_SYSROOT" ]]
  mkdir -p build/obj
  for unit in Core/*.cpp iOS/*.mm; do
    clang++ -target "$target" -isysroot "$IOS_SYSROOT" $flags -DUSE_UIKIT_PUBLIC_HEADERS=1 \
      -Werror -c "$unit" -o "build/obj/$(basename "$unit").o"
  done
  ld64.lld -arch arm64 -platform_version ios 16.0 "$IOS_SDK_VERSION" -syslibroot "$IOS_SYSROOT" \
    -dead_strip -no_adhoc_codesign -x -o "$out/KhaledHQ" build/obj/Container.cpp.o build/obj/Timing.cpp.o \
    build/obj/App.mm.o build/obj/Processor.mm.o -lc++ -lSystem -lobjc $frameworks
  python3 - "$out/Info.plist" <<'PY'
import plistlib,sys,pathlib
p=pathlib.Path(sys.argv[1]); info=plistlib.loads(p.read_bytes())
p.write_bytes(plistlib.dumps(info,fmt=plistlib.FMT_BINARY))
PY
fi
chmod 755 "$out/KhaledHQ"
file "$out/KhaledHQ"
if [[ "$mode" == device ]]; then
  (cd build/device && rm -f ../KhaledHQ-iOS.ipa && zip -q -r ../KhaledHQ-iOS.ipa Payload)
  python3 Tests/check_ipa.py build/KhaledHQ-iOS.ipa
fi
