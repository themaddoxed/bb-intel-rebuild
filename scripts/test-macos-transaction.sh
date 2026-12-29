#!/bin/bash
set -euo pipefail
helper="$1"
root="$(mktemp -d "${TMPDIR:-/tmp}/bb.XXXXXX")"
root="$(cd "$root" && pwd -P)"
trap 'rm -rf "$root"' EXIT
# Minimal LaunchServices applications; no BB workspace/data touched.
cat > "$root/fixture.swift" <<'SWIFT'
import AppKit
import Darwin
// Let LaunchServices observe a finished launch before sending readiness.
let app = NSApplication.shared
let observer = NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: app, queue: .main) { _ in
  let args=CommandLine.arguments
  if let arg = args.first(where: { $0.hasPrefix("--bb-intel-health=") }) {
    let dir = URL(fileURLWithPath: String(arg.dropFirst("--bb-intel-health=".count)))
    let token = args.first(where: { $0.hasPrefix("--bb-intel-token=") })!.dropFirst("--bb-intel-token=".count)
    let mode = dir.deletingLastPathComponent().lastPathComponent
    if mode == "failed" { exit(1) }
    let data = try! JSONSerialization.data(withJSONObject: ["token": String(token), "version": "0.53.0", "pid": getpid()])
    try! data.write(to: dir.appendingPathComponent("healthy.json"), options: .atomic)
    DispatchQueue.main.asyncAfter(deadline: .now() + (mode == "unstable" ? 1 : 10)) { exit(0) }
  } else {
    let marker = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("restored")
    try! Data(String(getpid()).utf8).write(to: marker, options: .atomic)
    DispatchQueue.main.asyncAfter(deadline: .now()+1) { exit(0) }
  }
}
app.run()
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
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
}
for mode in healthy failed unstable; do
  mkdir "$root/$mode"
  target="$root/$mode/bb.app"; txn="$root/$mode/.bb-intel-update-test"
  mkdir "$txn"
  make_app "$target" old
  make_app "$txn/candidate.app" new
  echo "$mode user settings" > "$root/$mode/settings"
  cp "$root/$mode/settings" "$txn/reference"
  sleep 1 & pid=$!
  python3 - "$target" "$txn" "$pid" <<'PY'
import json,sys,pathlib
target,txn,pid=sys.argv[1:]
pathlib.Path(txn,'transaction.json').write_text(json.dumps(dict(target=target,version="0.53.0",oldPid=int(pid),token="a"*64,failedPath=txn+"/failed.json")))
PY
  echo "Testing $mode"
  "$helper" "$txn"
  cmp "$txn/reference" "$root/$mode/settings"
  if [[ "$mode" == failed ]]; then
    test ! -e "$txn/healthy.json"
  else
    test -s "$txn/healthy.json"
  fi
  if [[ "$mode" == healthy ]]; then
    test "$(cat "$target/label")" = new
    test "$(cat "$txn/backup.app/label")" = old
    test ! -e "$root/$mode/restored"
    sleep 6
  else
    test "$(cat "$target/label")" = old
    test "$(cat "$txn/rejected.app/label")" = new
    python3 -c 'import json,sys; assert json.load(open(sys.argv[1])) == {"version":"0.53.0"}' "$txn/failed.json"
    for i in {1..50}; do [[ -s "$root/$mode/restored" ]] && break; sleep 0.1; done
    test -s "$root/$mode/restored"
    sleep 2
  fi
done
echo 'macOS LaunchServices replacement and rollback fixtures passed'
