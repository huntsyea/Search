#!/bin/bash
# Assembles a double-clickable .app around the SwiftPM binary — and, when
# asked, the disk image people install it from and the ZIP the updater
# fetches.
#
#   ./build.sh                 debug-free release build, ad-hoc signed: runs here
#   SEARCH_DEV=1 ./build.sh    the same as a dev build: yellow icon, named for
#                              the branch (Search-split-view from
#                              claude/split-view-4a6927)
#   SEARCH_DEV=1 SEARCH_FEATURE=name ./build.sh
#                              the same, named Search-name
#   ./build.sh release dmg     + build/Search.dmg, build/Search.zip and
#                                build/appcast.json, signed with Developer ID
#                                if there is one in the keychain
#   ./build.sh release ship    + both notarised, the DMG stapled
#
#   ./build.sh release devtools
#                              + build/devtools/: both developer tools
#                                packages, signed and zipped, for the feed
#   ./build.sh release devtools-install
#                              the same, and then installed into
#                                ~/Library/Application Support/Search/DevTools
#                                (SEARCH_DEVTOOLS_DIR elsewhere), laid out the
#                                way the app reads them at launch, signed with
#                                the Developer ID that signs Search — a fork's
#                                own team, since macOS loads a package only
#                                from the team that signed the app
#
#   SEARCH_ARCH=x86_64 ./build.sh release ship
#                              the same for Intel Macs, into build/intel/
#
# Same shape as the one next door: SwiftPM builds the executable, and a macOS
# app bundle is just a folder with a plist and the binary in the right place.
#
# The three files keep the same names from release to release, so the site
# links to them once and the updater reads one address forever. ./publish.sh
# copies them into the site.
#
# Two builds from 1.0.5, each for one kind of Mac: Apple Silicon, in build/,
# and Intel, in build/intel/, served from the site's search/intel/ folder
# with an appcast of its own. A single universal app would have weighed
# twice as much for everyone (10.9 MB of binary instead of 5.4). The app's
# updater reads the feed for the chip it was built for (Updater.feed).
# SEARCH_ARCH picks the chip; without it, the Mac's own.
#
# "dmg" lays the disk image's window out with dmgbuild, installed into .build
# on first use (Python 3 and a network, once).
#
# What "ship" needs, once:
#   - a Developer ID Application certificate in the login keychain
#     (SEARCH_SIGN_IDENTITY names it; otherwise the first one found is used)
#   - a notarytool profile: xcrun notarytool store-credentials "search"
#     (SEARCH_NOTARY_PROFILE names it; default "search")
#   - SEARCH_DOWNLOAD_URL, the https folder the three files are served from,
#     for the appcast. Default https://officecommun.com/search, which is
#     where Updater.feed in Updater.swift looks.
#
# NOTES.md, next to this script, is what's new: newest release first, one
# paragraph each. The first paragraph goes into the appcast, and from there
# under the version line in Settings.
set -euo pipefail

# Turns a decoded (XML) provisioning profile plist into the entitlements a
# build signs with, for the team in that profile and never a hardcoded one.
#   generate_entitlements <profile-plist> <base-entitlements> <output> \
#                         <signer-team> [bundle-id]
# Prints the bundle id the profile resolves to on stdout; diagnostics go to
# stderr. Empty signer-team (or "-") skips the team check (ad-hoc builds).
# Empty bundle-id means the profile decides (or com.officecommun.search for
# a wildcard app id).
generate_entitlements() {
  local PROFILE_PLIST="$1" BASE="$2" OUTPUT="$3" SIGNER_TEAM="$4" BUNDLE_ID="$5"
  local RESOLVED
  RESOLVED="$(python3 - "$PROFILE_PLIST" "$BASE" "$OUTPUT" "$SIGNER_TEAM" "$BUNDLE_ID" <<'PY'
import os, plistlib, sys

profile_path, base_path, out_path, signer_team, explicit_bundle = sys.argv[1:6]
DYNAMIC = {
    "com.apple.application-identifier",
    "com.apple.developer.team-identifier",
    "com.apple.developer.web-browser.public-key-credential",
    "com.apple.developer.icloud-container-identifiers",
    "com.apple.developer.icloud-services",
    "com.apple.developer.icloud-container-environment",
    "com.apple.developer.aps-environment",
}

def fail(message):
    print(message, file=sys.stderr)
    sys.exit(1)

try:
    with open(profile_path, "rb") as f:
        profile = plistlib.load(f)
except Exception as error:
    fail(f"provisioning: couldn't read decoded profile {profile_path}: {error}")

entitlements_in_profile = profile.get("Entitlements") if isinstance(profile, dict) else None
if not isinstance(entitlements_in_profile, dict):
    fail(f"provisioning: {profile_path} has no Entitlements dictionary")

app_id = entitlements_in_profile.get("com.apple.application-identifier")
if not isinstance(app_id, str) or not app_id:
    fail(f"provisioning: {profile_path} lacks com.apple.application-identifier")
if "." not in app_id:
    fail(f"provisioning: {profile_path} has a malformed com.apple.application-identifier {app_id!r}: expected '<prefix>.<bundle id>'")
app_id_prefix, profile_bundle_id = app_id.split(".", 1)
if not app_id_prefix or not profile_bundle_id:
    fail(f"provisioning: {profile_path} has a malformed com.apple.application-identifier {app_id!r}: expected '<prefix>.<bundle id>'")

team_id = entitlements_in_profile.get("com.apple.developer.team-identifier")
if not isinstance(team_id, str) or not team_id:
    team_id = app_id_prefix
if not team_id:
    fail(f"provisioning: {profile_path} names no team: neither com.apple.developer.team-identifier nor a prefixed application identifier")

if signer_team and signer_team != "-" and signer_team != team_id:
    fail(
        f"provisioning: team mismatch — the profile is for team {team_id} "
        f"(application identifier {app_id}), but the signing identity is team {signer_team}. "
        "Signing an app with another team's profile entitlements makes macOS refuse to launch it."
    )

if profile_bundle_id.endswith("*"):
    # A wildcard profile (TEAM.* or TEAM.com.example.*) must never be signed
    # with a literal '*' in com.apple.application-identifier: Apple requires
    # the resolved bundle id there (TN3125), keeping the exact app id prefix.
    wildcard_prefix = profile_bundle_id[:-1]
    if "*" in wildcard_prefix:
        fail(f"provisioning: {profile_path} has an unsupported wildcard application identifier {app_id!r}")
    resolved_bundle = explicit_bundle or "com.hunteryeagley.search"
    if "*" in resolved_bundle or not resolved_bundle.startswith(wildcard_prefix):
        fail(
            f"provisioning: bundle id mismatch — SEARCH_BUNDLE_ID is {resolved_bundle}, "
            f"but the provisioning profile wildcard {profile_bundle_id} only allows bundle ids "
            f"starting with {wildcard_prefix!r}"
        )
    application_identifier = f"{app_id_prefix}.{resolved_bundle}"
else:
    if "*" in profile_bundle_id:
        fail(f"provisioning: {profile_path} has an unsupported wildcard application identifier {app_id!r} — a wildcard must be the trailing character")
    resolved_bundle = profile_bundle_id
    if explicit_bundle and explicit_bundle != resolved_bundle:
        fail(
            f"provisioning: bundle id mismatch — SEARCH_BUNDLE_ID is {explicit_bundle}, "
            f"but the provisioning profile is for {resolved_bundle}"
        )
    application_identifier = app_id

try:
    with open(base_path, "rb") as f:
        base = plistlib.load(f)
except Exception as error:
    fail(f"provisioning: couldn't read base entitlements {base_path}: {error}")

entitlements = {k: v for k, v in base.items() if k not in DYNAMIC}
entitlements["com.apple.application-identifier"] = application_identifier
entitlements["com.apple.developer.team-identifier"] = team_id

if entitlements_in_profile.get("com.apple.developer.web-browser.public-key-credential") is True:
    entitlements["com.apple.developer.web-browser.public-key-credential"] = True
    print("passkeys & Apple Passwords: web-browser entitlement enabled from profile", file=sys.stderr)

containers = entitlements_in_profile.get("com.apple.developer.icloud-container-identifiers")
services = entitlements_in_profile.get("com.apple.developer.icloud-services")
grants_cloudkit = (
    services == "*"
    or (isinstance(services, list) and ("CloudKit" in services or "*" in services))
)
if containers and grants_cloudkit:
    entitlements["com.apple.developer.icloud-container-identifiers"] = containers
    entitlements["com.apple.developer.icloud-services"] = ["CloudKit"]
    for key in ("com.apple.developer.icloud-container-environment", "com.apple.developer.aps-environment"):
        value = entitlements_in_profile.get(key)
        if value not in (None, ""):
            entitlements[key] = value

try:
    directory = os.path.dirname(os.path.abspath(out_path))
    if directory:
        os.makedirs(directory, exist_ok=True)
    with open(out_path, "wb") as f:
        plistlib.dump(entitlements, f, fmt=plistlib.FMT_XML, sort_keys=False)
except Exception as error:
    fail(f"provisioning: couldn't write entitlements {out_path}: {error}")

print(resolved_bundle)
PY
)" || return 1
  printf '%s\n' "$RESOLVED"
}

# Resolve signing identity: only an *unset* SEARCH_SIGN_IDENTITY triggers
# auto-discovery. An explicitly empty value ("") or "-" stays ad-hoc even on a
# Mac with a Developer ID certificate installed.
resolve_signing_identity() {
  if [ "${SEARCH_SIGN_IDENTITY+x}" = "x" ]; then
    printf '%s' "$SEARCH_SIGN_IDENTITY"
  else
    security find-identity -v -p codesigning 2>/dev/null \
      | grep -o '"Developer ID Application: [^"]*"' | head -1 | tr -d '"' || true
  fi
}

# Ad-hoc signing: no identity at all, or "-" asked for by name (the tests).
# Both mean the same signature — no certificate, no team, no profile
# entitlements.
is_adhoc_identity() {
  case "${1:-}" in
    ""|"-") return 0 ;;
    *) return 1 ;;
  esac
}

# The OU (team id) from a certificate subject. Reads the unambiguous
# one-attribute-per-line form (`openssl x509 -nameopt sep_multiline`), and
# tolerates comma- or slash-separated subjects as input.
team_from_subject() {
  local SUBJECT="${1:-}" TEAM
  SUBJECT="$(printf '%s\n' "$SUBJECT" | sed '1s/^[[:space:]]*subject=[[:space:]]*//')"
  TEAM="$(printf '%s\n' "$SUBJECT" | awk '
    !done && /^[[:space:]]*OU=/ {
      sub(/^[[:space:]]*OU=/, "")
      sub(/[[:space:]]+$/, "")
      print
      done = 1
    }'
  )"
  if [ -n "$TEAM" ]; then
    printf '%s' "$TEAM"
    return 0
  fi
  TEAM="$(printf '%s\n' "$SUBJECT" | tr ',/' '\n\n' | awk '
    !done && /^[[:space:]]*OU=/ {
      sub(/^[[:space:]]*OU=/, "")
      sub(/[[:space:]]+$/, "")
      print
      done = 1
    }'
  )"
  [ -n "$TEAM" ] || return 1
  printf '%s' "$TEAM"
}

# Resolve the certificate PEM for an identity string: a 40-hex SHA-1
# fingerprint selects by hash (security find-certificate -c matches names,
# not hashes), anything else by certificate name.
certificate_for_identity() {
  local IDENTITY="${1:-}" WANT
  if [[ "$IDENTITY" =~ ^[0-9A-Fa-f]{40}$ ]]; then
    WANT="$(printf '%s' "$IDENTITY" | tr '[:upper:]' '[:lower:]')"
    security find-certificate -Z -a -p 2>/dev/null | awk -v want="$WANT" '
      BEGIN { want = tolower(want); capture = 0; in_pem = 0; found = 0; pem = "" }
      /^SHA-1 hash: / {
        capture = (tolower($3) == want)
        next
      }
      /^-----BEGIN CERTIFICATE-----$/ {
        in_pem = 1
        pem = $0 "\n"
        next
      }
      in_pem && /^-----END CERTIFICATE-----$/ {
        pem = pem $0 "\n"
        if (capture && !found) { printf "%s", pem; found = 1 }
        in_pem = 0
        pem = ""
        next
      }
      in_pem { pem = pem $0 "\n" }
    ' || true
  else
    security find-certificate -c "$IDENTITY" -p 2>/dev/null || true
  fi
}

certificate_team() {
  local CERT="${1:-}" SUBJECT TEAM
  [ -n "$CERT" ] || return 1
  SUBJECT="$(printf '%s\n' "$CERT" | openssl x509 -noout -subject -nameopt sep_multiline 2>/dev/null || true)"
  [ -n "$SUBJECT" ] || return 1
  TEAM="$(team_from_subject "$SUBJECT")" || return 1
  [ -n "$TEAM" ] || return 1
  printf '%s' "$TEAM"
}

# The team a signing identity belongs to: the "(TEAMID)" suffix when the
# identity is a certificate name, or the certificate's subject OU otherwise.
identity_team() {
  local IDENTITY="${1:-}" CERT
  if is_adhoc_identity "$IDENTITY"; then
    return 1
  fi
  if [[ "$IDENTITY" =~ \(([A-Z0-9]{10})\)[[:space:]]*$ ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
    return 0
  fi
  CERT="$(certificate_for_identity "$IDENTITY")"
  [ -n "$CERT" ] || return 1
  certificate_team "$CERT"
}

require_ship_identity() {
  local STEP="$1" IDENTITY="${2:-}"
  if [ "$STEP" = "ship" ] && is_adhoc_identity "$IDENTITY"; then
    echo "ship: requires a Developer ID Application signing identity, not ad-hoc (SEARCH_SIGN_IDENTITY=${IDENTITY:-<empty>})" >&2
    return 1
  fi
}

require_passkeys_entitlement() {
  local FILE="$1" VALUE
  if [ -n "${SEARCH_ALLOW_NO_PASSKEYS:-}" ]; then
    return 0
  fi
  if [ ! -f "$FILE" ]; then
    echo "ship: $FILE is missing — can't verify the passkeys entitlement" >&2
    return 1
  fi
  VALUE="$(plutil -extract 'com\.apple\.developer\.web-browser\.public-key-credential' raw -o - "$FILE" 2>/dev/null || true)"
  if [ "$VALUE" != "true" ]; then
    echo "ship: $FILE does not grant com.apple.developer.web-browser.public-key-credential = true — the shipped build would lose passkeys and Apple Passwords (set SEARCH_ALLOW_NO_PASSKEYS=1 to ship anyway)" >&2
    return 1
  fi
}

# Testable helper modes: build.sh --generate-entitlements ...
if [ "${1:-}" = "--generate-entitlements" ]; then
  [ "$#" -eq 6 ] || { echo "usage: build.sh --generate-entitlements <profile-plist> <base-entitlements> <output-entitlements> <signer-team> <bundle-id>" >&2; exit 2; }
  generate_entitlements "$2" "$3" "$4" "$5" "$6"
  exit 0
fi
if [ "${1:-}" = "--team-from-subject" ]; then
  [ "$#" -eq 2 ] || { echo "usage: build.sh --team-from-subject <subject>" >&2; exit 2; }
  team_from_subject "$2" || exit 1
  exit 0
fi
if [ "${1:-}" = "--identity-team" ]; then
  [ "$#" -eq 2 ] || { echo "usage: build.sh --identity-team <identity>" >&2; exit 2; }
  identity_team "$2" || exit 1
  exit 0
fi
if [ "${1:-}" = "--resolve-identity" ]; then
  [ "$#" -eq 1 ] || { echo "usage: build.sh --resolve-identity" >&2; exit 2; }
  resolve_signing_identity
  printf '\n'
  exit 0
fi
if [ "${1:-}" = "--is-adhoc" ]; then
  [ "$#" -eq 2 ] || { echo "usage: build.sh --is-adhoc <identity>" >&2; exit 2; }
  if is_adhoc_identity "$2"; then printf 'adhoc\n'; else printf 'developer-id\n'; fi
  exit 0
fi
if [ "${1:-}" = "--check-ship-identity" ]; then
  [ "$#" -eq 3 ] || { echo "usage: build.sh --check-ship-identity <step> <identity>" >&2; exit 2; }
  require_ship_identity "$2" "$3" || exit 1
  exit 0
fi
if [ "${1:-}" = "--check-passkeys-entitlement" ]; then
  [ "$#" -eq 2 ] || { echo "usage: build.sh --check-passkeys-entitlement <entitlements>" >&2; exit 2; }
  require_passkeys_entitlement "$2" || exit 1
  exit 0
fi

cd "$(dirname "$0")"
CONFIG="${1:-release}"
STEP="${2:-app}"
ARCH="${SEARCH_ARCH:-$(uname -m)}"
case "$ARCH" in
  arm64) OUT="build"; SUBFOLDER="" ;;
  x86_64) OUT="build/intel"; SUBFOLDER="/intel" ;;
  *) echo "SEARCH_ARCH is arm64 or x86_64, not “$ARCH”" >&2; exit 1 ;;
esac
APP="$OUT/Search.app"
NAME="Search"
PROVISION_PROFILE="${SEARCH_PROVISION_PROFILE:-Search.provisionprofile}"
BUNDLE_ID="${SEARCH_BUNDLE_ID:-com.hunteryeagley.search}"
# Asked for with SEARCH_DEV=1, a dev build, on a yellow plate and named for
# the feature it's built from: "Search-split-view" in the menu bar, the Dock
# and ⌘Tab, so it's never taken for the installed app beside it, or for the
# dev build from another worktree. Only the name people see changes. The
# bundle id stays, so it shares the real app's settings, and so does the
# folder, build/Search.app, which fresh.sh and the tests open. Not by
# default: a plain ./build.sh is also the Search people here use every day
# and the release candidates. What goes in a DMG or a ZIP is never one.
case "${SEARCH_DEV:-}" in
  0|1) DEV="$SEARCH_DEV" ;;
  "") DEV=0 ;;
  *) echo "SEARCH_DEV is 0 or 1, not “$SEARCH_DEV”" >&2; exit 1 ;;
esac
[ "$STEP" != "app" ] && [ "$DEV" = 1 ] && { echo "a dev build doesn't go in a DMG" >&2; exit 1; }
SHOWN="$NAME"
if [ "$DEV" = 1 ]; then
  # The feature: SEARCH_FEATURE, or the branch's last part, without the
  # six-character hash a worktree's name ends in (claude/split-view-4a6927
  # is split-view). A hash has a digit in it; a word like "decade" doesn't.
  FEATURE="${SEARCH_FEATURE:-$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)}"
  FEATURE="${FEATURE##*/}"
  if [[ "$FEATURE" =~ ^(.+)-([0-9a-f]{6})$ ]]; then
    STEM="${BASH_REMATCH[1]}" HASH="${BASH_REMATCH[2]}"
    [[ "$HASH" =~ [0-9] ]] && FEATURE="$STEM"
  fi
  # Only what's safe in a name and in InfoPlist.strings.
  FEATURE="$(printf '%s' "$FEATURE" | tr -cd 'A-Za-z0-9._-')"
  case "$FEATURE" in
    ""|HEAD) SHOWN="$NAME Dev" ;;   # no branch to name it for
    *) SHOWN="$NAME-$FEATURE" ;;
  esac
fi
VERSION="$(tr -d '[:space:]' < VERSION)"
# A build number that only ever goes up, so the updater can tell newer from
# older without parsing version strings.
BUILD="$(date +%Y%m%d%H%M)"
# The oldest macOS this runs on — in the plist, and in the appcast so an
# older Mac is not handed a build it can't open.
MINIMUM="14.0"

# -Osize for a release: 14% less binary (5.39 → 4.65 MB) at the same speed —
# launch 337 against 338 ms, a scroll frame 0.26 against 0.25 ms, a key typed
# 0.41 ms either way, measured interleaved on 1.0.4 (27 Sep 2026).
SWIFTFLAGS=(-c "$CONFIG" --arch "$ARCH")
[ "$CONFIG" = "release" ] && SWIFTFLAGS+=(-Xswiftc -Osize)

# Developer tools packages (DevToolsPackages.swift): never in the app, each
# a bundle Search downloads when asked, built for this chip like the app
# and signed the same way (Developer ID with the hardened runtime, or
# ad-hoc), for its own identifier, which Search checks before every load.
# Each is a SwiftPM dynamic library product with a package.json beside its
# sources (what the feed says of it); this makes, under $OUT/devtools/,
# <Product>.bundle, its ZIP and <Product>.entry.json, the feed entry less
# its address (write_devtools adds that). `./build.sh release devtools`
# makes only these.
DEVTOOLS_PACKAGES=(DevToolsLite DevToolsFull)
build_devtools() {
  local PRODUCT="$1"
  local META="Sources/$PRODUCT/package.json"
  local ID PVERSION API IDENT LIB DEST BUNDLE ZIP SIGNER
  ID="$(plutil -extract id raw -o - "$META")"
  PVERSION="$(plutil -extract version raw -o - "$META")"
  API="$(plutil -extract api raw -o - "$META")"
  IDENT="com.officecommun.search.devtools.$ID"
  swift build "${SWIFTFLAGS[@]}" --product "$PRODUCT"
  LIB="$(swift build "${SWIFTFLAGS[@]}" --show-bin-path)/lib$PRODUCT.dylib"
  [ "$(lipo -archs "$LIB")" = "$ARCH" ] || { echo "$LIB is not a $ARCH library" >&2; exit 1; }
  DEST="$OUT/devtools"
  BUNDLE="$DEST/$PRODUCT.bundle"
  rm -rf "$BUNDLE" "$DEST/$PRODUCT"-*.zip "$DEST/$PRODUCT.entry.json"
  mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
  cp "$LIB" "$BUNDLE/Contents/MacOS/$PRODUCT"
  if [ "$CONFIG" = "release" ]; then
    dsymutil "$LIB" -o "$DEST/$PRODUCT.bundle.dSYM" 2>/dev/null || true
    strip -x "$BUNDLE/Contents/MacOS/$PRODUCT"
  fi
  cp THIRD_PARTY_NOTICES.md "$BUNDLE/Contents/Resources/"
  cat > "$BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$IDENT</string>
  <key>CFBundleExecutable</key><string>$PRODUCT</string>
  <key>CFBundleName</key><string>$PRODUCT</string>
  <key>CFBundlePackageType</key><string>BNDL</string>
  <key>CFBundleShortVersionString</key><string>$(plutil -extract display raw -o - "$META")</string>
  <key>CFBundleVersion</key><string>$PVERSION</string>
  <key>LSMinimumSystemVersion</key><string>$MINIMUM</string>
  <key>NSPrincipalClass</key><string>$(plutil -extract principal raw -o - "$META" 2>/dev/null || echo SearchDevToolsLite)</string>
  <key>SearchDevToolsAPI</key><integer>$API</integer>
</dict>
</plist>
PLIST
  SIGNER="$(resolve_signing_identity)"
  # A release package is the Developer ID's or nothing: an ad-hoc one only
  # when asked for by name (SEARCH_SIGN_IDENTITY=-, for the tests), never
  # because no certificate was found. (A `release dmg` on a Mac without one
  # stays a local try, unsigned feed and all, as the app beside it.)
  if [ "$CONFIG" = "release" ] && [ "$STEP" != "dmg" ] && [ -z "$SIGNER" ]; then
    echo "no Developer ID Application certificate for $PRODUCT — SEARCH_SIGN_IDENTITY=- for an ad-hoc test package" >&2
    exit 1
  fi
  if [ -n "$SIGNER" ] && [ "$SIGNER" != "-" ]; then
    codesign --force --timestamp --options runtime --identifier "$IDENT" --sign "$SIGNER" "$BUNDLE"
  else
    codesign --force --identifier "$IDENT" --sign - "$BUNDLE"
  fi
  codesign --verify --strict "$BUNDLE"
  ZIP="$DEST/$PRODUCT-$ARCH-$PVERSION.zip"
  # No resource forks, attributes or ACLs: Search refuses a package with
  # any hidden entry, AppleDouble "._" files included.
  ditto -c -k --norsrc --noextattr --noacl --keepParent "$BUNDLE" "$ZIP"
  cp "$META" "$DEST/$PRODUCT.entry.json"
  plutil -remove principal "$DEST/$PRODUCT.entry.json" 2>/dev/null || true
  plutil -insert file -string "$(basename "$ZIP")" "$DEST/$PRODUCT.entry.json"
  plutil -insert sha256 -string "$(shasum -a 256 "$ZIP" | cut -d' ' -f1)" "$DEST/$PRODUCT.entry.json"
  plutil -insert size -integer "$(stat -f%z "$ZIP")" "$DEST/$PRODUCT.entry.json"
  plutil -insert binary -string "$(shasum -a 256 "$BUNDLE/Contents/MacOS/$PRODUCT" | cut -d' ' -f1)" "$DEST/$PRODUCT.entry.json"
  echo "devtools: $ZIP ($(stat -f%z "$ZIP") bytes)"
  BUILT_DEVTOOLS="$BUILT_DEVTOOLS $PRODUCT "
}
# The packages built by this run: the feed only ever names those, never an
# entry.json left in build/ by an earlier one.
BUILT_DEVTOOLS=""

# The team a bundle was signed by, or nothing for an ad-hoc signature or no
# signature at all: the words DevToolsPackages.signingTeam reads out of the
# system, so a script and the app ask the same question.
team_signing() {
  local INFO TEAM
  INFO="$(codesign -d --verbose=4 "$1" 2>&1 || true)"
  TEAM="$(sed -n 's/^TeamIdentifier=//p' <<< "$INFO" | head -1)"
  case "$TEAM" in "not set") TEAM="" ;; esac
  printf '%s' "$TEAM"
}

# The requirement Search's own verifier asks of a package before every load
# (Updater.developerID, DevToolsPackages.verify): Apple's anchor, the
# Developer ID intermediate, a Developer ID Application leaf, this team in its
# OU, and the package's own identifier. A signature that names a team is not
# enough — it has to be this chain.
developer_id_requirement() {
  printf 'anchor apple generic and identifier "%s" and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "%s"' "$1" "$2"
}

# Two directories traded in one rename (renamex_np with RENAME_SWAP, APFS's
# own): the version folder is replaced by the staged one and is never missing
# in between, and the copy it replaced is left at the staged path, to delete
# once this returns.
swap_directories() {
  python3 -c 'import ctypes, os, sys
libc = ctypes.CDLL(None, use_errno=True)
if libc.renamex_np(sys.argv[1].encode(), sys.argv[2].encode(), ctypes.c_uint(2)) != 0:
    sys.exit("renamex_np(RENAME_SWAP) failed: " + os.strerror(ctypes.get_errno()))' "$1" "$2"
}

# Where this Mac's packages live, and how: DevToolsPackages.installed reads
# <id>/<newest version>/<Product>.bundle beside that version's package.json
# (the feed's entry, its address kept), under Store.folder/DevTools —
# ~/Library/Application Support/Search/DevTools for the app people run. A
# downloaded package is laid out the same way by DevToolsPackages.place, in
# one rename and with no other version left behind; so is one installed here.
# `./build.sh release devtools-install` builds both packages and puts them
# there, signed with the identity that signs Search.app (SEARCH_SIGN_IDENTITY
# names it, as for the app).
install_devtools() {
  local PRODUCT META ID PVERSION IDENT SOURCE ENTRY FILE INFO TEAM OLD INSTALLED
  local DIR BASE PLACE TARGET STAGED BUNDLE EXE WANT HAVE CANDIDATE REQUIRE ALLOW_ADHOC
  local EXPECTED_TEAM
  DIR="${SEARCH_DEVTOOLS_DIR:-$HOME/Library/Application Support/Search/DevTools}"
  BASE="${SEARCH_DOWNLOAD_URL:-https://officecommun.com/search}"
  BASE="${BASE%/}$SUBFOLDER"
  ALLOW_ADHOC="${SEARCH_DEVTOOLS_ALLOW_ADHOC:-}"
  # The team every package is held to before it is published: the app
  # verifier's own answer (DevToolsPackages.expectedTeam) — the team that
  # signed the app this build made, or the installed one. It is read, never
  # assumed: Office Commun's team is not the answer for a fork, and a package
  # of another team's is one Search refuses to load, whatever its signature
  # says.
  EXPECTED_TEAM=""
  for CANDIDATE in "$APP" "/Applications/Search.app"; do
    [ -d "$CANDIDATE" ] || continue
    TEAM="$(team_signing "$CANDIDATE")"
    if [ -n "$TEAM" ]; then EXPECTED_TEAM="$TEAM"; break; fi
    echo "devtools-install: $CANDIDATE is ad-hoc signed: it names no team to hold a package to" >&2
  done
  mkdir -p "$DIR"
  for PRODUCT in "${DEVTOOLS_PACKAGES[@]}"; do
    META="Sources/$PRODUCT/package.json"
    ID="$(plutil -extract id raw -o - "$META")"
    PVERSION="$(plutil -extract version raw -o - "$META")"
    IDENT="com.officecommun.search.devtools.$ID"
    SOURCE="$OUT/devtools/$PRODUCT.bundle"
    ENTRY="$OUT/devtools/$PRODUCT.entry.json"
    { [ -d "$SOURCE" ] && [ -f "$ENTRY" ]; } \
      || { echo "devtools-install: $PRODUCT wasn't built" >&2; exit 1; }
    # What was just made is what Search checks before every load: a signature
    # that holds up in full, for the package's own identifier, with the
    # hardened runtime. Anything less is not installed.
    codesign --verify --strict "$SOURCE"
    INFO="$(codesign -d --verbose=4 "$SOURCE" 2>&1)"
    grep -q "^Identifier=$IDENT$" <<< "$INFO" \
      || { echo "devtools-install: $SOURCE isn't signed as $IDENT" >&2; exit 1; }
    TEAM="$(sed -n 's/^TeamIdentifier=//p' <<< "$INFO" | head -1)"
    case "$TEAM" in "not set") TEAM="" ;; esac
    if [ -n "$TEAM" ]; then
      # The hardened runtime, which library validation rides on: what build.sh
      # signs a Developer ID package with.
      grep -q 'flags=[^ ]*runtime' <<< "$INFO" \
        || { echo "devtools-install: $SOURCE wasn't signed with --options runtime" >&2; exit 1; }
      # Match DevToolsPackages.expectedTeam: when neither built nor installed
      # Search.app carries a Developer ID team, release verification falls back
      # to Updater.team (7BYKA895MC) — never trust the package's own team.
      if [ -z "$EXPECTED_TEAM" ]; then
        EXPECTED_TEAM="7BYKA895MC"
      fi
      [ "$TEAM" = "$EXPECTED_TEAM" ] \
        || { echo "devtools-install: $SOURCE is team $TEAM, the app asks for $EXPECTED_TEAM —" \
               "Search loads only packages its own team signed (SEARCH_SIGN_IDENTITY names the identity)" >&2
             exit 1; }
    else
      # Ad-hoc or unsigned: a test fixture only, and only when asked for by
      # name. Search's release checks load no ad-hoc package at all.
      [ "$ALLOW_ADHOC" = "1" ] \
        || { echo "devtools-install: $PRODUCT is ad-hoc signed: Search's release checks load only Developer ID packages" \
                  "(SEARCH_DEVTOOLS_ALLOW_ADHOC=1 installs one for a test fixture)" >&2
             exit 1; }
      echo "devtools-install: $PRODUCT is ad-hoc signed by SEARCH_DEVTOOLS_ALLOW_ADHOC=1: a test fixture, not a release package" >&2
    fi
    PLACE="$DIR/$ID"
    TARGET="$PLACE/$PVERSION"
    STAGED="$PLACE/.incoming-$PRODUCT-$$"
    mkdir -p "$PLACE"
    rm -rf "$STAGED"
    mkdir -p "$STAGED"
    ditto "$SOURCE" "$STAGED/$PRODUCT.bundle"
    # The feed's entry, less the ZIP's name, with its address kept where the
    # feed had it: this is the package.json DevToolsPackages.place writes for
    # a downloaded package, and the menu in View › Developer comes from it.
    FILE="$(plutil -extract file raw -o - "$ENTRY")"
    cp "$ENTRY" "$STAGED/package.json"
    plutil -remove file "$STAGED/package.json" 2>/dev/null || true
    plutil -insert url -string "$BASE/devtools/$FILE" "$STAGED/package.json"
    # Staged and checked in full before anything is published: what lands is
    # what was verified — the app verifier's requirement for this identifier
    # and team, the hardened runtime, and the executable the staged
    # package.json (the file beside the bundle) hashes.
    BUNDLE="$STAGED/$PRODUCT.bundle"
    { [ -d "$BUNDLE" ] && [ -f "$STAGED/package.json" ]; } \
      || { echo "devtools-install: $STAGED is not laid out as a package" >&2; exit 1; }
    if [ -n "$TEAM" ]; then
      REQUIRE="$(developer_id_requirement "$IDENT" "$EXPECTED_TEAM")"
      codesign --verify --strict -R "=$REQUIRE" "$BUNDLE" \
        || { echo "devtools-install: $BUNDLE doesn't meet the Developer ID requirement for" \
                  "$IDENT and team $EXPECTED_TEAM" >&2; exit 1; }
      grep -q 'flags=[^ ]*runtime' <<< "$(codesign -d --verbose=4 "$BUNDLE" 2>&1)" \
        || { echo "devtools-install: $BUNDLE wasn't signed with --options runtime" >&2; exit 1; }
    else
      codesign --verify --strict "$BUNDLE" \
        || { echo "devtools-install: $BUNDLE's signature doesn't hold up" >&2; exit 1; }
    fi
    EXE="$BUNDLE/Contents/MacOS/$PRODUCT"
    WANT="$(plutil -extract binary raw -o - "$STAGED/package.json")"
    HAVE="$(shasum -a 256 "$EXE" | cut -d' ' -f1)"
    { [ -n "$WANT" ] && [ "$WANT" = "$HAVE" ]; } \
      || { echo "devtools-install: $EXE isn't the executable $STAGED/package.json hashes" >&2; exit 1; }
    # In place, and atomically: a version already there is traded for the
    # staged one in a single renamex_np(RENAME_SWAP), so the version folder is
    # never missing while it is replaced — no moment in which a launch finds
    # an empty one — and the copy it replaced is left at $STAGED. A first
    # install is one rename. Only after either has succeeded is anything
    # deleted: the copy the swap set aside, and every older version.
    if [ -d "$TARGET" ]; then
      swap_directories "$STAGED" "$TARGET" \
        || { echo "devtools-install: couldn't trade $TARGET for $STAGED in one rename — $TARGET is as it was" >&2; exit 1; }
    else
      mv "$STAGED" "$TARGET"
    fi
    rm -rf "$STAGED"
    for OLD in "$PLACE"/*; do
      [ "$OLD" = "$TARGET" ] || rm -rf "$OLD"
    done
    # Laid out, and still itself: the executable is the one just built, byte
    # for byte, and the bundle there is the signed one.
    INSTALLED="$TARGET/$PRODUCT.bundle/Contents/MacOS/$PRODUCT"
    { [ -f "$TARGET/package.json" ] && [ -f "$INSTALLED" ]; } \
      || { echo "devtools-install: $TARGET is not laid out as a package" >&2; exit 1; }
    codesign --verify --strict "$TARGET/$PRODUCT.bundle"
    [ "$(shasum -a 256 "$INSTALLED" | cut -d' ' -f1)" = "$(shasum -a 256 "$SOURCE/Contents/MacOS/$PRODUCT" | cut -d' ' -f1)" ] \
      || { echo "devtools-install: $INSTALLED isn't the executable that was built" >&2; exit 1; }
    echo "devtools-install: $PRODUCT $(plutil -extract display raw -o - "$META") (v$PVERSION, $IDENT${TEAM:+, team $TEAM}) → $TARGET"
    echo "devtools-install:   $PRODUCT.bundle sha256 $(shasum -a 256 "$INSTALLED" | cut -d' ' -f1)"
  done
  echo "devtools-install: ${#DEVTOOLS_PACKAGES[@]} package(s) in $DIR — restart Search to see them"
}

if [ "$STEP" = "devtools" ] || [ "$STEP" = "devtools-install" ]; then
  for PACKAGE in "${DEVTOOLS_PACKAGES[@]}"; do build_devtools "$PACKAGE"; done
  if [ "$STEP" = "devtools-install" ]; then install_devtools; fi
  exit 0
fi

swift build "${SWIFTFLAGS[@]}" --product Search
BINARY="$(swift build "${SWIFTFLAGS[@]}" --show-bin-path)/Search"
[ "$(lipo -archs "$BINARY")" = "$ARCH" ] || { echo "$BINARY is not a $ARCH binary" >&2; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/$NAME"
# The binary says which SDK it was built with, and AppKit draws the app the
# way that SDK's macOS drew it: built with the macOS 27 SDK, a Mac on 27 gets
# 27's window buttons and controls; said to be built with an older one, it
# gets that one's. Swift Build, SwiftPM's default since Xcode 27, writes the
# oldest macOS the app runs on in both places (minos 14.0, sdk 14.0 — the
# native build system wrote sdk 27.0 from the same sources), and the app came
# out in macOS 14's looks on every Mac. The SDK it really was built with is
# put back; the oldest macOS stays as it is.
SDK="$(xcrun --sdk macosx --show-sdk-version)"
vtool -set-build-version macos "$MINIMUM" "$SDK" -replace \
  -output "$APP/Contents/MacOS/$NAME.sdk" "$APP/Contents/MacOS/$NAME"
mv "$APP/Contents/MacOS/$NAME.sdk" "$APP/Contents/MacOS/$NAME"
# The AppleScript dictionary (Scripting.swift): read-only, tabs' addresses
# and titles. The plist below points to it.
cp Search.sdef "$APP/Contents/Resources/"

# Symbols stay out of the app. The linker leaves every function's name and a
# map back to the source in the binary — 15,000 entries, more than half of
# what the app weighed (6.5 MB of binary, 2.7 without them), and nothing the
# app reads while it runs. They are kept beside the build instead, as a dSYM
# that turns the addresses in a crash report back into names (Console, or
# atos -o build/Search.app.dSYM/Contents/Resources/DWARF/Search).
if [ "$CONFIG" = "release" ]; then
  rm -rf "$APP.dSYM"
  dsymutil "$BINARY" -o "$APP.dSYM" 2>/dev/null || echo "no dSYM this time" >&2
  strip -x "$APP/Contents/MacOS/$NAME"
fi

# The icon, drawn fresh each time — it is thirty lines of Swift, not an asset
# to keep in step with anything.
ICONSET="build/AppIcon.iconset"
ICONDOC="build/AppIcon.icon"
rm -rf "$ICONSET" "$ICONDOC"
SEARCH_DEV="$DEV" swift Icon/icon.swift "$ICONSET" "$ICONDOC" > /dev/null
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"
# macOS 26's Dark, Clear and Tinted Dock styles read the icon from an asset
# catalog compiled from the Icon Composer document; without one the Dock
# darkens the flat image and the mark goes black on black (#337). actool
# comes with Xcode 26 — with anything older, or only the command-line tools,
# the app keeps the .icns alone, as before. Only Assets.car is kept, not
# actool's own .icns: the one above goes on being the disk image's icon and
# the fallback. (macOS 14 and 15 show the flat pictures actool puts in
# Assets.car, drawn from the same document: the same mark, to within a
# pixel, on a plate with Apple's own corners.) --optimization space keeps
# those pictures zipped rather than lzfse'd: 666 KB of catalog instead of
# 800, every style still in it.
ICONNAME=""
ICONCAR="build/AppIcon.car"
rm -rf "$ICONCAR"
mkdir -p "$ICONCAR"
# Full paths: actool hands the document to a helper that runs elsewhere, and
# with "build/…" it finds nothing ("Icon export exited with status 255").
if xcrun actool "$PWD/$ICONDOC" --compile "$PWD/$ICONCAR" --platform macosx \
     --minimum-deployment-target "$MINIMUM" --app-icon AppIcon --optimization space \
     --output-partial-info-plist "$PWD/$ICONCAR/partial.plist" > /dev/null 2>&1 \
   && [ -f "$ICONCAR/Assets.car" ]; then
  cp "$ICONCAR/Assets.car" "$APP/Contents/Resources/Assets.car"
  ICONNAME="<key>CFBundleIconName</key><string>AppIcon</string>"
else
  echo "note: actool from Xcode 26 didn't compile the icon — no Dark or Tinted style this time" >&2
fi
rm -rf "$ICONCAR" "$ICONDOC"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  $ICONNAME
  <key>LSMinimumSystemVersion</key><string>$MINIMUM</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHumanReadableCopyright</key><string>© Office Commun · Search</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleScriptEnabled</key><true/>
  <key>OSAScriptingDefinition</key><string>Search.sdef</string>
  <!-- Handoff of web pages (Handoff.swift): a page picked up from another
       device opens here when Search is the default browser. -->
  <key>NSUserActivityTypes</key>
  <array><string>NSUserActivityTypeBrowsingWeb</string></array>
  <!-- Owning http and https is what sends a link clicked in Mail here.
       Appearing in Desktop & Dock → Default web browser also needs the
       XHTML document type below. -->
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>Web address</string>
      <key>CFBundleURLSchemes</key>
      <array><string>http</string><string>https</string></array>
    </dict>
    <!-- mailto, so Search can be the Mac's email app: an email link then
         opens the webmail chosen in Settings › General › Email links open
         in (Webmail.swift). Only ever made the default from that page's
         button; with no webmail chosen, a link that comes anyway goes on to
         the next mail app. -->
    <dict>
      <key>CFBundleURLName</key><string>Email address</string>
      <key>CFBundleURLSchemes</key>
      <array><string>mailto</string></array>
    </dict>
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Web page</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSItemContentTypes</key>
      <array><string>public.html</string><string>com.apple.web-internet-location</string></array>
    </dict>
    <!-- macOS only lists an app under Desktop & Dock → Default web browser
         when it claims public.xhtml as well as public.html. http and https
         alone, which Search already had, are not enough. -->
    <dict>
      <key>CFBundleTypeName</key><string>XHTML page</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSItemContentTypes</key>
      <array><string>public.xhtml</string></array>
    </dict>
    <!-- What a browser shows besides pages, listed under the Finder's Open
         With (#524): a PDF, a picture, plain text (code and logs conform to
         it), JSON. Alternate, so Search is offered there and never becomes
         what opens them on a double-click. Pictures by name rather than
         public.image, which takes in SVG: an SVG can carry a script, and
         opened from the Finder it would run with its folder to read. -->
    <dict>
      <key>CFBundleTypeName</key><string>Document</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array><string>com.adobe.pdf</string><string>public.png</string><string>public.jpeg</string><string>com.compuserve.gif</string><string>public.heic</string><string>org.webmproject.webp</string><string>public.tiff</string><string>public.plain-text</string><string>public.json</string></array>
    </dict>
  </array>
  <!-- A browser goes wherever it is pointed, including at http sites and at
       whatever is running on localhost. Icons (favicons) and ExtensionFetch
       fetch over URLSession, http included, and need this; Updater, AIEngine
       and Crx hold themselves to https before they ask. -->
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsArbitraryLoads</key><true/></dict>
  <!-- Since macOS 15, reaching a device on the local network (a .local
       name, a router's or a printer's address) needs the user's yes, and
       an app without this sentence is refused without being asked (#1348).
       No NSBonjourServices: a page at printer.local is looked up by name,
       not browsed for, and that list is only for browsing. Chrome lists
       one, _googlecast._tcp, for casting; Safari, part of macOS, needs none. -->
  <key>NSLocalNetworkUsageDescription</key>
  <string>Search uses the local network to open pages on devices and servers in your home or office, such as .local addresses.</string>
  <!-- A browser is asked for these by the pages it shows, not by itself. macOS
       still wants a sentence to put in its own prompt, and touching the APIs
       without one is a crash rather than a refusal. -->
  <key>NSCameraUsageDescription</key>
  <string>Websites you visit can ask to use your camera. Search asks you the first time each site does and keeps your answer; Settings › Privacy forgets them.</string>
  <key>NSMicrophoneUsageDescription</key>
  <string>Websites you visit can ask to use your microphone. Search asks you the first time each site does and keeps your answer; Settings › Privacy forgets them.</string>
  <!-- Location: the first key is the one macOS has always read; the second
       is the one CoreLocation's requestWhenInUseAuthorization documents.
       Same sentence in both. -->
  <key>NSLocationUsageDescription</key>
  <string>Websites you visit can ask for your location. Search asks you each time a site does, unless you choose Always allow for it; Settings › Privacy forgets those choices.</string>
  <key>NSLocationWhenInUseUsageDescription</key>
  <string>Websites you visit can ask for your location. Search asks you each time a site does, unless you choose Always allow for it; Settings › Privacy forgets those choices.</string>
  <key>NSDownloadsFolderUsageDescription</key>
  <string>Files you download are saved to your Downloads folder.</string>
  <!-- Only once you turn on Settings › Passwords › Fill in your contact
       details: your own card, never anyone else's (MeCard.swift). -->
  <key>NSContactsUsageDescription</key>
  <string>Search fills in forms with the details on your own card in Contacts, once you pick them under a box. It reads no one else's card and saves no copy of yours.</string>
</dict>
</plist>
PLIST
# A dev build's name, as a localised one: under the icon in the Dock, in
# ⌘Tab and in Finder, macOS shows the bundle's folder name otherwise. The
# plain names above stay "Search", matching the folder, since a folder named
# otherwise reads to macOS as renamed by hand, and then the folder wins.
if [ "$DEV" = 1 ]; then
  mkdir -p "$APP/Contents/Resources/en.lproj"
  printf '"CFBundleDisplayName" = "%s";\n"CFBundleName" = "%s";\n' "$SHOWN" "$SHOWN" \
    > "$APP/Contents/Resources/en.lproj/InfoPlist.strings"
  /usr/libexec/PlistBuddy -c "Add :LSHasLocalizedDisplayName bool true" "$APP/Contents/Info.plist"
fi

# Signing. A Developer ID certificate, when there is one, with the hardened
# runtime Gatekeeper insists on for anything notarised; otherwise ad-hoc,
# which is enough for the app to run on the machine that built it — and
# which the updater refuses to swap anything in under.
IDENTITY="$(resolve_signing_identity)"
# Ad-hoc signing is both no identity and "-" asked for by name (the tests).
# Neither names a team or a Developer ID certificate, so neither may embed a
# profile or carry its restricted entitlements.
IS_ADHOC=0
if is_adhoc_identity "$IDENTITY"; then
  IS_ADHOC=1
fi
# ship is a notarised Developer ID release or nothing.
require_ship_identity "$STEP" "$IDENTITY" || exit 1
# Passkeys need an entitlement Apple grants to browsers on request, and a
# Developer ID provisioning profile that carries it. With the profile next to
# this script (or at SEARCH_PROVISION_PROFILE), both go in; without it, the
# app is signed as before, because a restricted entitlement with no profile
# behind it is an app that won't open.
ENTITLEMENTS="Search.entitlements"
# A release that ships without it loses passkeys and the keychain items the
# entitled builds saved (1.0.6, build 202610241534, went out that way from a
# worktree the git-ignored profile hadn't been copied into): ship refuses.
if [ "$STEP" = "ship" ] && [ ! -f "$PROVISION_PROFILE" ] && [ -z "${SEARCH_ALLOW_NO_PASSKEYS:-}" ]; then
  echo "ship: $PROVISION_PROFILE is missing here (it's git-ignored: copy it from the main checkout, or set SEARCH_PROVISION_PROFILE)" >&2
  exit 1
fi
if [ "$IS_ADHOC" = 1 ]; then
  if [ -f "$PROVISION_PROFILE" ]; then
    echo "provisioning: $PROVISION_PROFILE is not embedded for ad-hoc signing (${SEARCH_SIGN_IDENTITY:-<empty>}) — restricted profile entitlements require a Developer ID Application identity; signing with Search.entitlements" >&2
    echo "passkeys: profile skipped for ad-hoc signing"
  fi
elif [ -f "$PROVISION_PROFILE" ]; then
  cp "$PROVISION_PROFILE" "$APP/Contents/embedded.provisionprofile"
  echo "passkeys: profile embedded"
  PROFILE_PLIST="$(mktemp -t search-profile)"
  if ! security cms -D -i "$PROVISION_PROFILE" > "$PROFILE_PLIST"; then
    echo "provisioning: couldn't decode $PROVISION_PROFILE with security cms -D" >&2
    rm -f "$PROFILE_PLIST"
    exit 1
  fi
  # The team the signing identity belongs to: from its "(TEAMID)" suffix,
  # or the certificate itself when the identity was named another way.
  SIGNER_TEAM="$(identity_team "$IDENTITY" || true)"
  if [ -z "$SIGNER_TEAM" ]; then
    echo "provisioning: couldn't read a team ID from signing identity “$IDENTITY” — set SEARCH_SIGN_IDENTITY to a Developer ID Application certificate" >&2
    rm -f "$PROFILE_PLIST"
    exit 1
  fi
  # Entitlements are generated from the profile itself, for whatever team
  # and bundle id the profile is for: a fork signs with its own entitlements,
  # never Office Commun's hardcoded ones.
  mkdir -p "$OUT"
  ENTITLEMENTS="$OUT/Search.entitlements"
  if ! RESOLVED_BUNDLE_ID="$(generate_entitlements "$PROFILE_PLIST" "Search.entitlements" "$ENTITLEMENTS" "$SIGNER_TEAM" "${SEARCH_BUNDLE_ID:-}")"; then
    rm -f "$PROFILE_PLIST"
    exit 1
  fi
  rm -f "$PROFILE_PLIST"
  if [ "$RESOLVED_BUNDLE_ID" != "$BUNDLE_ID" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $RESOLVED_BUNDLE_ID" "$APP/Contents/Info.plist"
  fi
  BUNDLE_ID="$RESOLVED_BUNDLE_ID"
  echo "bundle id: $BUNDLE_ID"
  echo "entitlements: $ENTITLEMENTS (from $PROVISION_PROFILE)"
fi
# The profile can be present and still lack the passkeys entitlement (an
# older profile, or one made without it). A shipped build without it loses
# passkeys and the keychain items the entitled builds saved; ship refuses,
# whether the entitlements came from a profile or from Search.entitlements.
if [ "$STEP" = "ship" ]; then
  require_passkeys_entitlement "$ENTITLEMENTS" || exit 1
fi
# No --deep: it is deprecated, and it earns nothing here. The bundle is the
# one binary in Contents/MacOS (the engine is its own download, and a devtools
# package its own) and its resources, with no nested code to sign first; an
# app that grew a framework or a helper would sign that explicitly, before
# this line.
if [ "$IS_ADHOC" = 0 ]; then
  codesign --force --timestamp --options runtime \
    --entitlements "$ENTITLEMENTS" \
    --sign "$IDENTITY" "$APP"
  echo "signed as: $IDENTITY"
else
  # A build that cannot sign at all is not a build: `|| true` here let one
  # through as though it had finished, leaving a bundle that would not open.
  # set -e stops it now, with codesign's own words above.
  #
  # Ad-hoc signs Search.entitlements, never $ENTITLEMENTS: the passkeys and
  # iCloud entitlements are restricted, granted by Apple to a Developer ID and
  # the provisioning profile that carries them, so a signature with no
  # certificate behind it that claims them is an app AMFI stops at launch.
  # An explicit "-" is the same ad-hoc signature as no identity at all.
  # Camera, microphone, location and contacts are not restricted, and hold
  # under the hardened runtime with no profile at all.
  codesign --force --options runtime --entitlements Search.entitlements --sign - "$APP"
  [ "$STEP" != "app" ] && echo "no Developer ID certificate found — the DMG will only open on this Mac" >&2
fi

echo "built: $APP as $SHOWN ($VERSION, $ARCH, build $BUILD)"
[ "$STEP" = "app" ] && exit 0

# The disk image: the app beside a shortcut to Applications, on a white
# window with an arrow between them — drawn by Installer/background.swift and
# laid out by Installer/dmg.py through dmgbuild, which writes the Finder's
# layout file itself, so no Finder is scripted and no window opens mid-build.
# dmgbuild is installed into .build the first time, and needs Python 3 and a
# network then; without it the image is the plain one it always was.
DMG="$OUT/$NAME.dmg"
ART="build/installer"
rm -rf "$ART" "$DMG"
DMGBUILD=".build/dmgbuild/bin/dmgbuild"
if [ ! -x "$DMGBUILD" ]; then
  { python3 -m venv .build/dmgbuild && .build/dmgbuild/bin/pip install --quiet "dmgbuild==1.6.7"; } >/dev/null 2>&1 || true
fi
if [ -x "$DMGBUILD" ] \
  && swift Installer/background.swift "$ART" >/dev/null \
  && tiffutil -cathidpicheck "$ART/background.png" "$ART/background@2x.png" -out "$ART/background.tiff" >/dev/null 2>&1
then
  "$DMGBUILD" -s Installer/dmg.py \
    -D app="$APP" -D background="$ART/background.tiff" -D icon="$APP/Contents/Resources/AppIcon.icns" \
    "$NAME" "$DMG" >/dev/null
else
  echo "note: no dmgbuild — a plain disk image, without its window laid out" >&2
  STAGE="build/dmg"
  rm -rf "$STAGE"
  mkdir -p "$STAGE"
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -volname "$NAME" -srcfolder "$STAGE" -ov -format UDZO -quiet "$DMG"
  rm -rf "$STAGE"
fi
rm -rf "$ART"
if [ "$IS_ADHOC" = 0 ]; then
  codesign --force --timestamp --sign "$IDENTITY" "$DMG"
fi
echo "packed: $DMG"

# The ZIP is what the updater fetches, and its hash is what the updater
# checks before opening it.
ZIP="$OUT/$NAME.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
SHA="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
echo "packed: $ZIP"

# What the updater reads. The first paragraph of NOTES.md, with the two
# characters JSON minds escaped, is the line under the version in Settings.
# Written last — after notarisation has stapled its ticket to the DMG, which
# changes it — so the DMG's hash is the one people download.
BASE="${SEARCH_DOWNLOAD_URL:-https://officecommun.com/search}"
BASE="${BASE%/}$SUBFOLDER"
NOTES=""
if [ -f NOTES.md ]; then
  NOTES="$(awk 'NF { printf "%s%s", (n++ ? " " : ""), $0; next } n { exit }' NOTES.md \
    | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"
fi
# The AI add-on's engine (engine.sh), when this release offers one: Apple
# Silicon only for now. SEARCH_AI_ENGINE_VERSION names it — a number that
# only goes up, as Search never takes a lower one — and the signed,
# notarised binary in build/engine/ goes beside the other files, under ai/,
# with its hash and size in the feed. The feed's own signature is what
# vouches for them; Search then checks the engine's signature itself.
AIBLOCK=""
write_engine() {
  local ENGINE="build/engine/search-ai-engine-arm64"
  [ "$ARCH" = "arm64" ] && [ -n "${SEARCH_AI_ENGINE_VERSION:-}" ] || return 0
  [[ "$SEARCH_AI_ENGINE_VERSION" =~ ^[0-9]+$ ]] || { echo "SEARCH_AI_ENGINE_VERSION is a whole number" >&2; exit 1; }
  [ -f "$ENGINE" ] || { echo "$ENGINE is missing — ./engine.sh arm64 makes it" >&2; exit 1; }
  codesign --verify --strict -R='anchor apple generic and identifier "com.officecommun.search.ai-engine" and certificate leaf[subject.OU] = "7BYKA895MC"' "$ENGINE" \
    || { echo "$ENGINE isn't signed with the Developer ID as com.officecommun.search.ai-engine" >&2; exit 1; }
  local FILE="search-ai-engine-arm64-$SEARCH_AI_ENGINE_VERSION"
  mkdir -p "$OUT/ai"
  cp "$ENGINE" "$OUT/ai/$FILE"
  AIBLOCK=",
  \"ai\": {\"engine\": {\"version\": $SEARCH_AI_ENGINE_VERSION, \"url\": \"$BASE/ai/$FILE\", \"sha256\": \"$(shasum -a 256 "$ENGINE" | cut -d' ' -f1)\", \"size\": $(stat -f%z "$ENGINE")}}"
  echo "engine: $OUT/ai/$FILE"
}
# The developer tools packages for this chip, built and signed by
# build_devtools, each served from devtools/ beside the other files, with
# its hash, size and its executable's hash in the feed. As for the engine,
# the feed's signature vouches for them; Search checks each package's own
# signature before every load.
DEVBLOCK=""
write_devtools() {
  local ENTRIES="" PACKAGE ENTRY
  for PACKAGE in "${DEVTOOLS_PACKAGES[@]}"; do
    case "$BUILT_DEVTOOLS" in *" $PACKAGE "*) ;; *) build_devtools "$PACKAGE" ;; esac
    ENTRY="$OUT/devtools/$PACKAGE.entry.json.feed"
    cp "$OUT/devtools/$PACKAGE.entry.json" "$ENTRY"
    plutil -insert url -string "$BASE/devtools/$(plutil -extract file raw -o - "$ENTRY")" "$ENTRY"
    plutil -remove file "$ENTRY"
    plutil -convert json -r "$ENTRY"
    ENTRIES="$ENTRIES${ENTRIES:+,}
$(cat "$ENTRY")"
    rm -f "$ENTRY"
  done
  [ -n "$ENTRIES" ] && DEVBLOCK=",
  \"devtools\": [$ENTRIES]"
  echo "devtools: ${#DEVTOOLS_PACKAGES[@]} package(s) in the feed"
}
# ML-DSA-65, on top of the Developer ID signature (idea 1722): the private
# key from SEARCH_MLDSA_KEY_FILE (a file scripts/mldsa-keygen wrote) or
# SEARCH_MLDSA_KEYCHAIN (the service of a generic password holding the same
# text), never from the repo. Asked for and not possible → stop. Once
# Updater.postQuantumKey is set, ship insists on it.
sign_postquantum() {
  local PUBLIC
  PUBLIC="$(sed -n 's/.*static let postQuantumKey = "\([A-Za-z0-9+/=]*\)".*/\1/p' Sources/Search/Updater.swift)"
  if [ -n "${SEARCH_MLDSA_KEY_FILE:-}" ] || [ -n "${SEARCH_MLDSA_KEYCHAIN:-}" ]; then
    [ -n "$PUBLIC" ] || { echo "asked to sign the feed with ML-DSA, but Updater.postQuantumKey is empty — paste the key scripts/mldsa-keygen printed" >&2; exit 1; }
    if [ -n "${SEARCH_MLDSA_KEY_FILE:-}" ]; then
      [ -r "$SEARCH_MLDSA_KEY_FILE" ] || { echo "SEARCH_MLDSA_KEY_FILE: can't read $SEARCH_MLDSA_KEY_FILE" >&2; exit 1; }
      swift scripts/mldsa.swift sign "$1/appcast.json" "$1/appcast.json.mldsa65" "$PUBLIC" < "$SEARCH_MLDSA_KEY_FILE"
    else
      security find-generic-password -s "$SEARCH_MLDSA_KEYCHAIN" -w \
        | swift scripts/mldsa.swift sign "$1/appcast.json" "$1/appcast.json.mldsa65" "$PUBLIC"
    fi
    [ -s "$1/appcast.json.mldsa65" ] || { echo "no ML-DSA signature came out — not packing the feed" >&2; exit 1; }
    echo "signed (ML-DSA-65): $1/appcast.json.mldsa65"
  elif [ -n "$PUBLIC" ] && [ "$STEP" = "ship" ]; then
    echo "Updater.postQuantumKey is set: ship signs the feed with ML-DSA too — set SEARCH_MLDSA_KEY_FILE or SEARCH_MLDSA_KEYCHAIN" >&2
    exit 1
  fi
}
write_appcast() {
  local DMGSHA
  DMGSHA="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"
  write_engine
  write_devtools
  cat > "$OUT/appcast.json" <<JSON
{
  "version": "$VERSION",
  "build": $BUILD,
  "url": "$BASE/$NAME.zip",
  "dmg": "$BASE/$NAME.dmg",
  "sha256": "$SHA",
  "dmgSha256": "$DMGSHA",
  "notes": "$NOTES",
  "minimumSystemVersion": "$MINIMUM"$AIBLOCK$DEVBLOCK
}
JSON
  echo "wrote: $OUT/appcast.json ($VERSION, $ARCH, build $BUILD)"
  # The same file, signed with the Developer ID that signs the app (codesign
  # keeps the signature in the file's extended attributes, ditto carries them
  # in the ZIP). Builds from 1.0.4 read only this one; older ones read the
  # plain file beside it. No key of its own to keep, or to lose.
  rm -f "$OUT/appcast.json.zip"
  if [ "$IS_ADHOC" = 0 ]; then
    local SIGNED
    SIGNED="$(mktemp -d)"
    cp "$OUT/appcast.json" "$SIGNED/appcast.json"
    codesign --force --timestamp --sign "$IDENTITY" --identifier com.officecommun.search.appcast "$SIGNED/appcast.json"
    sign_postquantum "$SIGNED"
    ditto -c -k --sequesterRsrc "$SIGNED" "$OUT/appcast.json.zip"
    rm -rf "$SIGNED"
    echo "signed: $OUT/appcast.json.zip"
  fi
}
if [ "$STEP" = "dmg" ]; then write_appcast; exit 0; fi

# Notarisation: Apple looks both over. The ticket is stapled to the image,
# so it opens on a Mac that has never seen this app and is offline; the ZIP
# is fetched by an app that already trusts it, and is left as hashed.
[ "$IS_ADHOC" = 1 ] && { echo "can't ship without a Developer ID certificate" >&2; exit 1; }
for PACKAGE in "${DEVTOOLS_PACKAGES[@]}"; do build_devtools "$PACKAGE"; done
for FILE in "$DMG" "$ZIP" "$OUT"/devtools/*.zip; do
  xcrun notarytool submit "$FILE" --keychain-profile "${SEARCH_NOTARY_PROFILE:-search}" --wait
done
xcrun stapler staple "$DMG"
write_appcast
echo "shipped: $DMG, $ZIP, $OUT/appcast.json and its signed ZIP — ./publish.sh <folder> puts them on the site"
