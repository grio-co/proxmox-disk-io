#!/bin/bash
# Wires the panel into Proxmox VE, and unwires it again.
#
# Two stock files have to be touched:
#
#   /usr/share/perl5/PVE/API2/Disks.pm   registers the API subclass
#   /usr/share/pve-manager/index.html.tpl  loads the panel's JavaScript
#
# pvemanagerlib.js is deliberately NOT touched. The panel installs itself into
# the menus with a runtime Ext override, so a pve-manager upgrade can never
# leave a half-applied patch behind.
#
# `patch` is idempotent. Every edit carries the marker below, and each step
# checks for it before doing anything, so re-running on a node that is already
# wired up changes nothing. A pve-manager upgrade replaces both files with
# stock copies; the marker is then missing, and the next run puts the edit
# back. Re-run `patch` after every `apt upgrade` of pve-manager (the .deb does
# this itself through a dpkg trigger).
#
# Both installers use this, so there is one implementation of the edits rather
# than one per packaging format.

set -euo pipefail

# Where the PVE tree lives. Empty on a real node. The test suite points it at
# a scratch copy of the files so the edits can be exercised without a node.
ROOT="${PVE_DISK_IO_ROOT:-}"

PERL5_DIR="$ROOT/usr/share/perl5"
DISKS_PM="$PERL5_DIR/PVE/API2/Disks.pm"
INDEX_TPL="$ROOT/usr/share/pve-manager/index.html.tpl"
PANEL_JS="$ROOT/usr/share/pve-manager/js/pve-disk-io.js"
BACKUP_DIR="$ROOT/var/backups/pve-disk-io"

# Stamped into every edit. Its absence is how a reverted patch is detected.
MARKER="pve-disk-io-integrate"
export MARKER

usage() {
    echo "usage: $0 {patch|unpatch|status}" >&2
    exit 2
}

fail() {
    echo "$*" >&2
    exit 1
}

require_pve() {
    for f in "$DISKS_PM" "$INDEX_TPL"; do
        if [ ! -f "$f" ]; then
            fail "missing $f - is this a Proxmox VE node?"
        fi
    done
}

# What state each stock file is in:
#   applied   our edit is present and carries the marker
#   legacy    our edit is present but was made by an older integrate.sh that
#             left no marker
#   pristine  a stock file, either never patched or replaced by an upgrade
pm_state() {
    if grep -q "$MARKER" "$DISKS_PM"; then
        echo applied
    elif grep -q 'Disks::IO' "$DISKS_PM"; then
        echo legacy
    else
        echo pristine
    fi
}

tpl_state() {
    if grep -q "$MARKER" "$INDEX_TPL"; then
        echo applied
    elif grep -q 'pve-disk-io\.js' "$INDEX_TPL"; then
        echo legacy
    else
        echo pristine
    fi
}

# --- Disks.pm --------------------------------------------------------------

insert_pm() {
    perl -0777 -i -pe '
        s{(use PVE::API2::Disks::ZFS;\n)}{$1use PVE::API2::Disks::IO;\n};
        s{(__PACKAGE__->register_method\(\{\n    subclass => "PVE::API2::Disks::ZFS",\n    path => .zfs.,\n\}\);\n)}
         {$1\n# $ENV{MARKER}: added by pve-disk-io, re-run integrate.sh after a pve-manager upgrade\n__PACKAGE__->register_method({\n    subclass => "PVE::API2::Disks::IO",\n    path => "io",\n});\n};
    ' "$DISKS_PM"
}

# Reverses insert_pm. The marker comment is optional so that an edit made by
# an older version of this script is removed the same way.
strip_pm() {
    perl -0777 -i -pe '
        s{use PVE::API2::Disks::IO;\n}{};
        s{\n(?:# \Q$ENV{MARKER}\E[^\n]*\n)?__PACKAGE__->register_method\(\{\n    subclass => "PVE::API2::Disks::IO",\n    path => .io.,\n\}\);\n}{};
    ' "$DISKS_PM"
}

# --- index.html.tpl --------------------------------------------------------

insert_tpl() {
    perl -0777 -i -pe '
        s{(^\s*<script type="text/javascript" src="/pve2/js/pvemanagerlib\.js\?ver=\[% version %\]"></script>\n)}
         {$1    <script type="text/javascript" src="/pve2/js/pve-disk-io.js?ver=[% version %]"></script><!-- $ENV{MARKER} -->\n}m;
    ' "$INDEX_TPL"
}

strip_tpl() {
    perl -0777 -i -pe 's{^\s*<script[^\n]*pve-disk-io\.js[^\n]*\n}{}m' "$INDEX_TPL"
}

# Cache-bust on the panel's own content. The obvious thing is to copy what
# the stock tags do and write "?ver=[% version %]", but that is the
# pve-manager version: it does not change when only this package is
# redeployed, so browsers keep serving the panel they already have and
# every fix looks like it did nothing. An md5 of the file changes exactly
# when the file does, and re-stamping on every patch is what makes a
# redeploy between pve-manager upgrades actually reach the browser.
#
# The braces in ${1}/${2} are load-bearing: an md5 beginning with a digit
# would otherwise read as one long capture-group number ($1 followed by
# 00957... is group $100957, not group 1), which silently ate half the
# script tag and left the panel unable to load at all.
stamp_tpl() {
    [ -f "$PANEL_JS" ] || return 0
    local stamp
    stamp="$(md5sum "$PANEL_JS" | cut -d' ' -f1)"
    if grep -q "pve-disk-io\.js?ver=$stamp\"" "$INDEX_TPL"; then
        echo "index.html.tpl: script tag already stamped"
        return 0
    fi
    perl -0777 -i -pe \
        "s{(src=\"/pve2/js/pve-disk-io\\.js\\?ver=)[^\"]*(\")}{\${1}${stamp}\${2}}" \
        "$INDEX_TPL"
    grep -q "pve-disk-io\.js?ver=$stamp\"" "$INDEX_TPL" || fail "failed to stamp the script tag"
    echo "index.html.tpl: stamped script tag with $stamp"
}

# --- commands --------------------------------------------------------------

do_patch() {
    require_pve
    mkdir -p "$BACKUP_DIR"

    case "$(pm_state)" in
        applied)
            echo "Disks.pm: API subclass already registered"
            ;;
        legacy)
            # Patched by an older integrate.sh that left no marker. Take the
            # edit out and put it back in the current form, so the next run
            # can tell it from a stock file.
            strip_pm
            insert_pm
            echo "Disks.pm: re-registered API subclass (added marker)"
            ;;
        pristine)
            # A stock file: first install, or pve-manager has just replaced
            # it. Either way this is the copy to restore on unpatch, so the
            # backup is refreshed. Keeping an older one would downgrade
            # Disks.pm on uninstall after an upgrade.
            cp -a "$DISKS_PM" "$BACKUP_DIR/Disks.pm.orig"
            insert_pm
            echo "Disks.pm: registered API subclass"
            ;;
    esac
    if ! grep -q "$MARKER" "$DISKS_PM" || ! grep -q 'use PVE::API2::Disks::IO;' "$DISKS_PM"; then
        fail "failed to register the API subclass"
    fi

    case "$(tpl_state)" in
        applied)
            echo "index.html.tpl: panel script already loaded"
            ;;
        legacy)
            strip_tpl
            insert_tpl
            echo "index.html.tpl: re-added panel script (added marker)"
            ;;
        pristine)
            cp -a "$INDEX_TPL" "$BACKUP_DIR/index.html.tpl.orig"
            insert_tpl
            echo "index.html.tpl: added panel script"
            ;;
    esac
    if ! grep -q "$MARKER" "$INDEX_TPL" || ! grep -q 'pve-disk-io\.js' "$INDEX_TPL"; then
        fail "failed to add the script tag"
    fi

    stamp_tpl

    # Never restart the API into code that does not compile.
    perl -I"$PERL5_DIR" -c "$PERL5_DIR/PVE/DiskIO.pm"
    perl -I"$PERL5_DIR" -c "$PERL5_DIR/PVE/API2/Disks/IO.pm"
    perl -I"$PERL5_DIR" -c "$DISKS_PM"
}

do_unpatch() {
    if [ -f "$BACKUP_DIR/index.html.tpl.orig" ]; then
        cp -a "$BACKUP_DIR/index.html.tpl.orig" "$INDEX_TPL"
    elif [ -f "$INDEX_TPL" ]; then
        strip_tpl
    fi

    if [ -f "$BACKUP_DIR/Disks.pm.orig" ]; then
        cp -a "$BACKUP_DIR/Disks.pm.orig" "$DISKS_PM"
    elif [ -f "$DISKS_PM" ]; then
        strip_pm
    fi

    [ -f "$DISKS_PM" ] && perl -I"$PERL5_DIR" -c "$DISKS_PM"
}

do_status() {
    local registered="no" loaded="no"
    if [ -f "$DISKS_PM" ]; then
        case "$(pm_state)" in
            applied) registered="yes" ;;
            legacy) registered="yes (no marker; run patch to refresh)" ;;
        esac
    fi
    if [ -f "$INDEX_TPL" ]; then
        case "$(tpl_state)" in
            applied) loaded="yes" ;;
            legacy) loaded="yes (no marker; run patch to refresh)" ;;
        esac
    fi
    echo "API subclass registered: $registered"
    echo "panel script loaded:     $loaded"
}

case "${1:-}" in
    patch) do_patch ;;
    unpatch) do_unpatch ;;
    status) do_status ;;
    *) usage ;;
esac
