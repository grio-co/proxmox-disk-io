#!/usr/bin/perl
# parse_smart(), parse_sct_temperature() and parse_smart_exclude(): the pure
# halves of the SMART and temperature sweeps, run against recorded smartctl
# output.

use strict;
use warnings;

use FindBin qw($Bin);
use lib "$Bin/../lib";

use Test::More;
use JSON qw(decode_json);

use PVE::DiskIO;

sub fixture {
    my ($name) = @_;
    my $data = PVE::DiskIO::slurp("$Bin/fixtures/$name");
    die "missing fixture $name\n" if !defined $data;
    return $data;
}

sub smart_fixture {
    my ($name) = @_;
    return decode_json(fixture($name));
}

# --- healthy SATA drive ---------------------------------------------------

{
    my $row = PVE::DiskIO::parse_smart(smart_fixture('smartctl-sata-healthy.json'), 'hdd');

    is($row->{state}, 'ok', 'healthy drive: state ok');
    is_deeply($row->{problems}, [], 'healthy drive: no problems');
    is($row->{passed}, 1, 'healthy drive: overall status passed');
    is($row->{model}, 'WDC WD40EFRX-68N32N0', 'model name carried from -i');
    is($row->{serial}, 'WD-WCC7K1AB2CD3', 'serial number carried from -i');
    is($row->{temp}, 34, 'temperature from the top-level temperature block');
    is($row->{hours}, 21875, 'power-on hours');

    is($row->{reallocated}, 0, 'attribute 5 -> reallocated');
    is($row->{reported_uncorrect}, 0, 'attribute 187 -> reported_uncorrect');
    is($row->{pending}, 0, 'attribute 197 -> pending');
    is($row->{offline_uncorrectable}, 0, 'attribute 198 -> offline_uncorrectable');
    is($row->{crc_errors}, 0, 'attribute 199 -> crc_errors');
    ok(!exists $row->{wearout}, 'no NVMe wearout on an ATA drive');

    # The sticky WORST column marked Airflow_Temperature_Cel as failed in the
    # past. That is context, never a current fault.
    is_deeply($row->{failing_now}, [], 'when_failed=past is not failing now');
    is_deeply($row->{failed_past}, ['Airflow_Temperature_Cel'], 'when_failed=past is reported separately');

    is($row->{t_warn}, 55, 'hdd warn threshold');
    is($row->{t_crit}, 60, 'hdd critical threshold');
}

# --- failing SATA drive ---------------------------------------------------

{
    my $row = PVE::DiskIO::parse_smart(smart_fixture('smartctl-sata-failing.json'), 'hdd');

    is($row->{state}, 'critical', 'failing drive: state critical');
    is($row->{passed}, 0, 'failing drive: overall status FAILED');
    is($row->{model}, 'ST8000DM004-2CX188', 'model name');
    is($row->{serial}, 'WCT07PJ7', 'serial number');

    is($row->{reallocated}, 1832, 'reallocated sectors');
    is($row->{reported_uncorrect}, 617, 'reported uncorrectable');
    is($row->{pending}, 24, 'pending sectors');
    is($row->{offline_uncorrectable}, 24, 'offline uncorrectable');
    is($row->{crc_errors}, 3, 'CRC errors');

    is_deeply($row->{failing_now}, ['Reallocated_Sector_Ct'], 'only when_failed=now counts as failing now');
    is_deeply($row->{failed_past}, ['Airflow_Temperature_Cel'], 'when_failed=past still listed for context');

    is_deeply(
        $row->{problems},
        [
            'SMART overall health FAILED',
            'attribute FAILING_NOW: Reallocated_Sector_Ct',
            '24 pending sectors',
            '24 uncorrectable sectors',
            '1832 reallocated sectors',
        ],
        'problem list, in the order the panel shows it',
    );
}

# --- NVMe -----------------------------------------------------------------

{
    my $json = smart_fixture('smartctl-nvme.json');
    my $row = PVE::DiskIO::parse_smart($json, 'nvme');

    is($row->{state}, 'ok', 'nvme: state ok');
    is($row->{passed}, 1, 'nvme: passed');
    is($row->{wearout}, 3, 'nvme: percentage_used -> wearout');
    is($row->{temp}, 41, 'nvme: temperature');
    is($row->{hours}, 5432, 'nvme: power-on hours');
    is($row->{model}, 'Samsung SSD 980 PRO 1TB', 'nvme: model');
    is_deeply($row->{failing_now}, [], 'nvme: no ATA attribute table, nothing failing');
    is($row->{t_warn}, 70, 'flash warn threshold');
    is($row->{t_crit}, 80, 'flash critical threshold');
    ok(!exists $row->{pending}, 'nvme: no ATA attribute keys');

    # Older smartctl builds only carry temperature and hours in the NVMe log.
    delete $json->{temperature};
    delete $json->{power_on_time};
    my $bare = PVE::DiskIO::parse_smart($json, 'nvme');
    is($bare->{temp}, 41, 'nvme: temperature falls back to the health log');
    is($bare->{hours}, 5432, 'nvme: hours fall back to the health log');
}

# --- thresholds and edge cases --------------------------------------------

{
    my $ssd = PVE::DiskIO::parse_smart({ smart_status => { passed => JSON::true } }, 'ssd');
    is($ssd->{t_warn}, 70, 'ssd uses the flash thresholds');
    is($ssd->{state}, 'ok', 'a bare passed status is ok');

    my $unknown = PVE::DiskIO::parse_smart({}, undef);
    is($unknown->{t_warn}, 55, 'unknown kind uses the spinner thresholds');
    ok(!defined $unknown->{passed}, 'no smart_status leaves passed undefined');
    is($unknown->{state}, 'ok', 'no data at all is ok rather than a false alarm');

    my $pending = PVE::DiskIO::parse_smart({
        smart_status => { passed => JSON::true },
        ata_smart_attributes => { table => [
            { id => 197, name => 'Current_Pending_Sector', when_failed => '', raw => { value => 2 } },
        ] },
    }, 'hdd');
    is($pending->{state}, 'critical', 'pending sectors alone are critical even when PASSED');
    is_deeply($pending->{problems}, ['2 pending sectors'], 'pending sectors are named');

    my $realloc = PVE::DiskIO::parse_smart({
        smart_status => { passed => JSON::true },
        ata_smart_attributes => { table => [
            { id => 5, name => 'Reallocated_Sector_Ct', when_failed => '', raw => { value => 8 } },
        ] },
    }, 'hdd');
    is($realloc->{state}, 'warn', 'reallocated sectors alone are a warning');

    my $past = PVE::DiskIO::parse_smart({
        smart_status => { passed => JSON::true },
        ata_smart_attributes => { table => [
            { id => 194, name => 'Temperature_Celsius', when_failed => 'past', raw => { value => 30 } },
        ] },
    }, 'hdd');
    is($past->{state}, 'ok', 'a past failure never changes the verdict');
}

# --- SCT temperature ------------------------------------------------------

is(PVE::DiskIO::parse_sct_temperature(fixture('scttempsts-active.txt')), 38,
    'Current Temperature is read from scttempsts output');
ok(!defined PVE::DiskIO::parse_sct_temperature(fixture('scttempsts-standby.txt')),
    'a drive in standby yields no temperature');
ok(!defined PVE::DiskIO::parse_sct_temperature(''), 'empty output yields no temperature');
ok(!defined PVE::DiskIO::parse_sct_temperature(undef), 'undef output yields no temperature');

# --- /etc/smart-exclude ---------------------------------------------------

is_deeply(
    PVE::DiskIO::parse_smart_exclude(fixture('smart-exclude.txt')),
    { 'ata-ST8000DM004-2CX188_WCT07PJ7' => 1, sdh => 1, sdk => 1 },
    'exclusions are reduced to basenames; comments and blank lines are ignored',
);
is_deeply(PVE::DiskIO::parse_smart_exclude(undef), {}, 'no file means no exclusions');
is_deeply(PVE::DiskIO::parse_smart_exclude("# only a comment\n\n"), {}, 'comments only means no exclusions');

done_testing();
