#!/usr/bin/env bash
# Builds the app, uses it in the newest iPhone simulator of Xcode and saves the pictures
# to build/bilder. Needs a Mac and a generated Xcode project.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
DEVICE=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
found = [(r, d) for r, l in json.load(sys.stdin)["devices"].items() if "iOS" in r for d in l if d["name"].startswith("iPhone")]
version = lambda r: [int(n) for n in r.split("iOS-")[1].split("-")]
runtime, device = max(found, key=lambda x: (version(x[0]), x[1]["name"].endswith("Pro"), x[1]["name"]))
print("{}, iOS {}".format(device["name"], ".".join(map(str, version(runtime)))), file=sys.stderr)
print(device["udid"])')
xcrun simctl boot "$DEVICE" 2>/dev/null || true
SETTINGS=(-project Funkblick.xcodeproj -scheme Funkblick -destination "id=$DEVICE" -derivedDataPath build/sim
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-)
xcodebuild "${SETTINGS[@]}" build-for-testing > build/simulator.log 2>&1 \
  || { grep -E "error:|BUILD" build/simulator.log | sort -u | head -60; exit 1; }
xcrun simctl bootstatus "$DEVICE" -b > /dev/null
xcrun simctl status_bar "$DEVICE" override --time "9:41" --batteryState charged --batteryLevel 100 || true
xcrun simctl install "$DEVICE" build/sim/Build/Products/Debug-iphonesimulator/Funkblick.app
xcrun simctl privacy "$DEVICE" grant location-always com.funkblick.app
xcrun simctl location "$DEVICE" set 52.5219,13.4132
rm -rf build/test.xcresult build/anhaenge
RESULT=0
xcodebuild "${SETTINGS[@]}" -resultBundlePath build/test.xcresult test-without-building 2>&1 | tee build/test.log \
  | grep -E "Test Case.*(passed|failed)|error:|Executed|TEST" || RESULT=$?
grep -q "TEST EXECUTE SUCCEEDED" build/test.log || RESULT=1
mkdir -p build/bilder
xcrun xcresulttool export attachments --path build/test.xcresult --output-path build/anhaenge
python3 - <<'P'
import json, re, shutil
for test in json.load(open("build/anhaenge/manifest.json")):
    for a in test["attachments"]:
        name = re.sub(r"_\d+_[0-9A-F-]{36}", "", a["suggestedHumanReadableName"])
        shutil.copy("build/anhaenge/" + a["exportedFileName"], "build/bilder/" + name)
P
ls build/bilder
exit $RESULT
