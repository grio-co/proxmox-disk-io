# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
Releases are cut by pushing a `v*` tag; the tag must match the `Version:` in
`packaging/debian/control`.

## [Unreleased]

<!-- PLACEHOLDER(greg): pick the next version (the SMART work below is a feature release, so 1.1.0?), bump packaging/debian/control to match, and move these entries under a dated heading before tagging -->

### Added

- Per-drive SMART health in the disk grids, refreshed by a `pve-disk-io-smart`
  timer so `smartctl` never runs inside an API request and cannot keep idle
  drives awake.
- Live drive temperature in the Health column, from a separate one-minute
  `pve-disk-io-temp` timer using the SCT temperature log (hwmon for NVMe), so
  a drive that has started cooking shows as such straight away.
- A SMART detail window with identity, power-on hours, the filesystems a drive
  carries, and which attributes are failing now as opposed to in the past,
  plus self-tests, a read-only surface scan, a full report, and the two write
  actions (sector rewrite, destructive test), gated on the disk being
  unmounted, `Sys.Modify`, and typing the drive's serial.
- `/etc/smart-exclude`, a list of drives to skip when polling SMART, for a
  failing drive that makes every `smartctl` call block.
- Unit tests (`prove -l t/`) for the `/proc/diskstats`, `smartctl -j`, SCT
  temperature, udev and `smart-exclude` parsers, `disk_key()` and
  `attribute_io()`, against recorded fixtures, and an integration test for
  `scripts/integrate.sh`.
- CI running the tests, `perlcritic` and `shellcheck`.
- This changelog, and a release workflow that builds the tarball and `.deb`
  with checksums when a `v*` tag is pushed.
- A draft submission for the Proxmox VE Helper-Scripts collection and a
  forum.proxmox.com announcement draft, under `contrib/`.

### Changed

- `scripts/integrate.sh patch` is idempotent: each edit carries a marker, a
  step whose marker is present is skipped, and a marker removed by a
  `pve-manager` upgrade is detected and the edit re-applied. An edit made by
  an older version of the script is upgraded in place. `status` reports a
  marker-less edit.
- The SMART cache carries the drive's model and serial, so nothing else has to
  shell out to identify a drive.
- Screenshots are anonymised, and three that were blank are replaced.

### Fixed

- A SMART attribute is reported as failing only when `when_failed` is `now`.
  `past` comes from the sticky WORST column and never clears, so treating it
  as a current fault marked every drive that had ever run hot as failing
  forever.
- The pristine backup of the two edited PVE files is refreshed whenever a
  stock file is found, so an uninstall after a `pve-manager` upgrade restores
  the current stock file rather than the one from before the upgrade.
- The panel script is cache-busted on its own content again, so a redeploy
  between `pve-manager` upgrades reaches the browser.
- Summary graphs are drawn the same size as the stock ones and fold into PVE's
  column grid when added late.
- Graphs no longer dive to zero at their right-hand edge.

## [1.0.0] - 2026-09-09

First public release.

### Added

- **Node → Disks → I/O Activity**: live throughput, IOPS, utilisation, average
  latency and queue depth per physical disk, with the consumers driving it
  underneath. Selecting a disk rescopes the consumer list to it.
- Per-container I/O from cgroup v2 `io.stat`, per-VM I/O from QMP
  `query-blockstats`, each drive mapped to its physical disks through the
  storage layer and `/sys/dev/block/*/slaves`.
- Host processes (systemd units) as consumers alongside guests.
- Attribution through FUSE pools such as mergerfs: the daemon is treated as a
  passthrough and its per-disk bytes are handed to the callers holding files
  open on the pool, found by `st_dev` and the `user.mergerfs.basepath` xattr,
  aggregated by owner rather than pid. Apportioned rows are tagged
  **VIA POOL**. Writeback with no live caller falls back to every active
  caller, and pool IOPS are shared out as well as bytes.
- Recorded per-disk history (`DERIVE` counters in RRDs keyed on the drive
  serial, matching PVE's own step and retention) on the node Summary, driven by
  the stock Hour/Day/Week/Month/Year selector.
- Per-consumer history on the node Summary, ranked by what each consumer did
  within the window on screen, with host units included.
- A Disk I/O page and a per-disk Summary graph for every LXC and VM.
- A once-a-minute collector (`pve-disk-io-collector`) on a systemd timer, at
  `Nice=10` and idle I/O priority.
- Guest metadata cached for 30s, cutting the endpoint from ~120ms to ~32ms on
  a node with 49 guests.
- Debian packaging with a dpkg trigger that re-applies the integration when
  `pve-manager` is upgraded, a shell installer for source checkouts, and a
  shared `integrate.sh` that makes and reverses the two edits to stock PVE
  files. `pvemanagerlib.js` is never patched.
- A browser harness for testing the UI offline against the real ExtJS and
  `pvemanagerlib.js`.

[Unreleased]: https://github.com/grioghar/proxmox-disk-io/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/grioghar/proxmox-disk-io/releases/tag/v1.0.0
