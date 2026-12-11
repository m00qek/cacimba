#!/bin/sh
# Refuse a change to a package that would publish nothing.
#
# The publish never replaces a file already in the feed (publish.sh file):
# a package changed without a new version keeps its old filename, so the
# change is built, tested and then silently not published.
#
# Usage:
#   bumped.sh BASE HEAD
#       For each package openwrt/<name>/ that changes between the commits
#       BASE and HEAD, fail unless its version goes up too, in the order
#       newest.sh uses (a lower one is a version the feed may still hold):
#         - a Makefile that builds the package named after it: PKG_VERSION
#           or PKG_RELEASE;
#         - a Makefile of several packages, each with its own version
#           (perses-plugins: <plugin version>-r$(PKG_RELEASE)): PKG_RELEASE,
#           the one part of every version it builds.
#       What is not in the package is not a change: README and other .md
#       files, test.sh, and comment lines of the Makefile. A package new in
#       HEAD, or removed from it, is not checked.
#
#       Run from a checkout holding both commits. Prints a GitHub Actions
#       error per package refused.
#
# POSIX sh, plus git and newest.sh.

set -eu
export LC_ALL=C

[ $# -eq 2 ] || { sed -n '/^# Usage:/,/^# POSIX/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
base=$1 head=$2
here=$(cd "$(dirname "$0")" && pwd)

# field TEXT NAME: the value of the Makefile assignment NAME:= in TEXT.
field() { printf '%s\n' "$1" | sed -n "s/^$2:=//p"; }
# newer OLD NEW: whether the version NEW (<version>-r<release>) is above OLD.
newer() {
	[ "$1" != "$2" ] || return 1
	d=$(mktemp -d)
	: > "$d/x-$1.apk"; : > "$d/x-$2.apk"
	top=$(sh "$here/newest.sh" "$d"/*.apk) || { rm -rf "$d"; return 1; }
	rm -rf "$d"
	[ "$(basename "$top")" = "x-$2.apk" ]
}
# code TEXT: a Makefile without its comment lines.
code() { printf '%s\n' "$1" | grep -v '^[[:space:]]*#' || true; }

status=0
# Paths as they are, not quoted: a non-ASCII name would hide its package.
git() { command git -c core.quotePath=false "$@"; }

for p in $(git diff --name-only "$base" "$head" -- openwrt/ | sed -n 's|^openwrt/\([^/]*\)/.*|\1|p' | sort -u); do
	mk=openwrt/$p/Makefile
	new=$(git show "$head:$mk" 2>/dev/null) || continue
	old=$(git show "$base:$mk" 2>/dev/null) || continue
	changed=$(git diff --name-only "$base" "$head" -- "openwrt/$p/" |
		grep -vxE ".*\.md|openwrt/$p/test\.sh|$mk" || true)
	[ -n "$changed" ] || [ "$(code "$old")" != "$(code "$new")" ] || continue

	n=$(field "$new" PKG_NAME)
	if printf '%s\n' "$new" | grep -qF "BuildPackage,$n))"; then
		newer "$(field "$old" PKG_VERSION)-r$(field "$old" PKG_RELEASE)" \
		      "$(field "$new" PKG_VERSION)-r$(field "$new" PKG_RELEASE)" && continue
		echo "::error file=$mk::$p changed but its version ($(field "$new" PKG_VERSION)-r$(field "$new" PKG_RELEASE)) is not above $(field "$old" PKG_VERSION)-r$(field "$old" PKG_RELEASE): the publish would keep the old package. Raise PKG_RELEASE."
	else
		newer "0-r$(field "$old" PKG_RELEASE)" "0-r$(field "$new" PKG_RELEASE)" && continue
		echo "::error file=$mk::$p changed but its PKG_RELEASE ($(field "$new" PKG_RELEASE)) is not above $(field "$old" PKG_RELEASE): it is in the version of every package this Makefile builds, so the publish would keep the old packages. Raise PKG_RELEASE."
	fi
	status=1
done
exit $status
