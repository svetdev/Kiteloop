#!/bin/bash
# test-check-release-live — assert the pass and the refusals in
# scripts/check-release-live.sh, with no network.
#
# The script is run right after a release, when the answer is nearly always yes,
# so a check that has stopped checking looks exactly like a release that is
# live. What has to be shown is that each wrong state is refused, and none of
# them can be staged against the real feed. So a copy of the script runs in a
# throwaway tree with a stand-in curl first on PATH, which records each call and
# answers from a feed file and the status and length each case sets.
#
#   ./scripts/test-check-release-live.sh

set -u

here=$(cd -- "$(dirname -- "$0")" && pwd -P) || exit 1

tmp=$(mktemp -d -t test-check-release-live) || exit 1
trap 'rm -rf "$tmp"' EXIT

failed=0

check() {
  local name=$1 expected=$2 actual=$3
  if [ "$actual" = "$expected" ]; then
    printf '  ok    %s\n' "$name"
  else
    printf '  FAIL  %s\n          expected: %s\n          actual:   %s\n' \
      "$name" "$expected" "$actual"
    failed=$((failed + 1))
  fi
}

check_contains() {
  local name=$1 needle=$2 haystack=$3
  case "$haystack" in
    *"$needle"*) printf '  ok    %s\n' "$name" ;;
    *)
      printf '  FAIL  %s\n          expected to contain: %s\n          actual:   %s\n' \
        "$name" "$needle" "$haystack"
      failed=$((failed + 1))
      ;;
  esac
}

# --- The throwaway tree and the stand-in curl --------------------------------

feed_url='https://example.test/appcast.xml'
zip_url='https://example.test/v0.3.0/Kiteloop-0.3.0.zip'
old_zip_url='https://example.test/v0.2.0/Kiteloop-0.2.0.zip'

repo="$tmp/repo"
mkdir -p "$repo/scripts" "$repo/Kiteloop/Kiteloop" "$repo/bin" || exit 1
cp "$here/check-release-live.sh" "$repo/scripts/" || exit 1
printf 'targets:\n  Kiteloop:\n    settings:\n      base:\n        MARKETING_VERSION: "0.3.0"\n' \
  >"$repo/Kiteloop/project.yml"
cat >"$repo/Kiteloop/Kiteloop/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
	<key>SUFeedURL</key>
	<string>$feed_url</string>
</dict>
</plist>
PLIST

# The newer entry's notes quote an enclosure and a version of their own, which
# only a reader that matches lines would take for an entry.
cat >"$tmp/feed.xml" <<FEED
<?xml version="1.0" standalone="yes"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
  <channel>
    <item>
      <sparkle:shortVersionString>0.3.0</sparkle:shortVersionString>
      <description><![CDATA[<sparkle:shortVersionString>0.9.0</sparkle:shortVersionString>
<enclosure url="https://example.test/notes.zip" length="1"/>]]></description>
      <enclosure url="$zip_url" length="3000" type="application/octet-stream"/>
    </item>
    <item>
      <sparkle:shortVersionString>0.2.0</sparkle:shortVersionString>
      <enclosure url="$old_zip_url" length="2000" type="application/octet-stream"/>
    </item>
  </channel>
</rss>
FEED

# The last argument is the address. The feed's answer is its body and then its
# status; any other address answers with a status and a length.
calls="$tmp/calls"
cat >"$repo/bin/curl" <<STUB
#!/bin/bash
url=\${!#}
printf '%s\n' "\$url" >>"$calls"
[ "\${FAKE_CURL_EXIT:-0}" = 0 ] || exit "\$FAKE_CURL_EXIT"
if [ "\$url" = "$feed_url" ]; then
  cat "\${FAKE_FEED:-$tmp/feed.xml}"
  printf '\n%s' "\${FAKE_FEED_STATUS:-200}"
else
  printf '%s %s' "\${FAKE_ZIP_STATUS:-200}" "\${FAKE_ZIP_LENGTH-3000}"
fi
STUB
chmod +x "$repo/bin/curl"

# Sets `out` and `status`, from outside the tree so that finding it is
# exercised too.
run_check() {
  : >"$calls"
  out=$(cd "$tmp" && PATH="$repo/bin:$PATH" "$repo/scripts/check-release-live.sh" "$@" 2>&1)
  status=$?
}

# --- A release that is live --------------------------------------------------

printf '\nlive\n'

run_check
check 'a feed and a download that agree pass' 0 "$status"
check 'with one line per check' \
  "ok       the feed offers 0.3.0: $feed_url
ok       the download answers: $zip_url
ok       the download is the 3000 bytes the feed states" "$out"
check 'having fetched the feed and then the address it names' \
  "$feed_url
$zip_url" "$(cat "$calls")"

FAKE_ZIP_LENGTH=2000 run_check v0.2.0
check 'an older version, with its v, is checked against its own entry' 0 "$status"
check_contains 'and its own download' "$old_zip_url" "$(cat "$calls")"

# --- The refusals ------------------------------------------------------------

printf '\nrefusals\n'

run_check 0.4.0
check 'a feed without the version is refused' 1 "$status"
check_contains 'naming the version and what the feed has first' \
  'no download for 0.4.0; its first entry is 0.3.0' "$out"
check 'and no download is fetched' "$feed_url" "$(cat "$calls")"

run_check 0.9.0
check 'a version only the release notes mention is not an entry' 1 "$status"

FAKE_FEED_STATUS=404 run_check
check 'a feed that does not answer is refused' 1 "$status"
check_contains 'naming its status' 'the feed answered 404' "$out"

printf 'not a feed\n' >"$tmp/not-a-feed"
FAKE_FEED="$tmp/not-a-feed" run_check
check 'a feed that is not XML is refused' 1 "$status"
check_contains 'as that' 'not XML that can be read' "$out"

FAKE_CURL_EXIT=6 run_check
check 'a host that cannot be reached is refused' 1 "$status"
check_contains 'as that' 'the feed could not be fetched' "$out"

FAKE_ZIP_STATUS=404 run_check
check 'a download that is missing is refused' 1 "$status"
check_contains 'naming its status and its address' \
  "the download answered 404, not 200: $zip_url" "$out"

FAKE_ZIP_LENGTH=2999 run_check
check 'a length that disagrees is refused' 1 "$status"
check_contains 'naming both lengths' \
  'the download is 2999 bytes, but the feed states 3000' "$out"

FAKE_ZIP_LENGTH='' run_check
check 'a download that reports no length is refused' 1 "$status"

# --- Dry run and usage -------------------------------------------------------

printf '\ndry run\n'

run_check --dry-run
check 'a dry run exits 0' 0 "$status"
check 'and fetches nothing' '' "$(cat "$calls")"
check_contains 'it prints the feed fetch' "'$feed_url'" "$out"
check_contains "and the download fetch for the tree's version" \
  'the enclosure address of the 0.3.0 entry' "$out"

run_check --help
check_contains '--help prints the usage lines' '--dry-run' "$out"

run_check --nope
check 'an unknown option is refused' 2 "$status"

printf '\n'
if [ "$failed" -eq 0 ]; then
  printf 'test-check-release-live: all cases passed.\n'
  exit 0
fi
printf 'test-check-release-live: %s case(s) failed.\n' "$failed" >&2
exit 1
