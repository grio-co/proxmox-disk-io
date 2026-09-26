package PVE::API2::Disks; ## no critic (RequireFilenameMatchesPackage) - a fixture, not the installed file

# Trimmed from pve-manager's /usr/share/perl5/PVE/API2/Disks.pm: the module
# and register_method lines integrate.sh keys on, with the rest of the file
# reduced to what still compiles against the stubs t/integrate.t writes.

use strict;
use warnings;

use File::Basename;

use PVE::JSONSchema qw(get_standard_option);
use PVE::SafeSyslog;

use PVE::API2::Disks::Directory;
use PVE::API2::Disks::LVM;
use PVE::API2::Disks::LVMThin;
use PVE::API2::Disks::ZFS;

use PVE::RESTHandler;
use base qw(PVE::RESTHandler);

__PACKAGE__->register_method({
    subclass => "PVE::API2::Disks::LVM",
    path => 'lvm',
});

__PACKAGE__->register_method({
    subclass => "PVE::API2::Disks::LVMThin",
    path => 'lvmthin',
});

__PACKAGE__->register_method({
    subclass => "PVE::API2::Disks::Directory",
    path => 'directory',
});

__PACKAGE__->register_method({
    subclass => "PVE::API2::Disks::ZFS",
    path => 'zfs',
});

__PACKAGE__->register_method({
    name => 'index',
    path => '',
    method => 'GET',
    proxyto => 'node',
    permissions => { user => 'all' },
    description => "Node index.",
    parameters => {
        additionalProperties => 0,
        properties => {
            node => get_standard_option('pve-node'),
        },
    },
    returns => {
        type => 'array',
        items => {
            type => "object",
            properties => {},
        },
        links => [ { rel => 'child', href => "{name}" } ],
    },
    code => sub {
        my ($param) = @_;

        my $result = [
            { name => 'list' },
            { name => 'initgpt' },
            { name => 'smart' },
            { name => 'lvm' },
            { name => 'lvmthin' },
            { name => 'directory' },
            { name => 'zfs' },
            { name => 'wipedisk' },
        ];

        return $result;
    },
});

1;
