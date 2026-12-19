#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
family="$1"
[[ "$family" == iPhone || "$family" == iPad ]]
app=build/simulator/KhaledHQ.app
[[ -x "$app/KhaledHQ" ]] || bash build.sh simulator
id="$(xcrun simctl list devices available -j | python3 -c '
import json, sys, re
data=json.load(sys.stdin)["devices"]
opts=[]
for rt,devs in data.items():
    if "iOS-" not in rt:continue
    ver=tuple(map(int,re.findall(r"[0-9]+",rt.split("iOS-")[-1])))
    for d in devs:
        if d["isAvailable"] and d["name"].startswith(sys.argv[1]):
            opts.append((ver,d["name"],d["udid"]))
if not opts:raise SystemExit("No matching iOS Simulator installed")
print(max(opts)[2])' "$family")"
xcrun simctl bootstatus "$id" -b
bundle=com.raad67.khaledhq.mobile.simcheck
xcrun simctl terminate "$id" "$bundle" >/dev/null 2>&1 || true
xcrun simctl install "$id" "$app"
dir="$(xcrun simctl get_app_container "$id" "$bundle" data)/Documents"
mkdir -p build/test
trap 'xcrun simctl shutdown "$id" || true' EXIT
for caseName in one minute rotation; do
echo "Testing $family $caseName"
xcrun simctl terminate "$id" "$bundle" >/dev/null 2>&1 || true
rm -f "$dir/self-test.json"
xcrun simctl launch "$id" "$bundle" --test-video "$caseName"
for _ in $(seq 1 200); do
    if [[ -s "$dir/self-test.json" ]]; then break; fi
    sleep 1
done
if [[ ! -s "$dir/self-test.json" ]]; then
    xcrun simctl spawn "$id" log show --last 3m --predicate 'process == "KhaledHQ"' | tail -n 100 || true
    echo "Simulator did not complete the export" >&2
    exit 1
fi
cp "$dir/self-test.json" "build/test/$family-$caseName.json"
cat "$dir/self-test.json"
python3 - "$dir" "$family" "$caseName" <<'PY'
import pathlib,sys,json,shutil,struct
folder=pathlib.Path(sys.argv[1])
data=json.loads((folder/"self-test.json").read_bytes())
case=sys.argv[3]
width,height,n,audio={"one":(640,360,60,True),"minute":(320,180,1800,False),"rotation":(360,640,60,True)}[case]
assert data["passed"] and data["audio"]==audio and data["count"]==n and data["declared"]==10*n,data
assert data["width"]==width and data["height"]==height,data
p=folder/data["result"]
buf=p.read_bytes()
assert b"TK8vY5VqBA6hUlo1yuGvNA" in buf and b"pasp" not in buf[:buf.index(b"mdat")]
assert b"avc1" in buf and (b"mp4a" in buf[:buf.index(b"mdat")])==audio
p0=buf.index(b"stsz")
assert struct.unpack_from(">I",buf,p0+12)[0]==10*n
shutil.copyfile(p,"build/test/"+sys.argv[2]+"-"+case+".mp4")
print("  OK",sys.argv[2],case,n,"frames")
PY
done
