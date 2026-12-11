# Host side of the board: program the FPGA, load an application through the UART boot loader (fw/boot.c),
# and talk to it. Used by the experiment scripts; also a command line tool:
#   python host/ss.py [--port COM4] [--no-program] fw/base.bin X      program, load, send 'X', print the answer
import argparse
import os
import struct
import subprocess
import sys
import time

import serial

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
VIVADO = os.environ.get("VIVADO", r"C:\Xilinx\Vivado\2024.2\bin\vivado.bat")
BIT = os.path.join(ROOT, "build", "ss_top.bit")


def program(bit=BIT):
    r = subprocess.run([VIVADO, "-mode", "batch", "-nolog", "-nojournal", "-source",
                        os.path.join(ROOT, "program_fpga.tcl"), "-tclargs", bit],
                       capture_output=True, text=True, cwd=ROOT)
    if "PROGRAM_OK" not in r.stdout:
        sys.exit("programming failed:\n" + r.stdout[-2000:] + r.stderr[-2000:])


class Board:
    def __init__(self, port="COM4", timeout=5.0):
        self.sp = serial.Serial(port, 115200, timeout=0.05)
        self.timeout = timeout
        self.pending = b""                 # bytes read past the last token

    def close(self):
        self.sp.close()

    def read_until(self, token, timeout=None):
        """bytes up to and including token (bytes or str)"""
        if isinstance(token, str):
            token = token.encode()
        buf, self.pending = self.pending, b""
        deadline = time.time() + (timeout or self.timeout)
        while True:
            i = buf.find(token)
            if i >= 0:
                self.pending = buf[i + len(token):]
                return buf[:i + len(token)]
            if time.time() >= deadline:
                break
            buf += self.sp.read(4096)
        self.pending = buf
        raise TimeoutError(f"no {token!r} from the board within {timeout or self.timeout} s; got {buf[-200:]!r}")

    def read_exact(self, n, timeout=None):
        buf, self.pending = self.pending, b""
        deadline = time.time() + (timeout or self.timeout)
        while len(buf) < n and time.time() < deadline:
            buf += self.sp.read(n - len(buf))
        if len(buf) > n:
            buf, self.pending = buf[:n], buf[n:]
        if len(buf) < n:
            raise TimeoutError(f"{len(buf)} of {n} bytes from the board")
        return buf

    def load(self, app_bin):
        """send an application to the boot loader, which printed BOOT after programming or after the last image"""
        app = open(app_bin, "rb").read()
        self.sp.reset_input_buffer()
        self.pending = b""
        time.sleep(0.3)                    # the BOOT of the fresh loader arrived before the port was opened
        self.sp.write(struct.pack("<I", len(app)) + app + struct.pack("<I", sum(app) & 0xFFFFFFFF))
        out = self.read_until(b"READY\r\n", timeout=10 + len(app) / 10000)
        if b"RUN" not in out:
            raise RuntimeError(f"boot loader refused the image: {out!r}")
        return out.decode(errors="replace")

    def cmd(self, c, payload=b"", until=b"READY\r\n", timeout=None):
        """send a one-letter command (and its payload), return the answer up to the next READY"""
        self.sp.write(c.encode() + payload)
        out = self.read_until(until, timeout)
        return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("app")
    ap.add_argument("commands", nargs="*")
    ap.add_argument("--port", default="COM4")
    ap.add_argument("--no-program", action="store_true")
    a = ap.parse_args()
    if not a.no_program:
        program()
    b = Board(a.port)
    try:
        print(b.load(a.app), end="")
        for c in a.commands:
            print(b.cmd(c).decode(errors="replace"), end="")
    finally:
        b.close()


if __name__ == "__main__":
    main()
