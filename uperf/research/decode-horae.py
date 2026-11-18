#!/usr/bin/env python3
"""Reproduce the stock Horae config extraction; offline research, not runtime.

Usage: decode-horae.py /path/to/extracted/horae input.conf output.json
Requires Python's standard library and openssl. Only this audited executable
is accepted: the key offset is an ELF-build-specific implementation detail.
"""
import hashlib
import json
from pathlib import Path
import struct
import subprocess
import sys


def main():
    if len(sys.argv) != 4:
        raise SystemExit(__doc__)
    binary, source, destination = map(Path, sys.argv[1:])
    executable = binary.read_bytes()
    expected = "a607c1910ccb831873bae5f7e3ae28bddd793a8fd336ff934bf15d1c1cc120e8"
    if hashlib.sha256(executable).hexdigest() != expected:
        raise SystemExit("Unaudited Horae executable: refusing the build-specific offset")
    ciphertext = source.read_bytes()
    if not ciphertext or len(ciphertext) % 16:
        raise SystemExit("Config is not a nonempty AES block sequence")
    # ELF 0x1e410 loads 16 bytes at .rodata 0xfcc0; 0x1e440 sets
    # AES-128, 0x1e450 clears IV, 0x1e4b0 decrypts CBC without PKCS#7.
    result = subprocess.run(
        ["openssl", "enc", "-d", "-aes-128-cbc", "-nopad", "-K",
         executable[0xfcc0:0xfcd0].hex(), "-iv", "00" * 16],
        input=ciphertext, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        check=True,
    ).stdout
    length, = struct.unpack_from("<I", result)
    if not 0 <= len(result) - length - 4 <= 16 or result[4:5] != b"{":
        raise SystemExit("Invalid Horae length/JSON envelope")
    data = json.loads(result[4:4 + length])
    destination.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n")
    print(f"Decoded {length} JSON bytes; config_version={data.get('config_version')}")


if __name__ == "__main__":
    main()
