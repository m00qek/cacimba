# The OpenWrt feed

An OpenWrt 25.12 (apk) package feed. The packages are listed in the
[top-level README](../README.md#packages); each one's directory here has a
README with its configuration.

## Adding the feed

```sh
wget -O /etc/apk/keys/cacimba.pem \
  https://m00qek.github.io/cacimba/openwrt/25.12/feed.pub.pem
. /etc/openwrt_release
echo "https://m00qek.github.io/cacimba/openwrt/25.12/$DISTRIB_ARCH/packages.adb" \
  >> /etc/apk/repositories.d/customfeeds.list
apk update
apk add vmagent
```

The packages and indexes are signed; the key above is the one in
[`apk.pub`](../apk.pub). To build it into an image, put it in the image's
`/etc/apk/keys/` (ImageBuilder `FILES=`).

## Upgrading and rolling back

Upgrading a package restarts its service if it is running, so the
version installed is the version running.

The feed keeps the three newest versions of each package, so the two before
the current one can be installed by their URLs to roll back (perses, at
~26MB a version, keeps two). The index lists the newest only.

## How the feed is built

[`feed.json`](../feed.json) lists the OpenWrt releases, their architectures,
and each package with how it is built:

- `"build": "prebuilt"`: an upstream binary, built for each of the package's
  `"arches"`. The Makefile picks the upstream download for the SDK's CPU.
- `"build": "noarch"`: nothing architecture-specific, built once.
- `"follows": "<package>"`: its versions are the ones that package, a
  prebuilt one, uses (perses-plugins follows perses), so it is bumped with
  it; see below.

[`.github/workflows/feed.yml`](../.github/workflows/feed.yml) builds every
changed package in the OpenWrt SDK
([`scripts/build.sh`](../scripts/build.sh)), installs the x86_64, noarch and
aarch64_generic builds in an OpenWrt rootfs container and runs the
package's `test.sh` ([`scripts/test.sh`](../scripts/test.sh)), the
aarch64_generic ones on an arm64 runner (an architecture's `"test-on"` in
`feed.json`). aarch64_cortex-a53, which has no rootfs image, is tested as
aarch64_generic (`"tested-as"`): the test job checks the two builds install
the same files ([`scripts/same.sh`](../scripts/same.sh)). On `main`, it
signs, files and indexes them on the `gh-pages` branch
([`scripts/publish.sh`](../scripts/publish.sh)). `gh-pages` is a single
commit, replaced on every publish, so old binaries do not pile up in its
history. A change to Markdown files alone builds nothing; one to the top
README.md still runs the plan, which checks its packages table.

To build and test a package locally, with docker:

```sh
sh scripts/build.sh 25.12 openwrt/sdk:x86-64-25.12.6 x86_64 out vmagent
sh scripts/test.sh openwrt/rootfs:x86_64-25.12.6 out vmagent
```

A local build is optional: a pull request makes CI build and test the
package for every architecture, and nothing is published until it is merged.

### When a local build fails

The containers download OpenWrt's feeds and packages, so they need to reach
`git.openwrt.org`, `downloads.openwrt.org` and GitHub.

- **A `::warning::` that a download step failed, then success.** Nothing to
  do. A container asks the network's DNS servers directly, without the
  retries and fallback servers the machine's own resolver adds, so where
  those servers drop queries, as some providers' do, its lookups fail now
  and then. Docker also gives a container the DNS servers the machine
  has when it starts, so a Wi-Fi reconnect that brings new ones breaks a
  container already running. The scripts retry that step in a fresh
  container, up to 3 times. They retry updating the
  feeds (build.sh) and `apk update` / `apk add` (test.sh); the download of
  the package's own release, inside `make`, is not retried, since `make`
  failing is usually a real build error: if that download fails, run the
  command again.
- **`updating the feeds failed 3 times`, or `apk update` / `apk add failed 3
  times`.** Check the machine is online, and run the command again. If it
  fails the same way again, it is likely the package, not the network: `apk
  add` also fails for a dependency no feed provides, or a package that does
  not install, and `apk update` for a feed with no index for that release or
  architecture. The error above the warnings names it.
- **`Failed to send request: Operation not permitted`**, from `apk`. Despite
  the wording, usually a DNS lookup that failed, often because the network's
  DNS servers are unreliable. In order:
  1. Run the command again; the scripts already retry each step 3 times.
  2. Open the pull request and let CI build and test it.
  3. On this machine, give Docker a reliable resolver for its containers, in
     `/etc/docker/daemon.json`: `{"dns": ["9.9.9.9", "1.1.1.1"]}`, then
     `sudo systemctl restart docker`. That applies to every container on the
     machine, and replaces the network's own DNS servers for them.

## Noticing upstream releases

[`.github/workflows/upstream.yml`](../.github/workflows/upstream.yml) runs
every Thursday at 19:00 (São Paulo), by hand from the Actions tab, and on a
push to `main` that changes a package's Makefile. For each `prebuilt`
package it reads the latest release of the GitHub repository its
`PKG_SOURCE_URL` downloads from, and keeps one issue, labelled `upstream`,
per package that upstream is ahead of: opened when a release appears,
updated when another follows, closed once the package is bumped. The issue
links the release notes, the changes and the checksums, and lists the steps
of the bump. A package that `follows` another is bumped with it, as that
package's issue says.

The same check, run by hand, without changing any issue (it needs `gh`
logged in, and `jq`):

```sh
sh scripts/upstream.sh --dry-run
```

A failed lookup, such as an upstream tag of an unexpected form, marks the
run failed, and GitHub emails the owner. GitHub also disables a scheduled
workflow after 60 days without activity in the repository, such as a
commit, emailing a warning first: to start it again, enable it in the
Actions tab.

## Adding a package

Every package is configured through UCI, `/etc/config/<name>`: its init
script turns the options into the program's flags, environment or own
configuration file at start, so there is one place to configure it, and
tools that manage UCI manage it too.

1. `openwrt/<name>/Makefile`: `PKG_SOURCE_URL` and `PKG_HASH` per CPU,
   copied from upstream's checksums, the install rules, and the `postinst`
   that restarts the service on upgrade.
2. `openwrt/<name>/files/`: its procd init script (validated options, its
   own user, a ujail) and its UCI defaults, listed in `conffiles`.
3. What a sysupgrade keeps. A shipped default a user edits, such as the UCI
   file, is in `conffiles`, which also stops an upgrade overwriting the
   edits. A directory for the user's own files, such as secrets or a CA, is
   kept by a line naming it in `/lib/upgrade/keep.d/<name>`, installed by
   the package: `conffiles` keeps only the files it lists.
   `scripts/test.sh` refuses a package with an `/etc/<dir>` that no keep.d
   line it ships names, as `/etc/<dir>/` or `/etc/`; OpenWrt's shared
   `config`, `init.d`, `uci-defaults` and `hotplug.d` are left out.
4. `openwrt/<name>/test.sh`: what can be checked without procd.
5. `openwrt/<name>/README.md`: what it is, its options with their defaults,
   where it keeps its data, and what its jail sees.
6. An entry in `feed.json`, and a row in the
   [packages table](../README.md#packages).

The publish signs with the repository secret `APK_FEED_SIGNING_KEY`, the
private half of `apk.pub`, an EC P-256 key:

```sh
openssl ecparam -name prime256v1 -genkey -noout -out apk.key
openssl ec -in apk.key -pubout -out apk.pub     # committed
gh secret set APK_FEED_SIGNING_KEY < apk.key && shred -u apk.key
```
