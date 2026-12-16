#!/bin/bash
# Install the app with HealthKit and Files support on teams awaiting App Group registration.
set -euo pipefail
cd "$(dirname "$0")/.."
team="${1:?Provide the Apple development team ID}"
device="${2:?Provide the paired iPhone UDID}"
build="${PACEFOLIO_DEVICE_BUILD:-${TMPDIR:-/tmp}/PacefolioPhoneBuild}"
work="$(mktemp -d "${TMPDIR:-/tmp}/pacefolio.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
python3 - "$work" <<'PY'
from pathlib import Path
import plistlib
import shutil
import sys

root = Path.cwd()
work = Path(sys.argv[1])
project = Path('Pacefolio.xcodeproj')
shutil.copytree(project, work / project, ignore=shutil.ignore_patterns('xcuserdata'))
shutil.copytree('App', work / 'App')
for child in ('Sources', 'Tests', 'Package.swift', 'Package.resolved'):
    (work / child).symlink_to(root / child)
pbx = work / project / 'project.pbxproj'
text = pbx.read_text()
# Remove the app's dependency on the incoming share extension and its embed phase.
text = text.replace(', C0000000000000000000000E);', ');')
text = text.replace('dependencies = (C00000000000000000000009);', 'dependencies = ();')
pbx.write_text(text)
for name, key in [('Pacefolio.entitlements', 'com.apple.security.application-groups'), ('Info.plist', 'InboxGroup')]:
    path = work / 'App' / name
    settings = plistlib.loads(path.read_bytes())
    settings.pop(key)
    path.write_bytes(plistlib.dumps(settings))
PY
xcodebuild -project "$work/Pacefolio.xcodeproj" -scheme Pacefolio \
  -destination "generic/platform=iOS" -configuration Debug \
  -derivedDataPath "$build" -skipPackageUpdates -allowProvisioningUpdates "DEVELOPMENT_TEAM=$team" -jobs 4 build
if [[ "${PACEFOLIO_BUILD_ONLY:-0}" == 1 ]]; then exit 0; fi
xcrun devicectl device install app --device "$device" "$build/Build/Products/Debug-iphoneos/Pacefolio.app"
xcrun devicectl device process launch --device "$device" com.pacefolio.app
