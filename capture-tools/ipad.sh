#!/bin/bash
set -euo pipefail
export CI=true
export HOMEBREW_NO_AUTO_UPDATE=1
root="$PWD"
out="$root/capture-output"
src="$(mktemp -d)/release"
mkdir -p "$out"
rev=0e46f4e312a7d8fa210639329769bff9e8a184ae
git cat-file -e "$rev^{commit}" 2>/dev/null || git fetch --no-tags --depth=1 origin "$rev"
git worktree add --detach "$src" "$rev"
cd "$src"
test "$(git rev-parse HEAD)" = "$rev"
test "$(xcodebuild -version | tail -1)" = 'Build version 17F113'
flutter --version --machine > "$root/flutter-version.json"
python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["frameworkVersion"] == "3.50.0"' "$root/flutter-version.json"
flutter pub get --enforce-lockfile
git diff --exit-code -- pubspec.lock
flutter build ios --simulator --debug --no-pub --build-name=1.0.1 --build-number=5 --dart-define-from-file=PRODUCTION/config/public-store.json
app="$src/build/ios/iphonesimulator/Runner.app"
test -d "$app"
python3 - "$app" <<'PY'
from pathlib import Path
import sys, plistlib
app=Path(sys.argv[1])
def plist(path): return plistlib.loads(path.read_bytes())
p=plist(app/'Info.plist')
assert (p['CFBundleShortVersionString'],p['CFBundleVersion'],p['CFBundleIdentifier'])==('1.0.1','5','com.masjidkhalidbinwaleed.masjidKhalidApp')
assert p['CFBundleSupportedPlatforms']==['iPhoneSimulator']
assert plist(app/'GoogleService-Info.plist')==plist(Path('ios/Runner/GoogleService-Info.plist'))
PY
# Keep enrollment and notification callables off the network on this disposable VM.
# Public Firestore and Storage reads remain available to the unmodified app.
printf '%s\n' '127.0.0.1 us-central1-masjid-khalid-app.cloudfunctions.net firebaseinstallations.googleapis.com fcmregistrations.googleapis.com fcm.googleapis.com identitytoolkit.googleapis.com' | sudo -n tee -a /etc/hosts >/dev/null
if ! command -v maestro >/dev/null; then brew install mobile-dev-inc/tap/maestro; fi
cd "$root"
python3 capture-tools/screens.py "$app" "$out"
