#!/usr/bin/perl
# parse_udev_props(): the /run/udev/data/b<major>:<minor> reader that supplies
# model, serial and WWN for the disk list.

use strict;
use warnings;

use FindBin qw($Bin);
use lib "$Bin/../lib";

use Test::More;

use PVE::DiskIO;

my $text = PVE::DiskIO::slurp("$Bin/fixtures/udev-b8-0.txt");
ok(defined $text, 'fixture udev-b8-0.txt is readable');

my $props = PVE::DiskIO::parse_udev_props($text);

is($props->{ID_MODEL}, 'WDC_WD40EFRX-68N32N0', 'ID_MODEL');
is($props->{ID_SERIAL_SHORT}, 'WD-WCC7K1AB2CD3', 'ID_SERIAL_SHORT');
is($props->{ID_WWN}, '0x50014ee2b0c1d2e3', 'ID_WWN');
is($props->{ID_BUS}, 'ata', 'ID_BUS');
is($props->{TAGS}, ':systemd:', 'a value with colons is kept whole');
is(
    $props->{DEVLINKS},
    '/dev/disk/by-id/ata-WDC_WD40EFRX-68N32N0_WD-WCC7K1AB2CD3 /dev/disk/by-id/wwn-0x50014ee2b0c1d2e3',
    'a value with spaces is kept whole',
);
like($props->{ID_MODEL_ENC}, qr/\\x20/, 'encoded values are not decoded');

ok(!exists $props->{'S'} && !exists $props->{'W'} && !exists $props->{'I'},
    'only E: lines become properties');
is(scalar(grep { !/^[A-Z_0-9]+$/ } keys %$props), 0, 'every key looks like a udev property name');

is_deeply(PVE::DiskIO::parse_udev_props(undef), {}, 'a missing record gives an empty hash');
is_deeply(PVE::DiskIO::parse_udev_props(''), {}, 'an empty record gives an empty hash');

done_testing();
