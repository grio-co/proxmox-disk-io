#!/usr/bin/perl
# scripts/integrate.sh, run against a scratch copy of the two PVE files it
# edits. Checks that patch applies cleanly, that a second run is a no-op,
# that a marker-less edit from an older version is upgraded in place, that a
# pve-manager upgrade (stock files put back) is detected and re-applied, and
# that unpatch restores the stock files byte for byte.

use strict;
use warnings;

use FindBin qw($Bin);
use lib "$Bin/../lib";

use Test::More;
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use Digest::MD5 qw(md5_hex);

use PVE::DiskIO;

my $repo = "$Bin/..";
my $script = "$repo/scripts/integrate.sh";
my $root = tempdir(CLEANUP => 1);

my $perl5 = "$root/usr/share/perl5";
my $disks_pm = "$perl5/PVE/API2/Disks.pm";
my $index_tpl = "$root/usr/share/pve-manager/index.html.tpl";
my $panel_js = "$root/usr/share/pve-manager/js/pve-disk-io.js";
my $backup = "$root/var/backups/pve-disk-io";
my $marker = 'pve-disk-io-integrate';

sub slurp { my $d = PVE::DiskIO::slurp($_[0]); die "cannot read $_[0]\n" if !defined $d; return $d }
sub spew { my ($p, $d) = @_; open(my $fh, '>', $p) or die "cannot write $p: $!\n"; print {$fh} $d; close($fh) }
sub count { my ($text, $re) = @_; my @m = $text =~ /$re/g; return scalar @m }

# --- a fake node -------------------------------------------------------------

make_path("$perl5/PVE/API2/Disks", "$root/usr/share/pve-manager/js");

my $stock_pm = slurp("$Bin/fixtures/pve/Disks.pm");
my $stock_tpl = slurp("$Bin/fixtures/pve/index.html.tpl");
spew($disks_pm, $stock_pm);
spew($index_tpl, $stock_tpl);

copy("$repo/perl/DiskIO.pm", "$perl5/PVE/DiskIO.pm") or die "copy: $!";
copy("$repo/perl/IO.pm", "$perl5/PVE/API2/Disks/IO.pm") or die "copy: $!";
copy("$repo/js/pve-disk-io.js", $panel_js) or die "copy: $!";

# Just enough of the PVE modules Disks.pm and IO.pm `use` for perl -c, which
# is the compile gate integrate.sh runs before it lets the API restart.
for my $mod (qw(RESTHandler RPCEnvironment SafeSyslog Tools
    API2::Disks::Directory API2::Disks::LVM API2::Disks::LVMThin API2::Disks::ZFS)) {
    (my $path = "$perl5/PVE/$mod.pm") =~ s{::}{/}g;
    make_path($path =~ s{/[^/]+$}{}r);
    spew($path, "package PVE::$mod;\nuse strict;\nuse warnings;\nsub register_method { }\n1;\n");
}
spew("$perl5/PVE/JSONSchema.pm", <<'STUB');
package PVE::JSONSchema;
use strict;
use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(get_standard_option);
sub get_standard_option { return {} }
1;
STUB

my $stamp = md5_hex(slurp($panel_js));

sub run {
    my (@args) = @_;
    local $ENV{PVE_DISK_IO_ROOT} = $root;
    my $out = qx{bash "$script" @args 2>&1};
    return ($? >> 8, $out);
}

sub file_sums { return map { md5_hex(slurp($_)) } ($disks_pm, $index_tpl) }

sub check_applied {
    my ($label) = @_;
    my $pm = slurp($disks_pm);
    my $tpl = slurp($index_tpl);

    is(count($pm, qr/^use PVE::API2::Disks::IO;$/m), 1, "$label: one use line");
    is(count($pm, qr/subclass => "PVE::API2::Disks::IO"/), 1, "$label: one register_method block");
    is(count($pm, qr/^# \Q$marker\E/m), 1, "$label: one marker comment in Disks.pm");
    like($pm, qr/use PVE::API2::Disks::ZFS;\nuse PVE::API2::Disks::IO;\n/, "$label: use line follows the ZFS one");
    like($pm, qr/path => 'zfs',\n\}\);\n\n# \Q$marker\E[^\n]*\n__PACKAGE__->register_method\(\{\n    subclass => "PVE::API2::Disks::IO",\n    path => "io",\n\}\);\n/,
        "$label: register block follows the ZFS one and carries the marker");

    is(count($tpl, qr/pve-disk-io\.js/), 1, "$label: one script tag");
    is(count($tpl, qr/<!-- \Q$marker\E -->/), 1, "$label: one marker in index.html.tpl");
    like($tpl, qr{pvemanagerlib\.js\?ver=\[% version %\]"></script>\n    <script type="text/javascript" src="/pve2/js/pve-disk-io\.js\?ver=\Q$stamp\E"></script><!-- \Q$marker\E -->\n},
        "$label: script tag follows pvemanagerlib.js and is stamped with the panel's md5");
}

# --- status before anything ----------------------------------------------------

{
    my ($rc, $out) = run('status');
    is($rc, 0, 'status exits 0 on a stock node');
    like($out, qr/API subclass registered: no\n/, 'status: not registered');
    like($out, qr/panel script loaded:     no\n/, 'status: not loaded');

    ($rc, $out) = run();
    is($rc, 2, 'no command is a usage error');
}

# --- first patch ---------------------------------------------------------------

{
    my ($rc, $out) = run('patch');
    is($rc, 0, 'patch succeeds on a stock node') or diag($out);
    like($out, qr/Disks\.pm: registered API subclass/, 'patch: reports the registration');
    like($out, qr/index\.html\.tpl: added panel script/, 'patch: reports the script tag');
    like($out, qr/stamped script tag with \Q$stamp\E/, 'patch: reports the stamp');
    like($out, qr/Disks\.pm syntax OK/, 'patch: compile gate ran on Disks.pm');
    like($out, qr{API2/Disks/IO\.pm syntax OK}, 'patch: compile gate ran on IO.pm');
    check_applied('first patch');

    is(slurp("$backup/Disks.pm.orig"), $stock_pm, 'backup of Disks.pm is the stock file');
    is(slurp("$backup/index.html.tpl.orig"), $stock_tpl, 'backup of index.html.tpl is the stock file');

    ($rc, $out) = run('status');
    like($out, qr/API subclass registered: yes\n/, 'status: registered');
    like($out, qr/panel script loaded:     yes\n/, 'status: loaded');
}

# --- second patch is a no-op ---------------------------------------------------

{
    my @before = file_sums();
    my ($rc, $out) = run('patch');
    is($rc, 0, 're-running patch succeeds') or diag($out);
    like($out, qr/Disks\.pm: API subclass already registered/, 're-run: Disks.pm left alone');
    like($out, qr/index\.html\.tpl: panel script already loaded/, 're-run: index.html.tpl left alone');
    like($out, qr/script tag already stamped/, 're-run: stamp left alone');
    is_deeply([file_sums()], \@before, 're-run: neither file changed');
    check_applied('second patch');
}

# --- a redeployed panel only re-stamps ----------------------------------------

{
    spew($panel_js, slurp($panel_js) . "\n// redeployed\n");
    my $new_stamp = md5_hex(slurp($panel_js));
    isnt($new_stamp, $stamp, 'the panel changed');

    my ($rc, $out) = run('patch');
    is($rc, 0, 'patch after a panel redeploy succeeds') or diag($out);
    like($out, qr/already registered/, 'redeploy: Disks.pm left alone');
    like($out, qr/already loaded/, 'redeploy: script tag left alone');
    like($out, qr/stamped script tag with \Q$new_stamp\E/, 'redeploy: script tag re-stamped');
    is(count(slurp($index_tpl), qr/pve-disk-io\.js\?ver=\Q$new_stamp\E"/), 1, 'redeploy: new stamp in place');
    $stamp = $new_stamp;
}

# --- an edit from an older integrate.sh (no marker) ---------------------------

{
    my $pm = slurp($disks_pm);
    $pm =~ s/^# \Q$marker\E[^\n]*\n//m or die 'fixture: no marker to strip';
    spew($disks_pm, $pm);
    my $tpl = slurp($index_tpl);
    $tpl =~ s/<!-- \Q$marker\E -->// or die 'fixture: no marker to strip';
    spew($index_tpl, $tpl);

    my ($rc, $out) = run('status');
    like($out, qr/registered: yes \(no marker/, 'status: legacy edit in Disks.pm is reported');
    like($out, qr/loaded:     yes \(no marker/, 'status: legacy edit in index.html.tpl is reported');

    my @backups = (slurp("$backup/Disks.pm.orig"), slurp("$backup/index.html.tpl.orig"));
    ($rc, $out) = run('patch');
    is($rc, 0, 'patch over a legacy edit succeeds') or diag($out);
    like($out, qr/Disks\.pm: re-registered API subclass \(added marker\)/, 'legacy: Disks.pm upgraded in place');
    like($out, qr/index\.html\.tpl: re-added panel script \(added marker\)/, 'legacy: index.html.tpl upgraded in place');
    check_applied('legacy upgrade');
    is_deeply([slurp("$backup/Disks.pm.orig"), slurp("$backup/index.html.tpl.orig")], \@backups,
        'legacy: backups are not touched, the files on disk were not stock');
}

# --- a pve-manager upgrade puts stock files back -------------------------------

my $new_stock_pm = $stock_pm =~ s/^(use PVE::API2::Disks::ZFS;)$/$1\n# shipped by a newer pve-manager/mr;
my $new_stock_tpl = $stock_tpl =~ s{(pvemanagerlib\.js\?ver=\[% version %\]"></script>\n)}{$1    <!-- shipped by a newer pve-manager -->\n}r;
isnt($new_stock_pm, $stock_pm, 'upgrade fixture: Disks.pm differs from the old stock file');
isnt($new_stock_tpl, $stock_tpl, 'upgrade fixture: index.html.tpl differs from the old stock file');

{
    spew($disks_pm, $new_stock_pm);
    spew($index_tpl, $new_stock_tpl);

    my ($rc, $out) = run('status');
    like($out, qr/registered: no\n/, 'status after upgrade: not registered');
    like($out, qr/loaded:     no\n/, 'status after upgrade: not loaded');

    ($rc, $out) = run('patch');
    is($rc, 0, 'patch after an upgrade succeeds') or diag($out);
    like($out, qr/Disks\.pm: registered API subclass/, 'upgrade: Disks.pm re-applied');
    like($out, qr/index\.html\.tpl: added panel script/, 'upgrade: index.html.tpl re-applied');
    check_applied('after upgrade');
    like(slurp($disks_pm), qr/shipped by a newer pve-manager/, 'upgrade: the new stock content is kept');

    is(slurp("$backup/Disks.pm.orig"), $new_stock_pm, 'upgrade: backup refreshed to the new stock Disks.pm');
    is(slurp("$backup/index.html.tpl.orig"), $new_stock_tpl, 'upgrade: backup refreshed to the new stock index.html.tpl');
}

# --- unpatch restores the stock files ----------------------------------------

{
    my ($rc, $out) = run('unpatch');
    is($rc, 0, 'unpatch succeeds') or diag($out);
    is(slurp($disks_pm), $new_stock_pm, 'unpatch: Disks.pm is the current stock file, byte for byte');
    is(slurp($index_tpl), $new_stock_tpl, 'unpatch: index.html.tpl is the current stock file, byte for byte');

    ($rc, $out) = run('status');
    like($out, qr/registered: no\n/, 'status after unpatch: not registered');
    like($out, qr/loaded:     no\n/, 'status after unpatch: not loaded');
}

# --- unpatch without backups falls back to editing -----------------------------

{
    my ($rc, $out) = run('patch');
    is($rc, 0, 'patch again') or diag($out);
    unlink("$backup/Disks.pm.orig", "$backup/index.html.tpl.orig");

    ($rc, $out) = run('unpatch');
    is($rc, 0, 'unpatch without backups succeeds') or diag($out);
    is(slurp($disks_pm), $new_stock_pm, 'unpatch without backups: Disks.pm edited back to stock');
    is(slurp($index_tpl), $new_stock_tpl, 'unpatch without backups: index.html.tpl edited back to stock');

    # And the same for a marker-less legacy edit.
    ($rc, $out) = run('patch');
    my $pm = slurp($disks_pm);
    $pm =~ s/^# \Q$marker\E[^\n]*\n//m;
    spew($disks_pm, $pm);
    unlink("$backup/Disks.pm.orig", "$backup/index.html.tpl.orig");
    ($rc, $out) = run('unpatch');
    is($rc, 0, 'unpatch of a legacy edit without backups succeeds') or diag($out);
    is(slurp($disks_pm), $new_stock_pm, 'unpatch without backups: legacy Disks.pm edited back to stock');
}

# --- not a PVE node ------------------------------------------------------------

{
    unlink($index_tpl);
    my ($rc, $out) = run('patch');
    is($rc, 1, 'patch refuses when a stock file is missing');
    like($out, qr/missing .*index\.html\.tpl - is this a Proxmox VE node/, 'patch: says which file');
}

done_testing();
