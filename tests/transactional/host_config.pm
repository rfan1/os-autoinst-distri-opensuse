# SUSE's openQA tests
#
# Copyright 2020-2024 SUSE LLC
# SPDX-License-Identifier: FSFAP
#
# Package: transactional-update
# Summary: Host configuration operations
# * Configure virtio-terminal
# * Configure bootloader (disable timeout, extra kernel parameters)
# * Install SUSE CA certificates, if applicable
#
# Maintainer: QE-C team <qa-c@suse.de>

use Mojo::Base 'consoletest';
use testapi;
use transactional qw(process_reboot trup_call);
use bootloader_setup qw(change_grub_config);
use utils qw(ensure_ca_certificates_suse_installed zypper_call ensure_serialdev_permissions);
use version_utils qw(is_bootloader_grub2 is_bootloader_sdboot is_bootloader_grub2_bls is_sle is_sle_micro);
use serial_terminal qw(select_serial_terminal prepare_serial_console);
use Utils::Architectures 'is_ppc64le';
use zypper qw(wait_quit_zypper);

sub run {
    select_console 'root-console';

    ensure_serialdev_permissions;
    prepare_serial_console;
    select_serial_terminal;

    # Bootloader configuration
    my $extrabootparams = get_var('EXTRABOOTPARAMS');
    my $keep_grub_timeout = get_var('KEEP_GRUB_TIMEOUT');

    if (is_bootloader_grub2) {
        if (is_ppc64le && (is_sle_micro('6.2+') || is_sle('15-SP7+'))) {
            # selfinstall jobs performs kexec before this module is scheduled
            # the paramater has to be defined in EXTRABOOTPARAMS as well
            if (!defined($extrabootparams) || $extrabootparams !~ /disable_ddw=1/) {
                $extrabootparams .= ' disable_ddw=1';
            }
            record_soft_failure('bsc#1239691 - 15-SP7 KOTD kernel crashes qemu during reboot on ppc64le when virtual machine has a PCI device');
        }
    }

    if (get_var('HOST_VERSION')) {
        wait_quit_zypper;
        ensure_ca_certificates_suse_installed;
    }

    # poo#211997: pbl selects the correct configuration file and regenerates
    # the boot loader configuration for GRUB2, GRUB2-BLS and systemd-boot.
    my @pbl_options;
    push @pbl_options, "--add-option '$extrabootparams'" if $extrabootparams;

    my $reboot_required = 0;
    if (is_bootloader_grub2) {
        unless ($keep_grub_timeout) {
            change_grub_config('=.*', '=-1', 'GRUB_TIMEOUT');
            $reboot_required = 1;
        }
        $reboot_required = 1 if $extrabootparams;
    } elsif (is_bootloader_sdboot || is_bootloader_grub2_bls) {
        $reboot_required = 1 if $extrabootparams;
    } else {
        die 'Unknown bootloader';
    }
    push @pbl_options, '--config' if $reboot_required;

    if ($reboot_required) {
        record_info('BOOTLOADER', script_output('pbl --show'));
        # The root file system is immutable: apply the changes in a new
        # snapshot and boot into it.
        trup_call('run pbl ' . join(' ', @pbl_options), timeout => 300);
        if (is_bootloader_grub2) {
            process_reboot(trigger => 1);
        } else {
            process_reboot(trigger => 1, expected_grub => 0);
        }
    }

    # pbl has no timeout option for systemd-boot and GRUB2-BLS. Set the menu
    # timeout after the reboot above, because a forced menu would wait for
    # input forever during that reboot.
    if (is_bootloader_sdboot || is_bootloader_grub2_bls) {
        assert_script_run('bootctl set-timeout menu-force') unless $keep_grub_timeout;
    }

    record_info('REPOS', script_output('zypper lr --url', proceed_on_failure => 1));

    prepare_serial_console if is_ppc64le;
}

sub test_flags {
    return {no_rollback => 1, fatal => 1, milestone => 1};
}

1;
