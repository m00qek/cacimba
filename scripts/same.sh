#!/bin/sh
# Check that two architectures' builds of the feed's packages hold the same
# files, so a test of one covers the other.
#
# Usage:
#   same.sh IMAGE BUILD OTHER
#       In the rootfs image IMAGE, extract every package under BUILD/<name>/
#       and OTHER/<name>/ (two OUTs of build.sh, e.g. aarch64_generic and
#       aarch64_cortex-a53) and compare the files each installs, by SHA-256.
#       Fails on any difference. A package built in only one of the two is
#       skipped, and said so.
#
#       feed.json's "tested-as" names the architecture an architecture
#       without a rootfs image of its own is tested as: the upstream
#       binaries are the same for both, and this checks it on every run.
#
# POSIX sh on the runner, plus docker.

set -eu
export LC_ALL=C

[ $# -eq 3 ] || { sed -n '/^# Usage:/,/^# POSIX/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
image=$1
a=$(cd "$2" && pwd)
b=$(cd "$3" && pwd)

docker run --rm -v "$a":/a:ro -v "$b":/b:ro "$image" sh -c '
	set -eu
	status=0 seen=
	for d in /a/*/ /b/*/; do
		p=$(basename "$d")
		case " $seen " in *" $p "*) continue ;; esac
		seen="$seen $p"
		if [ ! -d "/a/$p" ] || [ ! -d "/b/$p" ]; then
			echo "$p: built for one of the two only, not compared"
			continue
		fi
		for s in a b; do
			mkdir -p "/x/$s/$p"
			for f in "/$s/$p"/*.apk; do
				apk extract --allow-untrusted --destination "/x/$s/$p" "$f" >/dev/null
			done
			(cd "/x/$s/$p" && find . -type f -exec sha256sum {} + | sort -k 2) > "/x/$s.$p.sums"
		done
		if cmp -s "/x/a.$p.sums" "/x/b.$p.sums"; then
			echo "$p: the same $(wc -l < "/x/a.$p.sums") files"
		else
			echo "::error::$p: the two builds install different files:"
			# No diff in the rootfs: the lines of each side the other lacks.
			grep -vxF -f "/x/b.$p.sums" "/x/a.$p.sums" | sed "s/^/  first:  /" || true
			grep -vxF -f "/x/a.$p.sums" "/x/b.$p.sums" | sed "s/^/  second: /" || true
			status=1
		fi
	done
	exit "$status"
'
