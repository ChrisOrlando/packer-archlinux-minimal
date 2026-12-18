#!/bin/bash
set -euo pipefail

# create vagrant user with a home directory
useradd -m vagrant

# set vagrant user's password
echo "vagrant:vagrant" | chpasswd

# add vagrant's insecure public keys (ed25519, which current vagrant tries
# first, and the legacy rsa key for older vagrant releases)
install -d -m 700 -o vagrant -g vagrant /home/vagrant/.ssh
cat > /home/vagrant/.ssh/authorized_keys <<'KEYS'
ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIN1YdxBpNlzxDqfJyw/QKow1F+wvG9hXGoqiysfJOn5Y vagrant insecure public key
ssh-rsa AAAAB3NzaC1yc2EAAAABIwAAAQEA6NF8iallvQVp22WDkTkyrtvp9eWW6A8YVr+kz4TjGYe7gHzIw+niNltGEFHzD8+v1I2YJ6oXevct1YeS0o9HZyN1Q9qgCgzUFtdOKLv6IedplqoPkcmF0aYet2PkEDo3MlTBckFXPITAMzF8dJSIFo9D8HfdOV0IAdx4O7PtixWKn5y2hMNG0zQPyUecp4pzC6kivAIhyfHilFR61RGL+GPXQ2MWZWFYbAGjyiYJnAmCP3NOTd0jMZEnDkbUvxhMmBYSdETk1rRgm+R4LOzFUGaHqHDLKLX+FIPKcF96hrucXzcWyLbIbEgE98OHlnVYCzRdK8jlqm8tehUc9c9WhQ== vagrant insecure public key
KEYS
chmod 600 /home/vagrant/.ssh/authorized_keys
chown vagrant:vagrant /home/vagrant/.ssh/authorized_keys

# install sudo
pacman -Syu --noconfirm --needed sudo

# add vagrant user to sudoers list
echo "vagrant ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/vagrant
chmod 440 /etc/sudoers.d/vagrant

# install guest tools for the hypervisor packer is building with
case "${PACKER_BUILDER_TYPE:-}" in
  virtualbox-iso)
    # headless guest additions; vboxservice loads the vboxguest/vboxsf modules
    pacman -S --noconfirm --needed virtualbox-guest-utils-nox
    systemctl enable vboxservice.service
    ;;
  qemu)
    pacman -S --noconfirm --needed qemu-guest-agent
    ;;
esac

# disable root ssh login and lock root's password now that the vagrant user
# exists; use sudo for root access
rm -f /etc/ssh/sshd_config.d/10-root-login.conf
passwd -l root

# give each VM made from the box its own machine-id (also used for its DHCP
# client id) and SSH host keys; both are regenerated on first boot
truncate -s 0 /etc/machine-id
rm -f /etc/ssh/ssh_host_*

# drop the package cache, the sync databases (run pacman -Syu first) and
# build-time logs
rm -f /var/cache/pacman/pkg/* /var/lib/pacman/sync/*
journalctl --rotate --quiet
journalctl --vacuum-time=1s --quiet

# discard freed blocks so the disk image can be compacted
fstrim -v /
