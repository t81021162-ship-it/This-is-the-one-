# Ember OS 0.1.0

A small, text-mode base operating system. It is a Linux system built from
parts that already exist (the stock kernel and busybox), with a simple
init system and a management command. It runs entirely from RAM and boots
from an ISO.

## What is in 0.1.0

- **Kernel**: the Ubuntu generic Linux kernel (copied at build time).
- **Userland**: busybox (static) providing the shell and the usual Unix tools.
- **Init**: busybox `init`, driven by `/etc/inittab`. It runs a respawning
  login shell on the console and handles `poweroff` and `reboot`.
- **`ember` command**: `ember version`, `ember info`, `ember help`.
- **Boot**: GRUB on a hybrid BIOS/UEFI ISO. Output goes to both the screen
  and the serial port, so it also works headless.

Not included yet: networking, a package manager, installing to disk, users
other than root, and a graphical environment. See "Next steps" below.

## Layout

```
os/
  build.sh            builds the rootfs, initramfs and ISO; also run/test
  boot/grub.cfg       GRUB menu for the ISO
  rootfs/             files copied as-is into the root filesystem
    init              kernel entry point: mounts /proc, /sys, /dev, then execs init
    etc/inittab       busybox init table
    etc/rc.sysinit    one-time boot setup (mounts, hostname, motd)
    etc/rc.shutdown   runs before poweroff or reboot
    etc/os-release    OS identity
    etc/ember-release version string used by `ember`
    etc/profile       login shell setup
    bin/ember         the management command
  tests/smoke_test.py boots the ISO in QEMU and checks it end to end
```

## Requirements

Ubuntu or Debian:

```sh
sudo apt-get install busybox-static cpio gzip grub-pc-bin grub-efi-amd64-bin \
    grub-common xorriso mtools qemu-system-x86 linux-image-generic
```

`linux-image-generic` provides `/boot/vmlinuz`. To use another kernel, set
`KERNEL=/path/to/bzImage` when building.

## Build, run and test

```sh
cd os
./build.sh          # build build/ember.iso
./build.sh run      # boot it in QEMU (press Ctrl-A then X to quit)
./build.sh test     # build, boot in QEMU, run the smoke test
```

Example session:

```
root@ember:/root# ember info
OS:      Ember 0.1.0
Host:    ember
Kernel:  6.8.0-151-generic
Arch:    x86_64
Uptime:  9 s
Memory:  458 MiB
root@ember:/root# poweroff
```

## Design choices

- **Initramfs root.** The whole system is unpacked into RAM at boot. This is
  simple, needs no disk, and cannot be corrupted by a bad shutdown. Changes
  are lost on reboot until installing to disk exists.
- **Stock kernel.** Writing a kernel is the hard part of an OS, and the
  stock kernel is well tested. Ember's own work is the userland, init and
  tooling.
- **busybox init as PID 1.** A shell as PID 1 cannot handle shutdown
  requests, which made `poweroff` hang during development. busybox init
  does handle them.
- **Single root user, no login prompt.** Ember 0.1 is a single-user base
  for building and testing. A login system comes with a later version.

## Tests

`tests/smoke_test.py` boots the ISO in QEMU, waits for the banner, and runs:

1. shell arithmetic (confirms the shell works)
2. `ember version`
3. `ember info` (kernel and memory lines present)
4. an unknown `ember` command exits with status 1
5. `poweroff` powers the machine off, with QEMU exiting with status 0

Without KVM (as in many containers) QEMU uses software emulation. A boot
then takes about 20 to 30 seconds.

## Next steps (not started)

1. Networking: bundle virtio-net and DHCP (busybox `udhcpc`).
2. Install to disk: partition, format and install GRUB from the live system.
3. Users and a login prompt, then a basic package format for adding software.
4. Fix the `[6n` cursor-query characters that busybox ash prints on serial
   consoles (cosmetic; real terminals answer the query).
