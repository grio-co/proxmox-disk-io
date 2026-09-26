#!/usr/bin/perl
# disk_key() and attribute_io(): the two pure pieces of the history collector.
# attribute_io() is the Perl twin of distributePoolIO() in pve-disk-io.js, so
# these cases double as a description of what the panel does.

use strict;
use warnings;

use FindBin qw($Bin);
use lib "$Bin/../lib";

use Test::More;

use PVE::DiskIO;

sub is_approx {
    my ($got, $want, $name) = @_;
    $got //= 'undef';
    ok(abs($got - $want) < 1e-6, "$name ($got ~ $want)");
}

# --- disk_key -------------------------------------------------------------

{
    my $disk = { dev => 'sda', serial => 'WD-WCC7K1AB2CD3', wwn => '0x50014ee2b0c1d2e3' };
    is(PVE::DiskIO::disk_key($disk, {}), 'WD-WCC7K1AB2CD3', 'serial is the preferred key');

    is(PVE::DiskIO::disk_key({ dev => 'sdb', serial => 'S/N 12 34', wwn => '' }, {}),
        'S_N_12_34', 'anything outside [A-Za-z0-9_.-] is replaced');

    is(PVE::DiskIO::disk_key($disk, { 'WD-WCC7K1AB2CD3' => 1 }), '0x50014ee2b0c1d2e3',
        'a duplicated serial falls back to the WWN');

    is(PVE::DiskIO::disk_key($disk, { 'WD-WCC7K1AB2CD3' => 1, '0x50014ee2b0c1d2e3' => 1 }),
        'dev-sda', 'with both taken the kernel name is the last resort');

    is(PVE::DiskIO::disk_key({ dev => 'sdc', serial => '', wwn => '' }, {}), 'dev-sdc',
        'a blank serial and WWN fall through to the kernel name');

    is(PVE::DiskIO::disk_key({ dev => 'sdd' }, undef), 'dev-sdd', 'no taken set is fine');
}

# --- attribute_io: direct I/O only ----------------------------------------

{
    my $prev = {
        time => 1000,
        guests => [
            { id => 'lxc:100', devices => { '8:0' => { rbytes => 0, wbytes => 0 } } },
            { id => 'qemu:200', devices => { '8:0' => { rbytes => 500, wbytes => 500 } } },
        ],
    };
    my $cur = {
        time => 1060,
        guests => [
            { id => 'lxc:100', devices => { '8:0' => { rbytes => 6000, wbytes => 12000 } } },
            { id => 'qemu:200', devices => { '8:0' => { rbytes => 500, wbytes => 500 } } },
            { id => 'lxc:300', devices => { '8:0' => { rbytes => 9999, wbytes => 9999 } } },
        ],
    };

    my $out = PVE::DiskIO::attribute_io($prev, $cur);
    is_deeply([ sort keys %$out ], ['lxc:100'], 'idle and newly seen guests are left out');
    is_approx($out->{'lxc:100'}->{'8:0'}->{read}, 100, 'read rate over the interval');
    is_approx($out->{'lxc:100'}->{'8:0'}->{write}, 200, 'write rate over the interval');
    ok(!$out->{'lxc:100'}->{'8:0'}->{pool}, 'direct I/O is not flagged as via pool');

    is_deeply(PVE::DiskIO::attribute_io($cur, $prev), {}, 'a non-positive interval yields nothing');
    is_deeply(PVE::DiskIO::attribute_io({ time => 1, guests => [] }, { time => 61, guests => [] }), {},
        'no guests yields nothing');
}

# --- attribute_io: a FUSE pool shared out between its callers -------------

{
    # The mergerfs daemon wrote 60000 bytes to sdb over 60s. Two containers
    # had files open on the pool; one of them (lxc:200) as two processes, which
    # must be aggregated by owner. lxc:300 has half its descriptors on another
    # branch, so only half of its syscall rate counts against sdb. A host unit
    # wrote too, but has nothing open on sdb, so it takes none of it.
    my $prev = {
        time => 1000,
        guests => [
            { id => 'fuse:/mnt/pool', pool => 1, devices => { '8:16' => { rbytes => 0, wbytes => 0 } } },
        ],
        fuse => [
            { type => 'lxc', vmid => 200, rchar => 0, wchar => 0, weights => { '8:16' => 1 } },
            { type => 'lxc', vmid => 200, rchar => 0, wchar => 0, weights => { '8:16' => 1 } },
            { type => 'lxc', vmid => 300, rchar => 0, wchar => 0, weights => { '8:16' => 1, '8:0' => 1 } },
            { type => 'host', unit => 'media-sync.service', rchar => 0, wchar => 0, weights => { '8:32' => 1 } },
        ],
    };
    my $cur = {
        time => 1060,
        guests => [
            { id => 'fuse:/mnt/pool', pool => 1, devices => { '8:16' => { rbytes => 0, wbytes => 60000 } } },
        ],
        fuse => [
            { type => 'lxc', vmid => 200, rchar => 0, wchar => 10000, weights => { '8:16' => 1 } },
            { type => 'lxc', vmid => 200, rchar => 0, wchar => 20000, weights => { '8:16' => 1 } },
            { type => 'lxc', vmid => 300, rchar => 0, wchar => 10000, weights => { '8:16' => 1, '8:0' => 1 } },
            { type => 'host', unit => 'media-sync.service', rchar => 0, wchar => 60000, weights => { '8:32' => 1 } },
        ],
    };

    my $out = PVE::DiskIO::attribute_io($prev, $cur);

    is_deeply([ sort keys %$out ], [ 'lxc:200', 'lxc:300' ],
        'the daemon is not a consumer and the host unit without a descriptor on sdb gets nothing');

    my $pool_write = 60000 / 60;
    my $w200 = 30000 / 60 * 1;         # both pids, all weight on sdb
    my $w300 = 10000 / 60 * 0.5;       # half its descriptors are on sdb
    my $share200 = $pool_write * $w200 / ($w200 + $w300);
    my $share300 = $pool_write * $w300 / ($w200 + $w300);

    is_approx($out->{'lxc:200'}->{'8:16'}->{write}, $share200, 'lxc:200 takes its weighted share');
    is_approx($out->{'lxc:300'}->{'8:16'}->{write}, $share300, 'lxc:300 takes its weighted share');
    is_approx(
        $out->{'lxc:200'}->{'8:16'}->{write} + $out->{'lxc:300'}->{'8:16'}->{write},
        $pool_write, 'the shares add up to what the disk really did',
    );
    is_approx($out->{'lxc:200'}->{'8:16'}->{read}, 0, 'no pool reads means no read share');
    is($out->{'lxc:200'}->{'8:16'}->{pool}, 1, 'apportioned rows are flagged as via pool');
    is($out->{'lxc:300'}->{'8:16'}->{pool}, 1, 'apportioned rows are flagged as via pool');
}

# --- attribute_io: writeback with no descriptor on the disk ---------------

{
    # Nobody has a file open on sdb any more (the writes were to sdc), but the
    # pool is still flushing to sdb. Rather than credit nobody, split it across
    # every active caller.
    my $prev = {
        time => 1000,
        guests => [
            { id => 'fuse:/mnt/pool', pool => 1, devices => { '8:16' => { rbytes => 0, wbytes => 0 } } },
        ],
        fuse => [
            { type => 'lxc', vmid => 200, rchar => 0, wchar => 0, weights => { '8:32' => 1 } },
            { type => 'host', unit => 'media-sync.service', rchar => 0, wchar => 0, weights => { '8:32' => 1 } },
        ],
    };
    my $cur = {
        time => 1060,
        guests => [
            { id => 'fuse:/mnt/pool', pool => 1, devices => { '8:16' => { rbytes => 0, wbytes => 6000 } } },
        ],
        fuse => [
            { type => 'lxc', vmid => 200, rchar => 0, wchar => 18000, weights => { '8:32' => 1 } },
            { type => 'host', unit => 'media-sync.service', rchar => 0, wchar => 6000, weights => { '8:32' => 1 } },
        ],
    };

    my $out = PVE::DiskIO::attribute_io($prev, $cur);
    is_deeply([ sort keys %$out ], [ 'host:media-sync.service', 'lxc:200' ],
        'with no descriptor on the disk every active caller shares the writeback');
    is_approx($out->{'lxc:200'}->{'8:16'}->{write}, 75, 'lxc:200 takes 3/4 of the writeback');
    is_approx($out->{'host:media-sync.service'}->{'8:16'}->{write}, 25, 'the host unit takes 1/4');
}

# --- attribute_io: a pool with no active caller at all --------------------

{
    my $prev = {
        time => 1000,
        guests => [
            { id => 'fuse:/mnt/pool', pool => 1, devices => { '8:16' => { rbytes => 0, wbytes => 0 } } },
        ],
        fuse => [],
    };
    my $cur = {
        time => 1060,
        guests => [
            { id => 'fuse:/mnt/pool', pool => 1, devices => { '8:16' => { rbytes => 0, wbytes => 6000 } } },
        ],
        fuse => [],
    };
    is_deeply(PVE::DiskIO::attribute_io($prev, $cur), {},
        'pool bytes with no caller are held back rather than invented');
}

done_testing();
