#!/bin/sh
# Build Ember OS.
#
#   ./build.sh            build build/ember.iso (default)
#   ./build.sh run        boot the ISO in QEMU (Ctrl-A then X to quit)
#   ./build.sh test       build, boot in QEMU and run the smoke test
#
# Environment overrides:
#   KERNEL=/path/to/vmlinuz   kernel to boot (default: /boot/vmlinuz)
#   BUSYBOX=/path/to/busybox  static busybox binary
#   BUILD_DIR=/path           output directory (default: os/build)

set -eu

OS_DIR=$(cd "$(dirname "$0")" && pwd)
ROOTFS_SRC="$OS_DIR/rootfs"
BUILD="${BUILD_DIR:-$OS_DIR/build}"
STAGE="$BUILD/rootfs"
ISO="$BUILD/ember.iso"
KERNEL="${KERNEL:-/boot/vmlinuz}"
BUSYBOX="${BUSYBOX:-$(command -v busybox || true)}"

die() {
    echo "build.sh: error: $*" >&2
    exit 1
}

need() {
    command -v "$1" >/dev/null 2>&1 || die "missing tool '$1' (see os/README.md, Requirements)"
}

check_tools() {
    need cpio
    need gzip
    need grub-mkrescue
    need xorriso
    [ -n "$BUSYBOX" ] && [ -x "$BUSYBOX" ] || die "busybox not found (install busybox-static)"
    if ! ldd "$BUSYBOX" 2>&1 | grep -q "not a dynamic executable"; then
        die "$BUSYBOX must be the static build (install busybox-static)"
    fi
    [ -r "$KERNEL" ] || die "kernel not readable at $KERNEL (set KERNEL=/path/to/vmlinuz)"
}

# Copy the root filesystem tree and add busybox with one symlink per applet.
stage_rootfs() {
    rm -rf "$STAGE"
    mkdir -p "$STAGE"
    cp -a "$ROOTFS_SRC"/. "$STAGE"/
    mkdir -p "$STAGE/bin" "$STAGE/sbin" "$STAGE/usr/bin" "$STAGE/usr/sbin" \
             "$STAGE/proc" "$STAGE/sys" "$STAGE/dev" "$STAGE/run" "$STAGE/tmp" \
             "$STAGE/root" "$STAGE/boot"

    cp "$BUSYBOX" "$STAGE/bin/busybox"
    chmod 755 "$STAGE/bin/busybox"
    for applet in $("$STAGE/bin/busybox" --list); do
        case "$applet" in
            busybox) continue ;;
        esac
        [ -e "$STAGE/bin/$applet" ] || ln -s busybox "$STAGE/bin/$applet"
    done
    # busybox init must be reachable as /sbin/init, because /init execs it.
    ln -sf ../bin/busybox "$STAGE/sbin/init"

    chmod 755 "$STAGE/init" "$STAGE/bin/ember" "$STAGE/etc/rc.sysinit" "$STAGE/etc/rc.shutdown"
    chmod 644 "$STAGE/etc/os-release" "$STAGE/etc/motd" "$STAGE/etc/profile" \
              "$STAGE/etc/inittab" "$STAGE/etc/passwd" "$STAGE/etc/group"
}

# Pack the root filesystem into a compressed cpio archive, which the kernel
# unpacks into RAM as its root filesystem.
make_initramfs() {
    (cd "$STAGE" && find . -print0 | cpio --null -o -H newc --owner=0:0 --quiet) \
        | gzip -9 > "$BUILD/initramfs.cpio.gz"
}

# Lay out the boot files and create a hybrid BIOS/UEFI ISO with GRUB.
make_iso() {
    iso_root="$BUILD/iso"
    rm -rf "$iso_root"
    mkdir -p "$iso_root/boot/grub"
    cp "$KERNEL" "$iso_root/boot/vmlinuz"
    cp "$BUILD/initramfs.cpio.gz" "$iso_root/boot/initramfs.cpio.gz"
    cp "$OS_DIR/boot/grub.cfg" "$iso_root/boot/grub/grub.cfg"
    grub-mkrescue -o "$ISO" "$iso_root" -volid EMBER >"$BUILD/grub-mkrescue.log" 2>&1 \
        || { cat "$BUILD/grub-mkrescue.log" >&2; die "grub-mkrescue failed"; }
    rm -rf "$iso_root"
}

build() {
    check_tools
    mkdir -p "$BUILD"
    stage_rootfs
    make_initramfs
    make_iso
    echo "Built $ISO ($(du -h "$ISO" | cut -f1))"
}

run() {
    [ -f "$ISO" ] || die "no ISO at $ISO; run ./build.sh first"
    if [ -w /dev/kvm ]; then accel=kvm; else accel=tcg; fi
    echo "Booting Ember in QEMU ($accel). Press Ctrl-A then X to quit."
    exec qemu-system-x86_64 -accel "$accel" -m 512 -cdrom "$ISO" -nographic -no-reboot
}

test_boot() {
    [ -f "$ISO" ] || die "no ISO at $ISO; run ./build.sh first"
    exec python3 "$OS_DIR/tests/smoke_test.py" "$ISO"
}

case "${1:-build}" in
    build) build ;;
    run)   run ;;
    test)  build && test_boot ;;
    *)     die "unknown command '$1' (use: build, run, test)" ;;
esac
