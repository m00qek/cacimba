#!/bin/sh
# Keep one GitHub issue per package whose upstream has a newer release.
#
# The upstream workflow runs this every week, and on a push that changes a
# package's Makefile, so a bump closes its issue at once.
#
# Usage:
#   upstream.sh [--dry-run]
#       For each "prebuilt" package in feed.json, read the GitHub repository
#       its PKG_SOURCE_URL downloads from
#       (https://github.com/<owner>/<repo>/releases/download/v$(PKG_VERSION)/)
#       and the tag of that repository's latest release (prereleases are
#       not latest), and compare it with the PKG_VERSION packaged:
#         - upstream newer, no issue: open one, labelled `upstream`;
#         - upstream newer, an issue: update its title and body in place;
#         - packaged version caught up: close the issue, naming the commit.
#       An issue is found by the marker <!-- cacimba-upstream:<package> -->
#       in its body, never by its title.
#
#       A package with "follows": "<package>" in feed.json is not looked up:
#       the issue of the package it follows says to bump it too.
#
#       --dry-run prints what it would do, and changes nothing.
#
#       A package that cannot be checked (a lookup failing, a tag that is not
#       v<digits>(.<digits>)*, a PKG_SOURCE_URL of another form) does not stop
#       the others; the run exits 1 at the end.
#
#       gh picks the repository the issues go to: GH_REPO, or the checkout's
#       remote.
#
# POSIX sh, plus git, gh, jq and newest.sh.

set -eu
export LC_ALL=C

usage() { sed -n '/^# Usage:/,/^# POSIX/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
dry=
case ${1-} in
	--dry-run) dry=1; shift ;;
	'') ;;
	*) usage ;;
esac
[ $# -eq 0 ] || usage

here=$(cd "$(dirname "$0")" && pwd)
cd "$here/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

failed=
# Upstream text (tags, release data) is never printed or put into shell or
# jq code: it goes through files, variables and --arg, and only a tag that
# passed the check below reaches an issue.
fail() { echo "::error::$1: $2"; failed="$failed $1"; }

# field FILE NAME: the value of the Makefile assignment NAME:= in FILE.
field() { sed -n "s/^$2:=//p" "$1" | head -n 1; }

# version STRING: whether STRING is <digits>(.<digits>)*, the whole of it.
version() {
	case $1 in
		''|*[!0-9.]*|.*|*.|*..*) return 1 ;;
	esac
}

# newer OLD NEW: 0 if the version NEW is above OLD, in newest.sh's order;
# 1 if not; 2 if they could not be compared.
newer() {
	[ "$1" != "$2" ] || return 1
	d=$(mktemp -d "$tmp/v.XXXXXX")
	: > "$d/x-$1-r0.apk"; : > "$d/x-$2-r0.apk"
	top=$(sh "$here/newest.sh" "$d"/*.apk 2>/dev/null) || return 2
	[ "$(basename "$top")" = "x-$2-r0.apk" ]
}

# ensure_label: the label `upstream` exists, or would in a dry run.
labelled=
ensure_label() {
	[ -z "$labelled" ] || return 0
	names=$(gh label list --limit 500 --json name --jq '.[].name') || return 1
	if ! printf '%s\n' "$names" | grep -qx upstream; then
		if [ -n "$dry" ]; then
			echo "would create the label upstream"
		else
			gh label create upstream --color 0e8a16 \
				--description "A newer upstream release to package" || return 1
		fi
	fi
	labelled=1
}

# The build and test commands of openwrt/README.md, for the first release.
release=$(jq -r '.releases | keys[0]' feed.json)
sdk=$(jq -r --arg r "$release" '.releases[$r].sdk' feed.json)

# Only labelled issues: on a public repository anyone may open one with a
# marker in it, but only a collaborator can label it.
gh issue list --state open --label upstream --limit 500 --json number,title,body > "$tmp/issues.json"

# body PACKAGE REPO OLD NEW PREFIX RELEASE_JSON: the issue's text.
body() {
	b_p=$1 b_repo=$2 b_old=$3 b_new=$4 b_prefix=$5 b_rel=$6
	# Asset names are upstream's: only plain ones are linked.
	jq -r '.assets[]?.name' "$b_rel" | grep -E '^[A-Za-z0-9._+-]+$' |
		grep -iE 'checksum|sha256' > "$tmp/sums" || true
	while IFS= read -r a; do
		case $a in "$b_prefix"*) echo "$a" ;; esac
	done < "$tmp/sums" > "$tmp/mine"
	dl=https://github.com/$b_repo/releases/download/v$b_new

	printf '%s\n' "<!-- cacimba-upstream:$b_p -->" \
		"Upstream [$b_repo](https://github.com/$b_repo) released **$b_new**; the feed packages **$b_old**." \
		"" \
		"- Release notes: https://github.com/$b_repo/releases/tag/v$b_new" \
		"- Changes: https://github.com/$b_repo/compare/v$b_old...v$b_new"
	n=$(grep -c . "$tmp/mine" || true)
	all=$(grep -c . "$tmp/sums" || true)
	if [ "$n" -ge 1 ] && [ "$n" -le 4 ]; then
		while IFS= read -r a; do echo "- Checksums: $dl/$a"; done < "$tmp/mine"
	elif [ "$all" -eq 1 ]; then
		echo "- Checksums: $dl/$(cat "$tmp/sums")"
	elif [ "$n" -gt 4 ]; then
		echo "- Checksums: on the release page, the \`$b_prefix…\` checksum files, one beside each download"
	elif [ "$all" -gt 1 ]; then
		echo "- Checksums: on the release page, among its $all checksum files"
	else
		echo "- Checksums: the release publishes none; take the \`sha256sum\` of each download"
	fi
	printf '%s\n' "" "To package it:" "" \
		"1. In \`openwrt/$b_p/Makefile\`, set \`PKG_VERSION:=$b_new\` and \`PKG_RELEASE:=1\`." \
		"2. Replace every \`PKG_HASH\` with the SHA-256 upstream publishes for that download (checksums above)." \
		"3. In the packages table of \`README.md\`, set its version to \`$b_new-r1\`." \
		"4. Build and test it locally, if you like: a pull request makes CI build and test it for every architecture." \
		"   \`\`\`sh" \
		"   sh scripts/build.sh $release openwrt/sdk:x86-64-$sdk x86_64 out $b_p" \
		"   sh scripts/test.sh openwrt/rootfs:x86_64-$sdk out $b_p" \
		"   \`\`\`"
	jq -r --arg p "$b_p" '.packages | to_entries[] | select(.value.follows == $p) | .key' \
		feed.json > "$tmp/followers"
	i=5
	while IFS= read -r f; do
		echo "$i. \`$f\` follows \`$b_p\`: in \`openwrt/$f/Makefile\`, set each package to the version and hash $b_p $b_new uses, and raise its \`PKG_RELEASE\` (never back to 1). Update its row in \`README.md\`, and build and test it the same way."
		i=$((i + 1))
	done < "$tmp/followers"
	echo "$i. Commit. Once the push reaches main, this issue closes."
	printf '%s\n' "" "_Kept by \`scripts/upstream.sh\`: edited when upstream moves again, closed when the feed catches up._"
}

for p in $(jq -r '.packages | keys[]' feed.json); do
	follows=$(jq -r --arg p "$p" '.packages[$p].follows // empty' feed.json)
	if [ -n "$follows" ]; then
		echo "$p: follows $follows, not looked up"
		continue
	fi
	build=$(jq -r --arg p "$p" '.packages[$p].build' feed.json)
	if [ "$build" != prebuilt ]; then
		echo "$p: $build, no upstream release to follow"
		continue
	fi

	mk=openwrt/$p/Makefile
	url=$(field "$mk" PKG_SOURCE_URL)
	# shellcheck disable=SC2016  # a literal $(PKG_VERSION) in the Makefile
	repo=$(printf '%s\n' "$url" |
		sed -n 's|^https://github\.com/\([A-Za-z0-9_.-]*/[A-Za-z0-9_.-]*\)/releases/download/v\$(PKG_VERSION)/$|\1|p')
	if [ -z "$repo" ]; then
		fail "$p" "its PKG_SOURCE_URL is not https://github.com/<owner>/<repo>/releases/download/v\$(PKG_VERSION)/"
		continue
	fi
	old=$(field "$mk" PKG_VERSION)
	if ! version "$old"; then
		fail "$p" "its PKG_VERSION is not <digits>(.<digits>)*"
		continue
	fi
	# shellcheck disable=SC2016  # up to the first literal $(
	prefix=$(field "$mk" PKG_SOURCE | sed 's/\$(.*//')

	# Each repository once: vmagent and victoria-metrics share one.
	rel=$tmp/release-$(printf '%s' "$repo" | tr / _)
	if [ ! -f "$rel.json" ] && [ ! -f "$rel.err" ]; then
		if gh api "repos/$repo/releases/latest" > "$rel.json" 2> "$rel.err"; then
			rm -f "$rel.err"
		else
			rm -f "$rel.json"
		fi
	fi
	if [ ! -f "$rel.json" ]; then
		fail "$p" "could not read the latest release of $repo"
		continue
	fi
	tag=$(jq -r '.tag_name // ""' "$rel.json")
	new=${tag#v}
	if [ "$tag" = "$new" ] || ! version "$new"; then
		fail "$p" "the latest release of $repo has a tag that is not v<digits>(.<digits>)*"
		continue
	fi

	jq --arg m "<!-- cacimba-upstream:$p -->" \
		'[.[] | select(.body | contains($m))] | sort_by(.number) | .[0] // empty' \
		"$tmp/issues.json" > "$tmp/issue.json"
	issue=$(jq -r '.number // empty' "$tmp/issue.json")

	cmp=0
	newer "$old" "$new" || cmp=$?
	if [ "$cmp" = 2 ]; then
		fail "$p" "could not compare $old with $new"
		continue
	fi

	if [ "$cmp" = 0 ]; then
		title="$p: $new available (packaged $old)"
		body "$p" "$repo" "$old" "$new" "$prefix" "$rel.json" > "$tmp/body"
		if [ -z "$issue" ]; then
			if ! ensure_label; then
				fail "$p" "could not create the label upstream"
			elif [ -n "$dry" ]; then
				echo "$p: $old -> $new: would open \"$title\":"
				sed 's/^/    | /' "$tmp/body"
			elif url=$(gh issue create --title "$title" --body-file "$tmp/body" --label upstream); then
				echo "$p: $old -> $new: opened $url"
			else
				fail "$p" "could not open its issue"
			fi
		elif [ "$(jq -r .title "$tmp/issue.json")" = "$title" ] &&
		     [ "$(jq -r .body "$tmp/issue.json")" = "$(cat "$tmp/body")" ]; then
			echo "$p: $old -> $new: issue #$issue is up to date"
		else
			if [ -n "$dry" ]; then
				echo "$p: $old -> $new: would update issue #$issue to \"$title\""
			elif gh issue edit "$issue" --title "$title" --body-file "$tmp/body" >/dev/null; then
				echo "$p: $old -> $new: updated issue #$issue"
			else
				fail "$p" "could not update issue #$issue"
			fi
		fi
	elif [ -n "$issue" ]; then
		commit=$(git log -1 --format=%h -G '^PKG_VERSION:=' -- "$mk")
		comment="The feed packages $old since $commit."
		if [ -n "$dry" ]; then
			echo "$p: $old, upstream $new: would close issue #$issue: $comment"
		elif gh issue close "$issue" --comment "$comment" >/dev/null; then
			echo "$p: $old, upstream $new: closed issue #$issue"
		else
			fail "$p" "could not close issue #$issue"
		fi
	else
		echo "$p: $old, upstream $new: nothing to do"
	fi
done

if [ -n "$failed" ]; then
	echo "Not checked:$failed" >&2
	exit 1
fi
