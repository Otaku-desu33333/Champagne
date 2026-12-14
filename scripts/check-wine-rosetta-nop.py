#!/usr/bin/env python3
"""Check a Wine runtime for Rosetta's register-form x86 NOP fault."""

import argparse
import os
from pathlib import Path
import struct
import subprocess
import tempfile


def write_probe(path: Path, instruction: bytes) -> None:
    """Write an x86-64 PE whose entry point runs one instruction and returns zero."""
    code = instruction + b"\x31\xc0\xc3"  # xor eax, eax; ret
    image = bytearray(1024)
    image[:2] = b"MZ"
    struct.pack_into("<I", image, 60, 128)
    image[128:132] = b"PE\0\0"
    struct.pack_into("<HHIIIHH", image, 132, 0x8664, 1, 0, 0, 0, 240, 0x23)
    struct.pack_into(
        "<HBBIIIIIQIIHHHHHHIIIIHHQQQQII",
        image, 152, 0x20B, 1, 0, 512, 0, 0, 4096, 4096, 0x140000000,
        4096, 512, 6, 0, 0, 0, 6, 0, 0, 8192, 512, 0, 3, 0x100,
        1048576, 4096, 1048576, 4096, 0, 16,
    )
    struct.pack_into(
        "<8sIIIIIIHHI", image, 392, b".text", len(code), 4096, 512, 512,
        0, 0, 0, 0, 0x60000020,
    )
    image[512:512 + len(code)] = code
    path.write_bytes(image)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("wine64", type=Path, help="path to the runtime's wine64")
    args = parser.parse_args()
    wine = args.wine64.absolute()
    server = wine.with_name("wineserver")
    if not all(os.access(binary, os.X_OK) for binary in (wine, server)):
        parser.error("wine64 and its adjacent wineserver must be executable")

    with tempfile.TemporaryDirectory(prefix="champagne-nop-") as temporary:
        root = Path(temporary)
        env = dict(
            os.environ,
            WINEPREFIX=str(root / "prefix"),
            WINEDLLOVERRIDES="mscoree,mshtml,winedbg.exe=",
            WINEDEBUG="-all,err+all,+seh",
        )
        try:
            for name, instruction, should_fault in (
                ("single-byte NOP", b"\x90", False),
                ("memory NOP", b"\x0f\x1f\x00", False),
                ("invalid-opcode control", b"\x0f\x0b", True),
                ("register NOP", b"\x0f\x1f\xc1", False),
            ):
                executable = root / (name.replace(" ", "-") + ".exe")
                write_probe(executable, instruction)
                result = subprocess.run(
                    [wine, executable], env=env, capture_output=True, timeout=90
                )
                illegal_instruction = result.returncode != 0 and b"code=c000001d" in result.stderr
                if should_fault and illegal_instruction:
                    print(f"{name}: Wine raised EXCEPTION_ILLEGAL_INSTRUCTION as expected")
                    continue
                if not should_fault and result.returncode == 0:
                    print(f"{name}: passed")
                    continue
                if not should_fault and illegal_instruction:
                    print(f"{name}: failed with EXCEPTION_ILLEGAL_INSTRUCTION")
                    return 1
                if should_fault and result.returncode == 0:
                    print(f"{name}: failed because the instruction did not raise an exception")
                    return 1
                print(f"{name}: inconclusive (Wine exit {result.returncode})")
                return 2
        except subprocess.TimeoutExpired:
            print("Probe inconclusive: Wine timed out")
            return 2
        finally:
            subprocess.run([server, "-k"], env=env, capture_output=True, timeout=10)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
