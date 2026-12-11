#!/bin/sh
# Test upstream.sh's decisions without the network.
#
# Usage:
#   upstream-test.sh
#       Run upstream.sh on a fixture feed, with a stub gh that serves fixture
#       releases and issues and records every change asked of it, and check
#       what it opened, updated and closed, what it refused, and that a
#       second run and a --dry-run change nothing.
#
# POSIX sh, plus git and jq.

# Makefile and Markdown text, written literally: $(...) and `...` included.
# shellcheck disable=SC2016
set -eu
export LC_ALL=C

[ $# -eq 0 ] || { sed -n '/^# Usage:/,/^# POSIX/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT

# The fixture feed: scripts, feed.json and one Makefile per package.
mkdir -p "$t/feed/scripts" "$t/stub/rel" "$t/bin"
cp "$here/upstream.sh" "$here/newest.sh" "$t/feed/scripts/"
cat > "$t/feed/feed.json" <<'EOF'
{ "releases": { "25.12": { "sdk": "25.12.6" } },
  "packages": {
    "ahead":    { "build": "prebuilt" },
    "caughtup": { "build": "prebuilt" },
    "behind":   { "build": "prebuilt" },
    "edited":   { "build": "prebuilt" },
    "badtag":   { "build": "prebuilt" },
    "gone":     { "build": "prebuilt" },
    "badurl":   { "build": "prebuilt" },
    "rcver":    { "build": "prebuilt" },
    "failing":  { "build": "prebuilt" },
    "plugins":  { "build": "noarch", "follows": "ahead" } } }
EOF
mk() { # PACKAGE VERSION URL
	mkdir -p "$t/feed/openwrt/$1"
	printf 'PKG_NAME:=%s\nPKG_VERSION:=%s\nPKG_RELEASE:=1\nPKG_SOURCE:=%s-linux-$(ARCH)-v$(PKG_VERSION).tar.gz\nPKG_SOURCE_URL:=%s\n' \
		"$1" "$2" "$1" "$3" > "$t/feed/openwrt/$1/Makefile"
}
gh_url() { echo "https://github.com/up/$1/releases/download/v\$(PKG_VERSION)/"; }
mk ahead 1.0.0 "$(gh_url shared)"        # shares a repository with caughtup
mk caughtup 1.2.0 "$(gh_url shared)"
mk behind 2.0.0 "$(gh_url behind)"
mk edited 1.0.0 "$(gh_url edited)"
mk badtag 1.0.0 "$(gh_url badtag)"
mk gone 1.0.0 "$(gh_url gone)"
mk badurl 1.0.0 "https://example.com/badurl/v\$(PKG_VERSION)/"
mk rcver 1.0.0-rc1 "$(gh_url rcver)"     # a version that cannot be compared
mk failing 1.0.0 "$(gh_url failing)"     # the stub refuses to open its issue
mkdir -p "$t/feed/openwrt/plugins"; printf 'PKG_NAME:=plugins\n' > "$t/feed/openwrt/plugins/Makefile"
git -C "$t/feed" init -q
git -C "$t/feed" add -A
git -C "$t/feed" -c user.name=t -c user.email=t@t commit -qm fixture

# Upstream's latest releases; up/gone has none.
rel() { # REPO TAG ASSET...
	r=$1 tag=$2; shift 2
	jq -n --arg tag "$tag" '{tag_name: $tag, assets: [$ARGS.positional[] | {name: .}]}' --args "$@" \
		> "$t/stub/rel/up_$r.json"
}
rel shared v1.2.0 ahead-linux-amd64-v1.2.0_checksums.txt other-linux-amd64-v1.2.0_checksums.txt
rel behind v1.9.0
rel edited v1.1.0 checksums.txt
rel badtag 'v1.1.0;touch /tmp/pwned'
rel rcver v1.0.0
rel failing v2.0.0

# Open issues: caughtup's, edited's and rcver's, labelled, with markers;
# one with only ahead's title, and one with behind's marker but no label,
# as anyone could open: both must be left alone.
jq -n '[{number: 7, labels: ["upstream"], title: "caughtup: 1.2.0 available (packaged 1.1.0)", body: "<!-- cacimba-upstream:caughtup -->\nold"},
        {number: 9, labels: ["upstream"], title: "edited: 1.0.5 available (packaged 1.0.0)", body: "<!-- cacimba-upstream:edited -->\nold"},
        {number: 11, labels: ["upstream"], title: "rcver: 1.0.0 available", body: "<!-- cacimba-upstream:rcver -->\nold"},
        {number: 12, labels: [], title: "behind", body: "<!-- cacimba-upstream:behind -->"},
        {number: 13, labels: ["upstream"], title: "ahead: 1.2.0 available (packaged 1.0.0)", body: "no marker"}]' > "$t/stub/issues.json"
: > "$t/stub/labels"

# The stub gh: reads from the fixtures, records changes in calls.
cat > "$t/bin/gh" <<'EOF'
#!/bin/sh
set -eu
s=$STUB
cmd="$1 $2"; shift 2
title= bodyfile= comment= n= label=
case $cmd in "issue edit"|"issue close") n=$1; shift ;; esac
while [ $# -gt 0 ]; do
	case $1 in
		--title) title=$2; shift ;;
		--body-file) bodyfile=$2; shift ;;
		--comment) comment=$2; shift ;;
		--label) label=$2; shift ;;
	esac
	shift
done
case $cmd in
	api\ repos/*)
		r=${cmd#api repos/}; r=${r%/releases/latest}
		echo "$r" >> "$s/lookups"
		f=$s/rel/$(echo "$r" | tr / _).json
		[ -f "$f" ] || { echo "HTTP 404: Not Found" >&2; exit 1; }
		cat "$f" ;;
	"issue list") jq --arg l "$label" 'map(select($l == "" or (.labels | index($l))))' "$s/issues.json" ;;
	"label list") cat "$s/labels" ;;
	"label create") echo upstream >> "$s/labels"; echo "label create" >> "$s/calls" ;;
	"issue create")
		case $title in failing:*) echo "HTTP 502" >&2; exit 1 ;; esac
		n=$(( $(jq '[.[].number] | max' "$s/issues.json") + 1 ))
		jq --argjson n "$n" --arg ti "$title" --arg l "$label" --rawfile b "$bodyfile" \
			'. + [{number: $n, labels: [$l], title: $ti, body: ($b | rtrimstr("\n"))}]' "$s/issues.json" > "$s/i" && mv "$s/i" "$s/issues.json"
		cp "$bodyfile" "$s/body-$n"
		echo "create $n $title" >> "$s/calls"
		echo "https://github.com/x/y/issues/$n" ;;
	"issue edit")
		jq --argjson n "$n" --arg ti "$title" --rawfile b "$bodyfile" \
			'map(if .number == $n then .title = $ti | .body = ($b | rtrimstr("\n")) else . end)' "$s/issues.json" > "$s/i" && mv "$s/i" "$s/issues.json"
		echo "edit $n $title" >> "$s/calls" ;;
	"issue close")
		jq --argjson n "$n" 'map(select(.number != $n))' "$s/issues.json" > "$s/i" && mv "$s/i" "$s/issues.json"
		echo "close $n $comment" >> "$s/calls" ;;
	*) echo "stub gh: unexpected: $cmd" >&2; exit 1 ;;
esac
EOF
chmod +x "$t/bin/gh"

failures=0
check() { # WHAT COMMAND...
	what=$1; shift
	if "$@"; then echo "ok   $what"; else echo "FAIL $what"; failures=$((failures + 1)); fi
}
run() { # OUT [ARG]: run upstream.sh, its output in OUT, its status in OUT.rc
	: > "$t/stub/calls"; : > "$t/stub/lookups"
	rc=0
	STUB=$t/stub PATH=$t/bin:$PATH sh "$t/feed/scripts/upstream.sh" "$@" > "$t/out" 2>&1 || rc=$?
	echo "$rc" > "$t/out.rc"
}
has() { grep -qxF -- "$1" "$t/stub/calls"; }
said() { grep -qF -- "$1" "$t/out"; }
calls() { [ "$(grep -c . "$t/stub/calls" || true)" = "$1" ]; }
commit=$(git -C "$t/feed" log -1 --format=%h)

echo "== first run"
run
check "exits 1 for the packages it could not check" [ "$(cat "$t/out.rc")" = 1 ]
check "creates the label once" has "label create"
check "ahead: opens an issue, past the title-only look-alike #13" has "create 14 ahead: 1.2.0 available (packaged 1.0.0)"
check "ahead: the issue carries its marker" grep -qxF "<!-- cacimba-upstream:ahead -->" "$t/stub/body-14"
check "ahead: links the package's own checksums" grep -qF "https://github.com/up/shared/releases/download/v1.2.0/ahead-linux-amd64-v1.2.0_checksums.txt" "$t/stub/body-14"
check "ahead: not another package's checksums" sh -c "! grep -qF other-linux '$t/stub/body-14'"
check "ahead: links the comparison" grep -qF "https://github.com/up/shared/compare/v1.0.0...v1.2.0" "$t/stub/body-14"
check "ahead: says PKG_RELEASE:=1" grep -qF 'PKG_RELEASE:=1' "$t/stub/body-14"
check "ahead: tells to bump plugins, raising its release" grep -qF '`plugins` follows `ahead`' "$t/stub/body-14"
check "caughtup: closes #7 naming the commit" has "close 7 The feed packages 1.2.0 since $commit."
check "edited: updates #9 in place" has "edit 9 edited: 1.1.0 available (packaged 1.0.0)"
check "behind: nothing" said "behind: 2.0.0, upstream 1.9.0: nothing to do"
check "badtag: refused" said "::error::badtag: the latest release of up/badtag has a tag that is not"
check "badtag: its tag is never printed" sh -c "! grep -qF pwned '$t/out'"
check "gone: lookup failure reported" said "::error::gone: could not read the latest release of up/gone"
check "badurl: refused" said "::error::badurl: its PKG_SOURCE_URL is not"
check "plugins: not looked up" said "plugins: follows ahead, not looked up"
check "a shared repository is looked up once" [ "$(grep -cx up/shared "$t/stub/lookups")" = 1 ]
check "rcver: refused, its issue #11 left open" said "::error::rcver: its PKG_VERSION is not"
check "rcver: #11 not closed" sh -c "! grep -q '^close 11' '$t/stub/calls'"
check "behind: the unlabelled #12 with its marker is not adopted" sh -c "! grep -q ' 12 ' '$t/stub/calls'"
check "failing: a failed create is reported" said "::error::failing: could not open its issue"
check "failing: and the run goes on to the next package" said "plugins: follows ahead, not looked up"
check "ahead: says to update the README's version" grep -qF '3. In the packages table of `README.md`, set its version to `1.2.0-r1`.' "$t/stub/body-14"
check "ahead: the follower step, then the commit step" grep -qF '6. Commit.' "$t/stub/body-14"
check "no other change" calls 4

echo "== second run, nothing new upstream"
run
check "changes nothing" calls 0
check "still exits 1 for the packages it cannot check" [ "$(cat "$t/out.rc")" = 1 ]
check "ahead: its issue is up to date" said "ahead: 1.0.0 -> 1.2.0: issue #14 is up to date"

echo "== dry run, after upstream moves on"
rel shared v1.3.0
run --dry-run
check "dry run changes nothing" calls 0
check "dry run says what it would update" said "ahead: 1.0.0 -> 1.3.0: would update issue #14"

[ "$failures" = 0 ] || { echo "$failures failed" >&2; exit 1; }
echo "all passed"
