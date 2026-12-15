#!/bin/bash
# Prepare a signed Sparkle archive and feed for an existing GitHub release tag.
set -euo pipefail

app_path="${1:?usage: prepare-update.sh /path/to/Champagne.app release-tag /path/to/Sparkle/bin}"
release_tag="${2:?usage: prepare-update.sh /path/to/Champagne.app release-tag /path/to/Sparkle/bin}"
sparkle_bin="${3:?usage: prepare-update.sh /path/to/Champagne.app release-tag /path/to/Sparkle/bin}"
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
output_dir="$project_dir/build/sparkle-update/$release_tag"

[[ "$release_tag" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo 'Invalid release tag' >&2; exit 1; }
[[ -d "$app_path" && -x "$sparkle_bin/generate_appcast" ]] || { echo 'App or Sparkle tools missing' >&2; exit 1; }
bundle_id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app_path/Contents/Info.plist")
[[ "$bundle_id" == com.ryanng.champagne ]] || { echo 'Unexpected app identifier' >&2; exit 1; }
public_key=$(/usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' "$app_path/Contents/Info.plist")
keychain_key=$("$sparkle_bin/generate_keys" --account champagne-updates -p)
[[ "$public_key" == "$keychain_key" ]] || { echo 'The app and update signing keys do not match' >&2; exit 1; }
mkdir -p "$output_dir"
[[ ! -e "$output_dir/Champagne.zip" ]] || { echo 'Release archive already exists' >&2; exit 1; }
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$app_path" "$output_dir/Champagne.zip"
cp "$project_dir/appcast.xml" "$output_dir/appcast.xml"
"$sparkle_bin/generate_appcast" --account champagne-updates \
    --download-url-prefix "https://github.com/Otaku-desu33333/Champagne/releases/download/$release_tag/" \
    "$output_dir"
echo "Prepared $output_dir/Champagne.zip and $output_dir/appcast.xml"
