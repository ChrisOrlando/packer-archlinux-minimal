#!/bin/bash
set -euo pipefail

# virtualbox (sata) exposes /dev/sda, qemu (virtio) exposes /dev/vda
DISK=$(lsblk -dnpo NAME,TYPE | awk '$2 == "disk" && $1 ~ /\/(sd|vd)a$/ {print $1; exit}')
PARTITION="${DISK}1"

# archiso runs this script (from the script= boot option) once the network is
# up, possibly before other services finish. wait for the live ISO to
# initialize the pacman keyring
until systemctl is-active --quiet pacman-init.service; do sleep 1; done

# one bootable linux partition spanning the whole disk (MBR)
echo 'type=83, bootable' | sfdisk -q --label dos "$DISK"

# format partition ext4, reserving 1% for root instead of 5% (1 GB of 20 GB)
mkfs.ext4 -F -m 1 "$PARTITION"

# mount partition
mount "$PARTITION" /mnt

# files a headless VM box doesn't need. applied to the live ISO for pacstrap
# and to the target for later installs and upgrades.
NOEXTRACT_PATHS=(
  # docs, man pages and translations; the box has no man-db to read them
  'usr/share/doc/*' 'usr/share/man/*' 'usr/share/info/*' 'usr/share/gtk-doc/*'
  'usr/share/help/*' 'usr/share/locale/*' '!usr/share/locale/locale.alias'
  # locale sources for locale-gen; C.UTF-8 is built into glibc
  'usr/share/i18n/*'
  # GRUB's UEFI platforms; the box boots with BIOS
  'usr/lib/grub/x86_64-efi/*' 'usr/lib/grub/i386-efi/*'
  # kernel drivers for hardware a VM doesn't have: sound, webcams/TV tuners,
  # wireless, bluetooth, industrial sensors and infiniband
  'usr/lib/modules/*/kernel/sound/*'
  'usr/lib/modules/*/kernel/drivers/media/*'
  'usr/lib/modules/*/kernel/drivers/net/wireless/*'
  'usr/lib/modules/*/kernel/net/wireless/*'
  'usr/lib/modules/*/kernel/net/mac80211/*'
  'usr/lib/modules/*/kernel/drivers/bluetooth/*'
  'usr/lib/modules/*/kernel/net/bluetooth/*'
  'usr/lib/modules/*/kernel/drivers/iio/*'
  'usr/lib/modules/*/kernel/drivers/infiniband/*'
  # GPU drivers for physical graphics cards; the VirtualBox, VMware, virtio
  # and simple framebuffer drivers stay
  'usr/lib/modules/*/kernel/drivers/gpu/drm/amd/*'
  'usr/lib/modules/*/kernel/drivers/gpu/drm/radeon/*'
  'usr/lib/modules/*/kernel/drivers/gpu/drm/i915/*'
  'usr/lib/modules/*/kernel/drivers/gpu/drm/xe/*'
  'usr/lib/modules/*/kernel/drivers/gpu/drm/nouveau/*'
  # kernel headers for eBPF tracing tools
  'usr/lib/modules/*/kernel/kernel/kheaders.ko*'
  # ethernet drivers, except the NICs QEMU and VirtualBox emulate (virtio_net
  # lives outside this directory); later ! patterns override earlier ones
  'usr/lib/modules/*/kernel/drivers/net/ethernet/*'
  '!usr/lib/modules/*/kernel/drivers/net/ethernet/intel/e1000/*'
  '!usr/lib/modules/*/kernel/drivers/net/ethernet/intel/e1000e/*'
  '!usr/lib/modules/*/kernel/drivers/net/ethernet/amd/pcnet32.ko*'
  '!usr/lib/modules/*/kernel/drivers/net/ethernet/realtek/8139cp.ko*'
  '!usr/lib/modules/*/kernel/drivers/net/ethernet/realtek/8139too.ko*'
  # GObject introspection data, only used for development
  'usr/share/gir-1.0/*'
)
NOEXTRACT="NoExtract = ${NOEXTRACT_PATHS[*]}"
sed -i "/^\[options\]/a ${NOEXTRACT}" /etc/pacman.conf

# install arch (the base group no longer includes a kernel)
# retry: a slow mirror can time out mid-download, and packages that already
# arrived stay in the cache for the next attempt
for attempt in 1 2 3; do
  pacstrap -K /mnt base linux grub openssh && break
  [ "$attempt" -lt 3 ] || exit 1
  echo "pacstrap failed (attempt $attempt), retrying..." >&2
  sleep 10
done
sed -i "/^\[options\]/a ${NOEXTRACT}" /mnt/etc/pacman.conf

# generate fstab
genfstab -U /mnt >> /mnt/etc/fstab

# write MBR
arch-chroot /mnt grub-install --target=i386-pc "$DISK"

# boot straight into the default entry instead of waiting at the menu
sed -i 's/^GRUB_TIMEOUT=.*/GRUB_TIMEOUT=0/' /mnt/etc/default/grub

# set up grub config
arch-chroot /mnt grub-mkconfig -o /boot/grub/grub.cfg

# UTC clock and the C.UTF-8 locale, which glibc has built in, so nothing
# needs generating
ln -sf /usr/share/zoneinfo/UTC /mnt/etc/localtime
echo 'LANG=C.UTF-8' > /mnt/etc/locale.conf

# no desktop, so boot to the multi-user target
arch-chroot /mnt systemctl set-default multi-user.target

# keep the journal from growing without bound on a small VM
mkdir -p /mnt/etc/systemd/journald.conf.d
printf '[Journal]\nSystemMaxUse=50M\n' > /mnt/etc/systemd/journald.conf.d/size.conf

# set root password (provisioning locks it again)
echo "root:vagrant" | arch-chroot /mnt chpasswd

# allow root login over ssh (needed until provisioning creates the vagrant user)
echo "PermitRootLogin yes" > /mnt/etc/ssh/sshd_config.d/10-root-login.conf

# configure DHCP on all ethernet interfaces with systemd-networkd
cat > /mnt/etc/systemd/network/20-ethernet.network <<'NETWORK'
[Match]
Name=en* eth*

[Network]
DHCP=yes
NETWORK

ln -sf /run/systemd/resolve/stub-resolv.conf /mnt/etc/resolv.conf

# enable services
# fstrim.timer hands deleted blocks back to the host's disk image weekly, and
# the keyring timer refreshes pacman's signing keys so an old box can still
# upgrade
arch-chroot /mnt systemctl enable sshd.service systemd-networkd.service systemd-resolved.service \
  fstrim.timer archlinux-keyring-wkd-sync.timer

# unmount /mnt
umount -R /mnt

# reboot
systemctl reboot
