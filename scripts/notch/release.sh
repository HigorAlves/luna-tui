#!/usr/bin/env bash
# Builds Luna.app for Developer ID distribution, the same way in CI and on the
# Mac: archived and exported (so Xcode re-signs nested code with the hardened
# runtime and a timestamp), notarized, stapled and checked by Gatekeeper, then
# packaged as a zip (what Sparkle downloads) and a DMG (what people open).
# The DMG opens on Eclipse night: dmgbuild lays it out from apple/dmg/
# (dmg-settings.py, background.tiff), with Eclipse as the volume's icon.
# Tags and releases come only from CI's Release (scripts/release/cut.mjs), never from here: see
# docs/notch/RELEASING.md.
#
#   scripts/notch/release.sh <version> [--build-number N] [--out DIR] [--dry-run]
#                            [--plan] [--sparkle-keychain]
#   scripts/notch/release.sh <version> --sparkle-sign-only --out DIR [--plan]
#                            [--sparkle-keychain]
#
#   <version>           0.2.0 or 0.2.0-beta.3, the tag without its v
#   --build-number N    CFBundleVersion; defaults to `git rev-list --count HEAD`
#   --out DIR           where the archive, the zip, the DMG and release.env go
#   --dry-run           build and package only: no notarizing, stapling,
#                       Gatekeeper check or Sparkle signature; with no Developer
#                       ID certificate the app is built unsigned
#   --plan              print the steps and run nothing (release-sh.test.mjs)
#   --sparkle-keychain  sign the zip with the key `generate_keys` saved in the
#                       login Keychain (on the Mac; CI sets SPARKLE_ED_PRIVATE_KEY)
#   --sparkle-sign-only sign DIR's zip for Sparkle and add the signature to its
#                       release.env, building nothing: CI's own step, so the
#                       key is never in xcodebuild's environment, whose script
#                       phases would log it
#
# Signing: RELEASE_IDENTITY, else the first "Developer ID Application"
# certificate in the keychain search list, where CI's temporary keychain sits.
# Notarizing: an App Store Connect API key when NOTARY_KEY_PATH and
# NOTARY_KEY_ID are set (NOTARY_ISSUER too, except for an Individual key), else
# a notarytool profile, NOTARY_PROFILE or luna-notary:
#   xcrun notarytool store-credentials luna-notary --apple-id … --team-id 7XT3263AUJ
# SPARKLE_ED_PRIVATE_KEY reaches sign_update on stdin, never on disk.
# dmgbuild: DMGBUILD, else apple/.build/dmgbuild's venv, else the PATH's; it is
# pinned by apple/dmg/requirements.txt (docs/notch/RELEASING.md says how to install it).
set -euo pipefail

usage='usage: scripts/notch/release.sh <version> [--build-number N] [--out DIR] [--dry-run] [--plan] [--sparkle-keychain]
       scripts/notch/release.sh <version> --sparkle-sign-only --out DIR [--plan] [--sparkle-keychain]'
die() { echo "release: $*" >&2; exit 1; }
bad_usage() { [[ -n ${1:-} ]] && echo "release: $1" >&2; echo "$usage" >&2; exit 2; }
step() { printf '\n▸ %s\n' "$*"; }

# Every action goes through here: under --plan only its label is printed, and
# the labels are what the tests pin.
run() {
  local label=$1; shift
  [[ ${1:-} == -- ]] && shift
  if $plan; then echo "$label"; return 0; fi
  step "$label"
  "$@"
}

plist_value() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null || true; }

# The exported app must carry Sparkle's real public key, else every update it
# is offered later fails its signature check. SET-BEFORE-FIRST-RELEASE is
# project.yml's placeholder.
check_public_key() {
  local key; key=$(plist_value "$1" SUPublicEDKey)
  [[ -n $key && $key != SET-BEFORE-FIRST-RELEASE ]] || die "the Sparkle public key is not set (SUPublicEDKey in apple/project.yml)"
}

# notarytool's exit code alone isn't trusted: only a JSON status of Accepted is.
check_notary() {
  local status id
  status=$(plutil -extract status raw -o - - <<<"$1" 2>/dev/null || true)
  id=$(plutil -extract id raw -o - - <<<"$1" 2>/dev/null || true)
  [[ $status == Accepted ]] && return 0
  echo "release: notarization ${status:-failed}${id:+ ($id)}" >&2
  [[ -n $id ]] && echo "release: see why with: xcrun notarytool log $id ${notary_flags:-}" >&2
  exit 1
}

notarize() {
  local json
  json=$(xcrun notarytool submit "$1" --wait --output-format json "${notary_auth[@]}" || true)
  check_notary "$json"
}

# sign_update ships in Sparkle's SPM artifacts; the layout is looked up when it
# isn't where Sparkle 2.10 puts it.
sparkle_signature() {
  local tool=$root/.build/spm/artifacts/sparkle/Sparkle/bin/sign_update line
  [[ -x $tool ]] || tool=$(find "$root/.build/spm" -name sign_update -type f -perm -u+x 2>/dev/null | head -n 1)
  [[ -n $tool ]] || die "Sparkle's sign_update was not found under $root/.build/spm"
  if [[ -n ${SPARKLE_ED_PRIVATE_KEY:-} ]]; then
    line=$(printf %s "$SPARKLE_ED_PRIVATE_KEY" | "$tool" --ed-key-file - "$zip")
  else
    line=$("$tool" "$zip")
  fi
  ed_signature=$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' <<<"$line")
  ed_length=$(sed -n 's/.*length="\([0-9]*\)".*/\1/p' <<<"$line")
  [[ -n $ed_signature && -n $ed_length ]] || die "sign_update gave no signature"
}

# The signing step's half of release.env: the signature and the zip's length,
# in place of any already there.
write_signature() {
  local env=$out/release.env kept
  kept=$(grep -v -E '^(ED_SIGNATURE|LENGTH)=' "$env" || true)
  { [[ -n $kept ]] && printf '%s\n' "$kept"; echo "ED_SIGNATURE=$ed_signature"; echo "LENGTH=$ed_length"; } >"$env.new"
  mv "$env.new" "$env"
}

# The volume's icon: the bundle's Eclipse (AppIcon.appiconset, whose files
# already carry iconutil's names), every size, as one .icns in $out.
volume_icon() {
  local set=$out/VolumeIcon.iconset size
  rm -rf "$set" && mkdir -p "$set"
  for size in 16x16 32x32 128x128 256x256 512x512; do
    cp "$root/Luna/Assets.xcassets/AppIcon.appiconset/icon_$size.png" "$root/Luna/Assets.xcassets/AppIcon.appiconset/icon_$size@2x.png" "$set/"
  done
  iconutil -c icns "$set" -o "$out/VolumeIcon.icns"
  rm -rf "$set"
}

# Sourced (by the tests), stop here: only the functions above are wanted.
[[ ${BASH_SOURCE[0]} == "$0" ]] || return 0

version='' build='' out='' dry=false plan=false sparkle_keychain=false sign_only=false
while (($#)); do
  case $1 in
    --build-number) [[ $# -ge 2 ]] || bad_usage; build=$2; shift 2 ;;
    --out) [[ $# -ge 2 ]] || bad_usage; out=$2; shift 2 ;;
    --dry-run) dry=true; shift ;;
    --plan) plan=true; shift ;;
    --sparkle-keychain) sparkle_keychain=true; shift ;;
    --sparkle-sign-only) sign_only=true; shift ;;
    -*) bad_usage "unknown option '$1'" ;;
    *) [[ -z $version ]] || bad_usage; version=$1; shift ;;
  esac
done
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+(-beta\.[0-9]+)?$ ]] || bad_usage
# The app lives in apple/; this script in scripts/notch/.
root=$(cd "$(dirname "$0")/../../apple" && pwd)

if $sign_only; then
  [[ -n $out ]] || bad_usage "--sparkle-sign-only needs --out, the folder the build wrote"
  $dry && bad_usage "--sparkle-sign-only signs: it can't be a --dry-run"
  [[ -n $build ]] && bad_usage "--sparkle-sign-only builds nothing: no --build-number"
  [[ -n ${SPARKLE_ED_PRIVATE_KEY:-} ]] || $sparkle_keychain || die "no Sparkle key: set SPARKLE_ED_PRIVATE_KEY or pass --sparkle-keychain"
  zip=$out/Luna-$version.zip
  if ! $plan; then
    [[ -f $zip ]] || die "no $zip to sign"
    [[ -f $out/release.env ]] || die "no $out/release.env to add the signature to"
  fi
  run sparkle-sign -- sparkle_signature
  run "release.env signature" -- write_signature
  exit 0
fi

# Before anything is built: a build that can't make its DMG says so now, not
# after the archive.
dmgbuild=${DMGBUILD:-}
if [[ -z $dmgbuild ]]; then
  if [[ -x $root/.build/dmgbuild/bin/dmgbuild ]]; then dmgbuild=$root/.build/dmgbuild/bin/dmgbuild
  else dmgbuild=$(command -v dmgbuild || true); fi
fi
$plan || [[ -n $dmgbuild && -x $dmgbuild ]] || die "dmgbuild${DMGBUILD:+ ($DMGBUILD)} is not installed; from the repository root:
  python3 -m venv apple/.build/dmgbuild
  apple/.build/dmgbuild/bin/pip install --require-hashes --only-binary :all: --no-deps -r apple/dmg/requirements.txt
(docs/notch/RELEASING.md)"

[[ -n $build ]] || build=$(git rev-list --count HEAD)
[[ $build =~ ^[0-9]+$ ]] || bad_usage "the build number must be a whole number"

$plan || out=${out:-$(mktemp -d "${TMPDIR:-/tmp}/luna-$version.XXXX")}
app=$out/Luna.app
zip=$out/Luna-$version.zip
dmg=$out/Luna-$version.dmg

if [[ -n ${RELEASE_IDENTITY+set} ]]; then
  identity=$RELEASE_IDENTITY
else
  identity=$(security find-identity -v -p codesigning \
    | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n 1)
fi
[[ -n $identity ]] || $dry || die "no Developer ID Application certificate; add one in Xcode → Settings → Accounts"
signed=false; [[ -n $identity ]] && signed=true

if [[ -n ${NOTARY_KEY_PATH:-} && -n ${NOTARY_KEY_ID:-} ]]; then
  notary_auth=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID")
  notary_flags='--key --key-id'
  if [[ -n ${NOTARY_ISSUER:-} ]]; then notary_auth+=(--issuer "$NOTARY_ISSUER"); notary_flags+=' --issuer'; fi
else
  notary_auth=(--keychain-profile "${NOTARY_PROFILE:-luna-notary}")
  notary_flags="--keychain-profile ${NOTARY_PROFILE:-luna-notary}"
fi

sparkle_sign=false
if ! $dry && { [[ -n ${SPARKLE_ED_PRIVATE_KEY:-} ]] || $sparkle_keychain; }; then sparkle_sign=true; fi

archive() {
  local signing=(CODE_SIGN_IDENTITY="$identity")
  $signed || signing=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO)
  xcodebuild -project Luna.xcodeproj -scheme Luna -configuration Release archive \
    -archivePath "$out/Luna.xcarchive" -clonedSourcePackagesDirPath "$root/.build/spm" \
    MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" "${signing[@]}"
}

export_app() {
  plutil -create xml1 "$out/ExportOptions.plist"
  plutil -insert method -string developer-id "$out/ExportOptions.plist"
  plutil -insert signingStyle -string manual "$out/ExportOptions.plist"
  plutil -insert signingCertificate -string "Developer ID Application" "$out/ExportOptions.plist"
  plutil -insert teamID -string 7XT3263AUJ "$out/ExportOptions.plist"
  xcodebuild -exportArchive -archivePath "$out/Luna.xcarchive" -exportPath "$out/export" \
    -exportOptionsPlist "$out/ExportOptions.plist"
  rm -rf "$app" && mv "$out/export/Luna.app" "$app"
  $dry || check_public_key "$app"
}

copy_app() { rm -rf "$app" && ditto "$out/Luna.xcarchive/Products/Applications/Luna.app" "$app"; }

# If the notary log ever flags one of Sparkle's nested helpers (Autoupdate,
# Updater.app, the XPC services), the fallback is Sparkle's documented manual
# re-sign of each helper with `-o runtime --timestamp` before the app itself.
verify_app() { codesign --verify --deep --strict --verbose=2 "$app"; }

# notarytool takes a zip; the ticket is then stapled to the app itself.
notarize_app() {
  local submit=$out/notarize.zip
  ditto -c -k --sequesterRsrc --keepParent "$app" "$submit"
  notarize "$submit"
  rm -f "$submit"
}

make_zip() { rm -f "$zip" && ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"; }

# dmgbuild: Luna.app, an Applications link, the background and the volume
# icon, and Finder's .DS_Store written directly (apple/dmg/dmg-settings.py);
# ULFO on APFS, as hdiutil made it before. No key reaches its environment.
make_dmg() {
  rm -f "$dmg"
  env -u NOTARY_KEY_PATH -u NOTARY_KEY_ID -u NOTARY_ISSUER -u SPARKLE_ED_PRIVATE_KEY \
    "$dmgbuild" -s "$root/dmg/dmg-settings.py" --no-hidpi \
    -D app="$app" -D icon="$out/VolumeIcon.icns" -D dmg_dir="$root/dmg" Luna "$dmg"
  rm -f "$out/VolumeIcon.icns"
}

write_env() {
  {
    echo "VERSION=$version"
    echo "BUILD=$build"
    echo "ZIP=$zip"
    echo "DMG=$dmg"
    echo "DMG_LENGTH=$(stat -f %z "$dmg")"
    echo "MIN_SYSTEM=$(plist_value "$app" LSMinimumSystemVersion)"
    if $sparkle_sign; then
      echo "ED_SIGNATURE=$ed_signature"
      echo "LENGTH=$ed_length"
    fi
  } >"$out/release.env"
  echo "Ready: $zip, $dmg and $out/release.env"
}

$plan || echo "Building Luna $version ($build)${identity:+, signed by $identity}$($dry && echo ', dry run')"

cd "$root"
run xcodegen -- xcodegen generate
if $signed; then
  run "archive MARKETING_VERSION=$version CURRENT_PROJECT_VERSION=$build" -- archive
  run "export developer-id" -- export_app
  run "verify codesign" -- verify_app
else
  run "archive MARKETING_VERSION=$version CURRENT_PROJECT_VERSION=$build unsigned" -- archive
  run "copy app" -- copy_app
fi
if ! $dry; then
  run "notarize app $notary_flags" -- notarize_app
  run "staple app" -- xcrun stapler staple "$app"
  run "spctl app" -- spctl --assess --type execute --verbose=2 "$app"
fi
run "zip Luna-$version.zip" -- make_zip
run "volume icon" -- volume_icon
run "dmgbuild Luna-$version.dmg" -- make_dmg
$signed && run "sign dmg" -- codesign --sign "$identity" --timestamp "$dmg"
if ! $dry; then
  run "notarize dmg $notary_flags" -- notarize "$dmg"
  run "staple dmg" -- xcrun stapler staple "$dmg"
  run "spctl dmg" -- spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
fi
$sparkle_sign && run sparkle-sign -- sparkle_signature
run release.env -- write_env
