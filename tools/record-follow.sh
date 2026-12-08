#!/bin/bash
# Called after simulator tests. Capture real provider event replays and a
# separate UI-driven takeover / resume demonstration on the same desktop.
set -euo pipefail
out="$PWD/build/screens/follow"
mkdir -p "$out"
app=$(find "$HOME/Library/Developer/Xcode/DerivedData" -path '*/Debug-iphonesimulator/MusaControl.app' -print -quit)
test -d "$app"
xcrun simctl bootstatus "$SIM" -b
xcrun simctl install "$SIM" "$app"
container=$(xcrun simctl get_app_container "$SIM" "$BUNDLE_ID" data)
capture="$container/Documents/FollowRecording"
mkdir -p "$capture"
movie_pid=
stop_movie() {
  if [[ -n "$movie_pid" ]]; then
    kill -INT "$movie_pid" 2>/dev/null || true
    wait "$movie_pid" || true
    movie_pid=
  fi
}
trap stop_movie EXIT
for provider in codex claude gemini; do
  xcrun simctl terminate "$SIM" "$BUNDLE_ID" 2>/dev/null || true
  # The folder is private to the disposable simulator.
  find "$capture" -maxdepth 1 -type f -delete
  cp "../tools/test/follow-captures/$provider/"* "$capture/"
  xcrun simctl io "$SIM" recordVideo --codec=h264 --force "$out/$provider.mp4" > "$out/$provider-recorder.log" 2>&1 &
  movie_pid=$!
  xcrun simctl launch "$SIM" "$BUNDLE_ID" -UITestFixtures -FollowRecording -appearance dark
  for ((n=0; n<95; n++)); do
    [[ -s "$capture/metrics.json" ]] && break
    sleep 1
  done
  stop_movie
  cp "$capture/metrics.json" "$out/$provider-metrics.json"
  test -s "$out/$provider.mp4"
done
xcrun simctl terminate "$SIM" "$BUNDLE_ID" 2>/dev/null || true
xcrun simctl io "$SIM" recordVideo --codec=h264 --force "$out/takeover-resume.mp4" > "$out/takeover-recorder.log" 2>&1 &
movie_pid=$!
xcodebuild test-without-building -project MusaControl.xcodeproj -scheme MusaControl \
  -destination "id=$SIM" -parallel-testing-enabled NO -only-testing:MusaControlUITests/MusaControlUITests/testDesktopWorkflow \
  -resultBundlePath build/follow-workflow.xcresult CODE_SIGNING_ALLOWED=NO > build/follow-workflow.log 2>&1
stop_movie
test -s "$out/takeover-resume.mp4"
