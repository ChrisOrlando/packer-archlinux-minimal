#!/bin/bash
# Boot a built libvirt box with QEMU and check that Vagrant could use it.
# usage: ./test.sh [archlinux-libvirt.box]
set -euo pipefail

BOX=$(realpath "${1:-archlinux-libvirt.box}")
PORT=${SSH_PORT:-2222}
BOOT_TIMEOUT=${BOOT_TIMEOUT:-600}
KEY_URL=https://raw.githubusercontent.com/hashicorp/vagrant/main/keys/vagrant.key.ed25519

# KVM where the host has it, full emulation otherwise
ACCEL=tcg
if [ -w /dev/kvm ]; then ACCEL=kvm; fi

WORK=$(mktemp -d)
cleanup() {
  if [ -f "$WORK/qemu.pid" ]; then
    pid=$(cat "$WORK/qemu.pid")
    kill "$pid" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT

echo "==> unpacking $BOX"
tar -xzf "$BOX" -C "$WORK"
# the box's own Vagrantfile must ask for KVM even when it was built under tcg
if ! grep -q 'libvirt.driver = "kvm"' "$WORK/Vagrantfile"; then
  echo "FAIL: box Vagrantfile doesn't set libvirt.driver = \"kvm\"" >&2
  exit 1
fi
echo "==> box Vagrantfile asks for kvm"
# boot from a throwaway overlay so the box's own image is never touched
qemu-img create -q -f qcow2 -b "$WORK/box_0.img" -F qcow2 "$WORK/overlay.qcow2"

# vagrant's well-known insecure key, the one it uses on first `vagrant up`
curl -sSf -o "$WORK/key" "$KEY_URL"
chmod 600 "$WORK/key"

echo "==> booting with accel=$ACCEL, ssh on 127.0.0.1:$PORT"
qemu-system-x86_64 -machine q35 -accel "$ACCEL" -m 2048 -smp 2 \
  -drive "file=$WORK/overlay.qcow2,if=virtio" \
  -nic "user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:$PORT-:22" \
  -display none -daemonize -pidfile "$WORK/qemu.pid"

ssh_vm() {
  ssh -q -p "$PORT" -i "$WORK/key" -o IdentitiesOnly=yes -o BatchMode=yes \
    -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
    -o ConnectTimeout=5 vagrant@127.0.0.1 "$@"
}

start=$SECONDS
until ssh_vm true 2>/dev/null; do
  if (( SECONDS - start > BOOT_TIMEOUT )); then
    echo "FAIL: no ssh after ${BOOT_TIMEOUT}s" >&2
    exit 1
  fi
  sleep 5
done
echo "==> ssh as vagrant with the ed25519 key after $(( SECONDS - start ))s"

# each check prints its name; the guest script stops at the first failure
ssh_vm 'sudo bash -s' <<'CHECKS'
set -euo pipefail
check() { printf '  %-28s' "$1"; shift; if out=$("$@" 2>&1); then echo ok; else echo FAIL; echo "$out" >&2; exit 1; fi; }

check "passwordless sudo"         test "$(id -u)" = 0
check "no failed units"           bash -c '[ -z "$(systemctl --failed --no-legend)" ]'
check "boots to multi-user"       bash -c '[ "$(systemctl get-default)" = multi-user.target ]'
check "root password locked"      bash -c 'passwd -S root | grep -q " L "'
check "dns and https"             curl -sSfI -o /dev/null https://archlinux.org
check "pacman sync"               pacman -Sy --noconfirm
check "network drivers present"   modprobe -n -a virtio_net e1000 e1000e pcnet32 8139cp
check "vm display drivers present" modprobe -n -a virtio_gpu vmwgfx vboxvideo bochs
check "1% reserved for root"      bash -c 'tune2fs -l "$(findmnt -no SOURCE /)" | awk -F: "/^Block count/{b=\$2}/^Reserved block count/{r=\$2}END{exit !(r*100/b < 1.5)}"'
check "fstrim timer enabled"      systemctl is-enabled fstrim.timer
check "keyring timer enabled"     systemctl is-enabled archlinux-keyring-wkd-sync.timer
check "physical drivers skipped"  bash -c 'for m in amdgpu i915 nouveau igb kheaders; do ! modprobe -n "$m" 2>/dev/null || exit 1; done'
CHECKS

echo "PASS"
