#!/usr/bin/env python3
"""Convert a riscv-arch-test self-checking ELF into two $readmemh-format
hex files for this project's core: one for imem and one for dmem, both
32-bit words (matching imem_pipelined.sv's and, since 2026-10-18, dmem.sv's own
mem[] element width -- dmem.sv switched from a byte array to a word
array with byte-enable writes to let synthesis map it to real Block
RAM; see dmem.sv's own header).

Uses objcopy -O binary to extract exactly the sections link.ld placed in
each region (verified against I-add-00.elf's real section layout: all
three text sections are contiguous starting at 0, .data starts at
DMEM_ORIGIN) -- not a generic ELF loader, deliberately scoped to how
this specific link.ld lays things out.
"""
import subprocess
import sys

OBJCOPY = "riscv32-unknown-elf-objcopy"


def extract(elf_path, sections, out_path):
    cmd = [OBJCOPY, "-O", "binary"]
    for s in sections:
        cmd += [f"--only-section={s}"]
    cmd += [elf_path, out_path]
    subprocess.run(cmd, check=True)
    with open(out_path, "rb") as f:
        return f.read()


def write_word_hex(data: bytes, out_path: str):
    # Pad to a multiple of 4 bytes (a partial trailing word gets
    # zero-filled in the high bytes -- same as how an uninitialized
    # array position would read anyway).
    pad = (-len(data)) % 4
    data = data + b"\x00" * pad
    with open(out_path, "w") as f:
        for i in range(0, len(data), 4):
            b0, b1, b2, b3 = data[i], data[i + 1], data[i + 2], data[i + 3]
            word = (b3 << 24) | (b2 << 16) | (b1 << 8) | b0
            f.write(f"{word:08x}\n")


def main():
    if len(sys.argv) not in (4, 6):
        print(f"usage: {sys.argv[0]} <elf> <imem_hex_out> <dmem_hex_out> "
              f"[<imem_sections_csv> <dmem_sections_csv>]")
        print("  defaults match riscv-arch-test's own section names "
              "(.text.init,.text.rvtest,.text.rvmodel / .data) -- pass "
              "the last two args to override for a normal, non-ACT4 "
              "compiled program (e.g. .text / .rodata,.data,.sdata)")
        sys.exit(1)
    elf_path, imem_out, dmem_out = sys.argv[1:4]
    if len(sys.argv) == 6:
        imem_sections = sys.argv[4].split(",")
        dmem_sections = sys.argv[5].split(",")
    else:
        imem_sections = [".text.init", ".text.rvtest", ".text.rvmodel"]
        dmem_sections = [".data"]

    imem_bin = extract(elf_path, imem_sections, imem_out + ".bin")
    dmem_bin = extract(elf_path, dmem_sections, dmem_out + ".bin")

    write_word_hex(imem_bin, imem_out)
    write_word_hex(dmem_bin, dmem_out)
    print(f"imem: {len(imem_bin)} bytes -> {imem_out}")
    print(f"dmem: {len(dmem_bin)} bytes -> {dmem_out}")


if __name__ == "__main__":
    main()
