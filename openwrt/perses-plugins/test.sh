#!/bin/sh
# Smoke test, run by scripts/test.sh in an OpenWrt rootfs with every
# perses-plugin-* package installed, and perses, which they depend on (it is
# tested with its own builtin plugins): each one's archive is where the
# perses service points Perses at, named NAME-VERSION.tar.gz, is a plugin,
# and is not one of perses' builtins, which share that directory.
set -eu

fail() { echo "perses-plugins test: $*" >&2; exit 1; }

dir=/usr/share/perses/plugins-archive
count=0
for pkg in $(apk info 2>/dev/null | grep '^perses-plugin-'); do
	files=$(apk info -L "$pkg" | grep "^${dir#/}/" || true)
	[ "$(echo "$files" | grep -c .)" = 1 ] || fail "$pkg: not one archive in $dir: $files"
	f=/$files
	case "$(basename "$f")" in
		DatasourceVariable-*|StaticListVariable-*|TimeSeriesChart-*|Markdown-*)
			fail "$pkg: $(basename "$f") is a perses builtin, not a plugin package" ;;
		[A-Z]*-[0-9]*.tar.gz) ;;
		*) fail "$pkg: $(basename "$f") is not NAME-VERSION.tar.gz" ;;
	esac
	tar -tzf "$f" | grep -qx 'package.json\|./package.json' || fail "$pkg: $f has no package.json"
	count=$((count + 1))
done
[ "$count" -gt 0 ] || fail "no perses-plugin-* package installed"
apk info -e perses >/dev/null || fail "perses, their dependency, is not installed"

echo "perses-plugins: ok ($count plugins)"
