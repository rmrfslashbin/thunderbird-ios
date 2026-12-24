#!/opt/homebrew/bin/bash
# Release Underveil Mail from this Mac: archive, upload, tag, and wait until it is in TestFlight.
#
#   scripts/release.sh             archive, upload and tag the merged commit
#   scripts/release.sh --dry-run   archive and export an .ipa of the current checkout only
#
# The house release lane (internal-docs standards/clients/ios-app-family.md). Signing uses the developer account signed in to
# Xcode. App Store Connect is read with underveil-apps' asc-api.py, which takes its key from 1Password; this script handles
# no key material.
set -euo pipefail
cd "$(dirname "$0")/.."

bundle=io.sigler.webby.mail
asc="${ASC_API:-$HOME/src/github.com/underveil-stacks/underveil-apps/scripts/asc-api.py}"
case "${1:-}" in
  "") dest=upload ;;
  --dry-run) dest="export" ;;
  *) echo "usage: scripts/release.sh [--dry-run]" >&2; exit 2 ;;
esac
[[ -x "$asc" ]] || { echo "asc-api.py not found at $asc. Set ASC_API." >&2; exit 1; }

# Only a merged commit ships
if [[ "$dest" == upload ]]; then
  git fetch -q origin main
  [[ -z "$(git status --porcelain)" ]] || { echo "The checkout has changes or untracked files. Release from a clean main." >&2; exit 1; }
  [[ "$(git rev-parse --abbrev-ref HEAD)" == main ]] || { echo "Not on main." >&2; exit 1; }
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || { echo "main is not origin/main. Pull or push first." >&2; exit 1; }
fi

builds() { "$asc" builds "$bundle"; }
highest=$(builds | awk 'NR > 1 && $1 ~ /^[0-9]+$/ { if ($1 > m) m = $1 } END { print m + 0 }')
(( highest >= 1 )) || { echo "Couldn't read the builds from App Store Connect; not guessing a number." >&2; exit 1; }
build=$((highest + 1))
team=$("$asc" get "/v1/bundleIds?filter%5Bidentifier%5D=$bundle" | python3 -I -c '
import json, sys
print(next((d["attributes"].get("seedId") or "" for d in json.load(sys.stdin)["data"] if d["attributes"]["identifier"] == sys.argv[1]), ""))' "$bundle")
[[ -n "$team" ]] || { echo "Couldn't read the team from the App ID." >&2; exit 1; }

# Xcode can't read its sign-in while the screen is locked, and then says that there is no account. So wait until it's
# unlocked, and keep the Mac from locking by itself until the build is signed and uploaded.
locked() { [[ "$(ioreg -n Root -d1)" == *'"CGSSessionScreenIsLocked"=Yes'* ]]; }
if locked; then
  echo "The Mac is locked, and Xcode can't sign. Waiting until it's unlocked…"
  while locked; do sleep 5; done
fi
caffeinate -di -w $$ &
awake=$!

commit=$(git rev-parse --short HEAD)
out="$PWD/build/release-b$build-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$out"
echo "Archiving build $build from $commit"
xcodebuild archive -workspace Thunderbird.xcworkspace -scheme Thunderbird -configuration Release \
  -destination "generic/platform=iOS" -archivePath "$out/Mail.xcarchive" -derivedDataPath build/dd \
  -clonedSourcePackagesDirPath build/packages -disableAutomaticPackageResolution -allowProvisioningUpdates -quiet \
  CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM="$team" CURRENT_PROJECT_VERSION="$build"

if [[ "$dest" == upload && ( "$(git rev-parse --short HEAD)" != "$commit" || -n "$(git status --porcelain)" ) ]]; then
  echo "The checkout changed while it was being archived. Nothing was uploaded; run this again." >&2; exit 1
fi

cat > "$out/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key><string>app-store-connect</string>
	<key>teamID</key><string>$team</string>
	<key>signingStyle</key><string>automatic</string>
	<key>destination</key><string>$dest</string>
	<key>uploadSymbols</key><true/>
	<key>manageAppVersionAndBuildNumber</key><false/>
	<key>testFlightInternalTestingOnly</key><true/>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath "$out/Mail.xcarchive" -exportPath "$out/$dest" \
  -exportOptionsPlist "$out/ExportOptions.plist" -allowProvisioningUpdates
kill "$awake" 2>/dev/null || true

if [[ "$dest" == export ]]; then
  echo "Dry run: $(echo "$out"/export/*.ipa) (build $build, not uploaded, not tagged)"; exit 0
fi
git tag -a "mail/b$build" -m "Underveil Mail build $build" "$commit"  # Not HEAD, which may have moved on during the upload
git push -q origin "mail/b$build"
echo "Uploaded build $build ($commit) and tagged it mail/b$build. Waiting for TestFlight…"

for _ in $(seq 1 60); do
  line=$(builds | awk -v b="$build" '$1 == b')
  case "$line" in
    *"in TestFlight"*) echo "Build $build is in TestFlight."; exit 0 ;;
    *INVALID*|*FAILED*) echo "App Store Connect rejected build $build: $line" >&2; exit 1 ;;
  esac
  sleep 30
done
echo "Build $build isn't in TestFlight after 30 minutes: $line" >&2; exit 1
