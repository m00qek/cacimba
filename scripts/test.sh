#!/bin/sh
# Install built packages in an OpenWrt rootfs container and run their tests.
#
# Usage:
#   test.sh IMAGE BUILD PACKAGE...
#       In the rootfs image IMAGE, e.g. openwrt/rootfs:x86_64-25.12.6,
#       install the apks under BUILD/<PACKAGE>/ (the OUT of build.sh) with
#       their dependencies, then run each package's openwrt/<PACKAGE>/test.sh,
#       if it has one.
#
#       Dependencies come from OpenWrt's feeds. A package that depends on
#       another of this feed's packages, such as the perses-plugin-* on
#       perses, also gets this feed as published, added as a router adds it,
#       with the key in apk.pub, and the dependency from there. So that one
#       must be published first, for the release and architecture tested: a
#       new pair of such packages, or a new release or architecture, cannot
#       be tested until it is (not solved here). And a change to both at
#       once is tested against the dependency as published, not as built in
#       the same run. A feed that cannot be read fails the test. The apks
#       under test are installed from BUILD, whatever is published, and the
#       test checks it. CACIMBA_FEED overrides the feed's URL
#       (https://m00qek.github.io/cacimba).
#
#       The container is privileged, so a package's test can run its service
#       in ujail as procd would.
#
#       If apk update or apk add fails, a download step, the package's run
#       starts again in a fresh container, up to 3 times in all, for the
#       reasons build.sh gives: a container's DNS lookups go straight to the
#       network's servers, with none of the host resolver's retries, and a
#       container keeps the servers it started with. Either may also fail for
#       the package, not the network (a dependency no feed provides, a
#       package that does not install, a feed with no index for the release
#       or architecture), which then fails 3 times. A failing check or
#       package test is not retried.
#
#       The packages are unsigned here (build.sh output), so they are
#       installed with --allow-untrusted; the feed signs them on publish.
#
# POSIX sh on the runner, plus docker.

set -eu
export LC_ALL=C

[ $# -ge 3 ] || { sed -n '/^# Usage:/,/^# POSIX/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
image=$1 build=$2
shift 2

root=$(cd "$(dirname "$0")/.." && pwd)
feed=${CACIMBA_FEED:-https://m00qek.github.io/cacimba}
build=$(cd "$build" && pwd)

for p in "$@"; do
	set -- "$build/$p"/*.apk
	[ -f "$1" ] || { echo "::error::test.sh: no apk built for $p" >&2; exit 1; }
	echo "== $p"
	tests=
	[ -f "$root/openwrt/$p/test.sh" ] && tests="-v $root/openwrt/$p/test.sh:/test.sh:ro"
	run() {
	# shellcheck disable=SC2086  # $tests: one -v option, a path without spaces
	docker run --rm --privileged -v "$build/$p":/pkgs:ro $tests \
		-v "$root/apk.pub":/etc/apk/keys/cacimba.pem:ro -e FEED="$feed" \
		-e OURS="$(for d in "$root"/openwrt/*/; do basename "$d"; done | tr '\n' ' ')" "$image" sh -c '
		set -e
		mkdir -p /var/lock /var/run
		# This feed, as a router adds it, for a package that depends on one
		# of its packages; apk update fails if it cannot read any of its
		# repositories.
		for f in /pkgs/*.apk; do
			apk adbdump "$f" | sed -n "/^  depends:/,/^  [a-z]/s/^    - //p"
		done > /tmp/depends
		for d in $OURS; do
			grep -qx "$d" /tmp/depends || continue
			. /etc/openwrt_release
			echo "$FEED/openwrt/${DISTRIB_RELEASE%.*}/$DISTRIB_ARCH/packages.adb" \
				>> /etc/apk/repositories.d/customfeeds.list
			echo "depends on $d: this feed added"
			break
		done
		# Exit 75 and 76: a download step failed, which test.sh retries.
		apk update >/dev/null || exit 75
		apk add --allow-untrusted /pkgs/*.apk || exit 76
		# The apks under test are what is installed, not a published one.
		for f in /pkgs/*.apk; do
			info=$(apk adbdump "$f")
			nv=$(echo "$info" | sed -n "s/^  name: //p")-$(echo "$info" | sed -n "s/^  version: //p")
			apk list -I 2>/dev/null | awk -v nv="$nv" "\$1 == nv { found = 1 } END { exit !found }" ||
				{ echo "$f: $nv is not what is installed" >&2; exit 1; }
		done
		# Every package here runs a service: an upgrade must restart it, or
		# the old version keeps running under the new one.
		for f in /pkgs/*.apk; do
			apk adbdump "$f" | grep -q "init.d/.* restart" ||
				{ echo "$f: its upgrade does not restart the service" >&2; exit 1; }
			# A directory of its own in /etc is for the user'"'"'s files: a
			# sysupgrade must keep it, through a keep.d line the package
			# ships naming it or a parent (conffiles keeps only the files
			# it lists). OpenWrt'"'"'s shared directories are left out.
			dump=$(apk adbdump "$f")
			keep=$(echo "$dump" |
				sed -n "/^  - name: lib\/upgrade\/keep.d\$/,/^  - name: /s/^      - name: //p" |
				while read -r k; do cat "/lib/upgrade/keep.d/$k"; done)
			for d in $(echo "$dump" | sed -n "s/^  - name: etc\/\([^/]*\)\$/\1/p" |
				grep -vxE "config|init\.d|uci-defaults|hotplug\.d"); do
				echo "$keep" | grep -qxF -e /etc -e /etc/ -e "/etc/$d" -e "/etc/$d/" ||
					{ echo "$f: /etc/$d is not kept across a sysupgrade (no keep.d line names it)" >&2; exit 1; }
			done
		done
		if [ -f /test.sh ]; then sh /test.sh; else echo "no test.sh: installed only"; fi
	'
	}
	n=1
	while :; do
		rc=0
		run || rc=$?
		case $rc in
			75) step="apk update" ;;
			76) step="apk add" ;;
			*) break ;;
		esac
		[ "$n" -lt 3 ] || { echo "::error::test.sh: $p: $step failed 3 times; see the troubleshooting in openwrt/README.md" >&2; exit 1; }
		echo "::warning::test.sh: $p: $step failed (attempt $n of 3); retrying in a fresh container" >&2
		sleep $((n * n * 5 - n * 5 + 5))
		n=$((n + 1))
	done
	[ "$rc" -eq 0 ] || exit "$rc"
done
