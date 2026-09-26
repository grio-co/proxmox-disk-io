#!/usr/bin/perl
# parse_diskstats(): the /proc/diskstats reader behind the live panel and the
# history collector.

use strict;
use warnings;

use FindBin qw($Bin);
use lib "$Bin/../lib";

use Test::More;

use PVE::DiskIO;

my $text = PVE::DiskIO::slurp("$Bin/fixtures/diskstats.txt");
ok(defined $text, 'fixture diskstats.txt is readable');

my $stats = PVE::DiskIO::parse_diskstats($text);

is_deeply(
    [ sort keys %$stats ],
    [ sort qw(7:0 8:0 8:1 8:16 252:0 259:0) ],
    'every well-formed line is keyed by major:minor, the short ram0 line is skipped',
);

# sda: the modern 20-column layout, discard and flush columns included.
is_deeply(
    $stats->{'8:0'},
    {
        dev => 'sda',
        read_ios => 1234567,
        read_merges => 45678,
        read_sectors => 98765432,
        read_ticks => 3456789,
        write_ios => 2345678,
        write_merges => 123456,
        write_sectors => 87654321,
        write_ticks => 9876543,
        in_flight => 3,
        io_ticks => 4567890,
        time_in_queue => 13456789,
        discard_ios => 12,
        discard_sectors => 24576,
        flush_ios => 789,
        flush_ticks => 123,
    },
    'sda: all columns of the 20-field format land in the right slots',
);

# sdb: the original 14-column layout of pre-4.18 kernels.
is_deeply(
    $stats->{'8:16'},
    {
        dev => 'sdb',
        read_ios => 10,
        read_merges => 2,
        read_sectors => 80,
        read_ticks => 5,
        write_ios => 20,
        write_merges => 4,
        write_sectors => 160,
        write_ticks => 15,
        in_flight => 1,
        io_ticks => 25,
        time_in_queue => 20,
        discard_ios => 0,
        discard_sectors => 0,
        flush_ios => 0,
        flush_ticks => 0,
    },
    'sdb: a 14-field line reports zero for the discard and flush columns',
);

# dm-0: the 18-column layout of 4.18..5.4 kernels (discard but no flush).
is($stats->{'252:0'}->{dev}, 'dm-0', 'dm-0 is parsed');
is($stats->{'252:0'}->{write_sectors}, 1600, 'dm-0: write sectors');
is($stats->{'252:0'}->{flush_ios}, 0, 'dm-0: no flush column reads as 0');

is($stats->{'259:0'}->{dev}, 'nvme0n1', 'nvme0n1 keyed by its 259 major');
is($stats->{'259:0'}->{read_sectors}, 444444444, 'nvme0n1: read sectors');
is($stats->{'259:0'}->{discard_sectors}, 8192000, 'nvme0n1: discard sectors');

is($stats->{'8:1'}->{dev}, 'sda1', 'partitions are reported alongside their parent');

# Values are numbers, not the strings they came in as.
ok(!ref($stats->{'8:0'}->{read_ios}) && $stats->{'8:0'}->{read_ios} == 1234567,
    'counters are numeric');
my $sum = $stats->{'8:0'}->{read_sectors} * PVE::DiskIO::SECTOR_SIZE;
is($sum, 98765432 * 512, 'SECTOR_SIZE is 512 regardless of the device block size');

is_deeply(PVE::DiskIO::parse_diskstats(''), {}, 'empty input gives an empty hash');
is_deeply(PVE::DiskIO::parse_diskstats(undef), {}, 'undef input gives an empty hash');

done_testing();
