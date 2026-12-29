#!/bin/bash
set -euo pipefail
helper="$1"
root="$(mktemp -d)"
root="$(cd "$root" && pwd -P)"
trap 'rm -rf "$root"' EXIT
# Minimal LaunchServices applications; no BB workspace/data touched.
cat > "$root/fixture.swift" <<'SWIFT'
import Foundation
import Darwin
let args=CommandLine.arguments
if args.contains(where:{$0.hasPrefix("--bb-intel-health=")}) {
  if FileManager.default.fileExists(atPath:Bundle.main.bundlePath+"/fail"){exit(1)}
  let dir=String(args.first(where:{$0.hasPrefix("--bb-intel-health=")})!.dropFirst(18))
  let token=String(args.first(where:{$0.hasPrefix("--bb-intel-token=")})!.dropFirst(17))
  let data=try! JSONSerialization.data(withJSONObject:["token":token,"version":"0.53.0","pid":getpid()])
  try! data.write(to:URL(fileURLWithPath:dir+"/healthy.json"),options:.atomic)
  Thread.sleep(forTimeInterval:8)
}
SWIFT
swiftc -swift-version 5 -target x86_64-apple-macos13.0 "$root/fixture.swift" -o "$root/fixture"
make_app(){
  local dir="$1" label="$2"
  mkdir -p "$dir/Contents/MacOS"
  cp "$root/fixture" "$dir/Contents/MacOS/bb"
  printf '%s' "$label" > "$dir/label"
  cat > "$dir/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.bb.intel-update-fixture</string>
<key>CFBundleExecutable</key><string>bb</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleName</key><string>bb-update-fixture</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSBackgroundOnly</key><true/>
</dict></plist>
PLIST
}
for mode in healthy failed; do
  mkdir "$root/$mode"
  target="$root/$mode/bb.app"; txn="$root/$mode/.bb-intel-update-test"
  mkdir "$txn"
  make_app "$target" old
  make_app "$txn/candidate.app" new
  if [[ "$mode" == failed ]]; then touch "$txn/candidate.app/fail"; fi
  sleep 1 & pid=$!
  python3 - "$target" "$txn" "$pid" <<'PY'
import json,sys,pathlib
target,txn,pid=sys.argv[1:]
pathlib.Path(txn,'transaction.json').write_text(json.dumps(dict(target=target,version="0.53.0",oldPid=int(pid),token="a"*64,failedPath=txn+"/failed.json")))
PY
  "$helper" "$txn"
  if [[ "$mode" == healthy ]]; then
    test "$(cat "$target/label")" = new
    test "$(cat "$txn/backup.app/label")" = old
    sleep 4
  else
    test "$(cat "$target/label")" = old
    test "$(cat "$txn/rejected.app/label")" = new
    test -s "$txn/failed.json"
  fi
done
echo 'macOS LaunchServices replacement and rollback fixtures passed'
