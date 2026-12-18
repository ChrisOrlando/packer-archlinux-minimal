packer {
  required_plugins {
    virtualbox = {
      version = ">= 1.1.5"
      source  = "github.com/hashicorp/virtualbox"
    }
    qemu = {
      version = ">= 1.1.7"
      source  = "github.com/hashicorp/qemu"
    }
    vagrant = {
      version = ">= 1.1.7"
      source  = "github.com/hashicorp/vagrant"
    }
  }
}

variable "mirror_url" {
  type    = string
  default = "https://geo.mirror.pkgbuild.com/iso/latest"
}

locals {
  # edit the ISO's boot entry to add archiso's script= option, which downloads
  # and runs install.sh as soon as the live environment's network is up
  boot_command = [
    "<tab> script=http://{{ .HTTPIP }}:{{ .HTTPPort }}/install.sh<enter>"
  ]
}

source "virtualbox-iso" "archlinux" {
  iso_url      = "${var.mirror_url}/archlinux-x86_64.iso"
  iso_checksum = "file:${var.mirror_url}/sha256sums.txt"

  guest_os_type        = "ArchLinux_64"
  guest_additions_mode = "disable"
  firmware             = "bios"
  hard_drive_interface = "sata"
  # pass guest TRIM through so freed blocks shrink the disk image
  hard_drive_discard       = true
  hard_drive_nonrotational = true
  disk_size                = 20480
  cpus                     = 2
  memory                   = 2048
  headless                 = true

  http_directory = "."
  boot_wait      = "5s"
  boot_command   = local.boot_command

  ssh_username     = "root"
  ssh_password     = "vagrant"
  ssh_timeout      = "30m"
  shutdown_command = "systemctl poweroff"
}

# Builds a libvirt box. Uses KVM where available; set -var qemu_accelerator=tcg
# to build under full emulation (e.g. on an Apple Silicon Mac).
variable "qemu_accelerator" {
  type    = string
  default = "kvm"
}

source "qemu" "archlinux" {
  iso_url      = "${var.mirror_url}/archlinux-x86_64.iso"
  iso_checksum = "file:${var.mirror_url}/sha256sums.txt"

  qemu_binary    = "qemu-system-x86_64"
  machine_type   = "q35"
  accelerator    = var.qemu_accelerator
  disk_interface = "virtio"
  # pass guest TRIM through so freed blocks are dropped when packer compacts the image
  disk_discard       = "unmap"
  disk_detect_zeroes = "unmap"
  net_device         = "virtio-net"
  format             = "qcow2"
  disk_size          = "20G"
  cpus               = 2
  memory             = 2048
  headless           = true

  http_directory = "."
  boot_wait      = "5s"
  boot_command   = local.boot_command

  ssh_username     = "root"
  ssh_password     = "vagrant"
  ssh_timeout      = "60m"
  shutdown_command = "systemctl poweroff"
}

build {
  sources = ["source.virtualbox-iso.archlinux", "source.qemu.archlinux"]

  provisioner "shell" {
    script = "provision.sh"
  }

  post-processor "vagrant" {
    output       = "archlinux-{{ .Provider }}.box"
    architecture = "amd64"
    # packer writes libvirt.driver from the build's accelerator; make sure a
    # box built under emulation still runs with KVM
    vagrantfile_template = "Vagrantfile.template"
  }
}
