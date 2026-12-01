#!/usr/bin/env python3
"""Build the two static RV32 helpers used by the device scripts.

Outputs prebuilt/aglink_keep and prebuilt/aglink_poweroff using Homebrew LLVM.
The resulting ELFs are freestanding, statically addressed and relocation-free.
"""
import os
import struct
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
OUT_DIR = os.path.normpath(os.path.join(HERE, "..", "prebuilt"))
CLANG = os.environ.get("CLANG", "/opt/homebrew/opt/llvm/bin/clang")


def build_one(base: str) -> None:
    src = os.path.join(HERE, base + ".c")
    obj = os.path.join(HERE, base + ".o")
    out = os.path.join(OUT_DIR, base)

    if not os.path.isfile(CLANG):
        raise SystemExit(
            f"error: {CLANG} not found. Install with 'brew install llvm' "
            "or set CLANG=/path/to/clang"
        )

    subprocess.check_call([
        CLANG,
        "--target=riscv32-unknown-linux-gnu",
        "-march=rv32imac",
        "-mabi=ilp32",
        "-Os",
        "-mno-relax",
        "-ffreestanding",
        "-nostdlib",
        "-fno-builtin",
        "-fno-jump-tables",
        "-fno-stack-protector",
        "-fno-asynchronous-unwind-tables",
        "-fno-unwind-tables",
        "-c", src, "-o", obj,
    ])

    data = open(obj, "rb").read()
    assert data[:4] == b"\x7fELF" and data[4] == 1 and data[5] == 1, "expected ELF32 LE"
    e_shoff, = struct.unpack_from("<I", data, 32)
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", data, 46)

    shdrs = []
    for i in range(e_shnum):
        off = e_shoff + i * e_shentsize
        shdrs.append(struct.unpack_from("<IIIIIIIIII", data, off))

    shstr_off = shdrs[e_shstrndx][4]

    def shname(idx: int) -> str:
        end = data.find(b"\0", shstr_off + idx)
        return data[shstr_off + idx:end].decode()

    code = b""
    for sh in shdrs:
        name = shname(sh[0])
        sh_type, sh_offset, sh_size = sh[1], sh[4], sh[5]
        if sh_type in (4, 9) and sh_size > 0:
            raise SystemExit(f"ERROR: non-empty relocation section {name} ({sh_size} bytes)")
        if name == ".text.entry":
            code = data[sh_offset:sh_offset + sh_size]
        elif name.startswith((".rodata", ".data", ".bss")) and sh_size > 0:
            raise SystemExit(f"ERROR: unexpected non-empty section {name} ({sh_size} bytes)")
        elif name == ".text" and sh_size > 0:
            raise SystemExit(f"ERROR: unexpected code in .text ({sh_size} bytes); keep all code in .text.entry")

    if not code:
        raise SystemExit("ERROR: empty .text.entry")

    vbase = 0x00010000
    code_off = 0x80
    entry = vbase + code_off
    total = code_off + len(code)

    ehdr = struct.pack(
        "<16sHHIIIIIHHHHHH",
        b"\x7fELF\x01\x01\x01" + b"\0" * 9,
        2, 243, 1, entry, 52, 0, 0x1, 52, 32, 1, 0, 0, 0,
    )
    phdr = struct.pack(
        "<IIIIIIII",
        1, 0, vbase, vbase, total, total, 5, 0x1000,
    )
    pad = b"\0" * (code_off - len(ehdr) - len(phdr))
    blob = ehdr + phdr + pad + code

    os.makedirs(OUT_DIR, exist_ok=True)
    with open(out, "wb") as fh:
        fh.write(blob)
    os.chmod(out, 0o755)
    print(f"Built {out}: {len(blob)} bytes (code={len(code)} bytes, entry={hex(entry)})")


for target in (sys.argv[1:] or ["aglink_keep", "aglink_poweroff"]):
    build_one(target)
