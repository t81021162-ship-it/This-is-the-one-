#!/usr/bin/env python3
"""Boot Ember OS in QEMU and check the base system end to end.

Usage: smoke_test.py path/to/ember.iso

Checks that the system boots to a shell, that commands run and print the
expected output, and that poweroff shuts the machine down cleanly.
"""

import os
import select
import subprocess
import sys
import time

BOOT_TIMEOUT = 180
COMMAND_TIMEOUT = 60


class TestFailure(Exception):
    pass


class Console:
    """Reads the QEMU serial console and waits for expected text."""

    def __init__(self, proc):
        self.proc = proc
        self.buf = ""

    def expect(self, text, timeout):
        deadline = time.monotonic() + timeout
        while text not in self.buf:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TestFailure(
                    f"timed out waiting for {text!r}; last output:\n{self.buf[-1500:]}"
                )
            ready, _, _ = select.select([self.proc.stdout], [], [], min(remaining, 0.5))
            if not ready:
                continue
            data = os.read(self.proc.stdout.fileno(), 4096)
            if not data:
                raise TestFailure(
                    f"QEMU exited while waiting for {text!r}; last output:\n{self.buf[-1500:]}"
                )
            self.buf += data.decode("utf-8", errors="replace")
        # Consume everything up to and including the match, so the next
        # expect() only sees output produced after this point.
        self.buf = self.buf[self.buf.index(text) + len(text):]

    def send(self, line):
        self.proc.stdin.write((line + "\n").encode())
        self.proc.stdin.flush()


def run_smoke_test(iso):
    qemu = os.environ.get("QEMU", "qemu-system-x86_64")
    accel = "kvm" if os.access("/dev/kvm", os.W_OK) else "tcg"
    cmd = [
        qemu, "-accel", accel, "-m", "512",
        "-cdrom", iso,
        "-display", "none", "-monitor", "none", "-serial", "stdio",
        "-no-reboot",
    ]
    proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT)
    try:
        con = Console(proc)

        print("boot: waiting for the Ember banner")
        con.expect("Welcome to Ember 0.1.0", BOOT_TIMEOUT)

        checks = [
            ("shell arithmetic", "echo MARK-$((6*7))", "MARK-42"),
            ("ember version", "ember version", "Ember 0.1.0"),
            ("ember info (kernel)", "ember info", "Kernel:"),
            ("ember info (memory)", "ember info", "Memory:"),
            ("unknown command fails cleanly", "ember nonsense 2>/dev/null; echo STATUS-$?",
             "STATUS-1"),
        ]
        for name, command, expected in checks:
            print(f"check: {name}")
            con.send(command)
            con.expect(expected, COMMAND_TIMEOUT)

        print("check: poweroff")
        con.send("poweroff")
        con.expect("Power down", COMMAND_TIMEOUT)
        try:
            code = proc.wait(timeout=COMMAND_TIMEOUT)
        except subprocess.TimeoutExpired:
            raise TestFailure("QEMU did not exit after poweroff")
        if code != 0:
            raise TestFailure(f"QEMU exited with status {code}")
    except TestFailure:
        proc.kill()
        proc.wait()
        raise
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()


def main():
    if len(sys.argv) != 2:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    try:
        run_smoke_test(sys.argv[1])
    except TestFailure as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        return 1
    print("PASS: Ember boots, runs commands and powers off cleanly")
    return 0


if __name__ == "__main__":
    sys.exit(main())
