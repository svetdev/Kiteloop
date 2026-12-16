#!/bin/bash
# check-release-live — is a published release really live, seen from outside?
#
# A release is finished when installed copies are offered it, not when the feed
# is pushed. What they are offered is two files on two hosts — the feed, and the
# zip it names — and either can be wrong while the other looks right: a feed
# that names a version whose download is missing, or a download that is not the
# one the feed describes. So this reads both the way an installed copy would,
# and prints one line per check:
#
#   - the feed answers and has an entry for the version;
#   - the address in that entry's enclosure answers, following redirects;
#   - the length that download reports is the length the enclosure states.
#
# The first check that fails is a refusal naming what was found, and a non-zero
# exit. It asks for the download's headers rather than its bytes, so it compares
# sizes and does not verify the signature: Sparkle does that when a copy updates.
# It writes nothing anywhere, and needs no credentials.
#
# The feed's address is SUFeedURL in Kiteloop/Kiteloop/Info.plist, the one every
# installed copy reads. The version is the tree's MARKETING_VERSION unless one
# is given.
#
#   ./scripts/check-release-live.sh             # the version this tree carries
#   ./scripts/check-release-live.sh 0.7.2       # an older release, with or without a v
#   ./scripts/check-release-live.sh --dry-run   # print the fetches, make none

set -u

PROJECT_YML_RELPATH="Kiteloop/project.yml"
INFO_PLIST_RELPATH="Kiteloop/Kiteloop/Info.plist"

usage() {
  awk 'NR == 1 { next } /^#/ { print; next } { exit }' "${BASH_SOURCE[0]}" |
    sed 's/^# \{0,1\}//'
}

pass() {
  printf 'ok       %s\n' "$*"
}

refuse() {
  printf 'REFUSED  %s\n' "$*" >&2
  exit 1
}

fail() {
  printf 'check-release-live: %s\n' "$*" >&2
}

# Every request goes through here, so a dry run has one place to stop them and
# the guard suite one command to stand in for.
fetch() {
  if [ "$dry_run" -eq 1 ]; then
    printf 'curl'
    printf " '%s'" "$@"
    printf '\n'
    return 0
  fi
  curl "$@"
}

# The feed's body, then its HTTP status on a line of its own.
fetch_feed() {
  fetch -sSL --max-time 60 -w '\n%{http_code}' "$1"
}

# The status and the Content-Length of the response the redirects end at.
fetch_download_headers() {
  fetch -sSLI --max-time 60 -o /dev/null -w '%{http_code} %header{content-length}' "$1"
}

# Read as XML rather than matched line by line: release notes are in the feed
# too, and can say anything, an enclosure's spelling included.
feed_value() {
  printf '%s\n' "$feed" | xmllint --nonet --xpath "string($1)" -
}

dry_run=0
version=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run) dry_run=1 ;;
    -h|--help) usage; exit 0 ;;
    -*) fail "unknown option $1"; usage >&2; exit 2 ;;
    *)
      if [ -n "$version" ]; then
        fail "one version at a time: $version, then $1."
        exit 2
      fi
      version=${1#v}
      ;;
  esac
  shift
done

# Resolved from where the script lives, so it works from any directory.
root=$(cd -- "$(dirname -- "$0")/.." && pwd -P) || exit 1

if [ -z "$version" ]; then
  version=$(sed -n 's/^ *MARKETING_VERSION: *"\{0,1\}\([^"]*\)"\{0,1\} *$/\1/p' "$root/$PROJECT_YML_RELPATH")
fi
# It is written into an XPath query below, so only a version's characters pass.
case "$version" in
  ''|*[!A-Za-z0-9.-]*) fail "not a version: '$version'."; exit 2 ;;
esac

feed_url=$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$root/$INFO_PLIST_RELPATH" 2>/dev/null)
if [ -z "$feed_url" ]; then
  fail "$INFO_PLIST_RELPATH names no SUFeedURL."
  exit 1
fi

if [ "$dry_run" -eq 1 ]; then
  printf 'Checking %s would run these:\n' "$version"
  fetch_feed "$feed_url"
  fetch_download_headers "<the enclosure address of the $version entry>"
  exit 0
fi

# --- The feed offers the version ---------------------------------------------

response=$(fetch_feed "$feed_url") || refuse "the feed could not be fetched: $feed_url"
status=${response##*$'\n'}
feed=${response%$'\n'*}
[ "$status" = 200 ] || refuse "the feed answered $status, not 200: $feed_url"

first=$(feed_value '//item[1]/*[local-name()="shortVersionString"]') ||
  refuse "the feed is not XML that can be read: $feed_url"
entry="//item[*[local-name()=\"shortVersionString\"]=\"$version\"]"
zip_url=$(feed_value "$entry/enclosure/@url")
stated=$(feed_value "$entry/enclosure/@length")
[ -n "$zip_url" ] ||
  refuse "the feed has no download for $version; its first entry is ${first:-missing}: $feed_url"
pass "the feed offers $version: $feed_url"

# --- The download answers ----------------------------------------------------

response=$(fetch_download_headers "$zip_url") || refuse "the download could not be fetched: $zip_url"
status=${response%% *}
reported=${response#* }
[ "$status" = 200 ] || refuse "the download answered $status, not 200: $zip_url"
pass "the download answers: $zip_url"

# --- The two agree -----------------------------------------------------------

if [ -z "$stated" ] || [ "$reported" != "$stated" ]; then
  refuse "the download is ${reported:-an unreported number of} bytes, but the feed states ${stated:-no length}"
fi
pass "the download is the $stated bytes the feed states"
