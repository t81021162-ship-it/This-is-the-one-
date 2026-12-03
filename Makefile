# Makefile - builds SimpleOS as a bootable ISO (GRUB + Multiboot).

AS      := nasm
CC      := gcc
LD      := ld

CFLAGS  := -m32 -std=gnu99 -ffreestanding -O2 -Wall -Wextra -fwrapv \
           -fno-stack-protector -fno-pic -fno-pie -nostdlib
ASFLAGS := -f elf32
LDFLAGS := -m elf_i386 -T linker.ld -nostdlib

BUILD   := build
KERNEL  := $(BUILD)/kernel.elf
ISO     := simpleos.iso
ISODIR  := $(BUILD)/iso

OBJS    := $(BUILD)/boot.o $(BUILD)/kernel.o $(BUILD)/mouse.o $(BUILD)/tinypy.o

.PHONY: all run clean

all: $(ISO)

$(BUILD):
	mkdir -p $(BUILD)

$(BUILD)/boot.o: boot.asm | $(BUILD)
	$(AS) $(ASFLAGS) boot.asm -o $@

$(BUILD)/%.o: %.c os.h | $(BUILD)
	$(CC) $(CFLAGS) -c $< -o $@

$(KERNEL): $(OBJS) linker.ld
	$(LD) $(LDFLAGS) -o $@ $(OBJS)

$(ISO): $(KERNEL) grub.cfg
	rm -rf $(ISODIR)
	mkdir -p $(ISODIR)/boot/grub
	cp $(KERNEL) $(ISODIR)/boot/kernel.elf
	cp grub.cfg $(ISODIR)/boot/grub/grub.cfg
	grub-mkrescue -o $@ $(ISODIR)

run: $(ISO)
	qemu-system-i386 -cdrom $(ISO) -no-reboot

clean:
	rm -rf $(BUILD) $(ISO)
