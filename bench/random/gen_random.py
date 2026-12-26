#!/usr/bin/env python3
"""Generate a random RV32I test program for golden-model co-simulation.

  gen_random.py <seed> <n_blocks> <out.S>

Each program is guaranteed to terminate and to stay inside this
project's memory map, and is built to stress the pipeline:

  * register pool x3-x15 for all random results -- small, so most
    instructions depend on a recent one (forwarding, load-use stalls);
  * loads/stores of every size via x31 (data region middle, 0x80800) into a 4KB
    region with random initial contents, including within-word
    misaligned halfword offsets but never the word-crossing case (which
    this core deliberately doesn't perform; see CLAUDE.md);
  * forward branches of every kind (they skip random code);
  * bounded loops (x30 counter; backward branch, so the static predictor
    and its mispredict path both get exercised);
  * direct calls (jal x1 -> function -> ret, so the return-address stack
    is exercised) and indirect calls (auipc/addi into x29, jalr);
  * lui/auipc with random immediates;
  * with RANDOM_EXT containing "mul" (needs -march=rv32im): MUL/MULH/
    MULHSU/MULHU, and multiply chains whose product the very next
    instruction consumes (ALU op, multiply, store data or branch compare:
    the multiply's one-cycle stall). Without it the output for a given
    seed is exactly what it always was;
  * with RANDOM_EXT containing "div": DIV/DIVU/REM/REMU, including divide
    by zero and by -1 (x0 and a register just set to -1 as divisor),
    divides whose result the next instruction uses, and divides fed by a
    load just before. Divides in code a taken forward branch skips are
    killed on the wrong path;
  * with RANDOM_EXT containing "jump": what trains and fools the branch
    predictors -- calls nested up to 7 deep (more than the return stack
    holds), functions that return past the call, loops around branches whose
    direction follows a random bit pattern, calls in loops, and the
    functions placed above 8KB. Needs "mul" too.

Reserved: x1 (ra), x29 (indirect target), x30 (loop counter), x31 (data
region pointer). Termination: the halt word 0xC001C0DE at 0x8FFF8, then
self_loop_pass (Sail stops there; the core's testbench watches the
halt word).
"""
import os
import random
import sys

seed, n_blocks, out = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
rng = random.Random(seed)
POOL = [f"x{i}" for i in range(3, 16)]
SRC = POOL + ["x0"]
DATA_BYTES = 4096
lines = []
label_id = 0
EXT = os.environ.get("RANDOM_EXT", "").split(",")
MUL_OPS = ["mul", "mulh", "mulhsu", "mulhu"]
DIV_OPS = ["div", "divu", "rem", "remu"]


def new_label(prefix="L"):
    global label_id
    label_id += 1
    return f"{prefix}{label_id}"


def rd():
    return rng.choice(POOL)


def rs():
    return rng.choice(SRC)


def imm12():
    return rng.choice([0, 1, -1, 2047, -2048, rng.randint(-2048, 2047), rng.randint(-16, 16)])


def mem_offset(size, misaligned_ok):
    """Offset from x31 inside the data region, never crossing a word.
    x31 points at the region's middle (0x80800), so the signed 12-bit
    offsets -2048..2047 cover all 4KB."""
    base = rng.randrange(0, DATA_BYTES - 4, 4) - DATA_BYTES // 2
    if size == 1:
        return base + rng.randrange(4)
    if size == 2:
        return base + (rng.choice([0, 1, 2]) if misaligned_ok else rng.choice([0, 2]))
    return base


def mul_chain():
    """A multiply whose product the very next instruction consumes."""
    d = rd()
    first = f"{rng.choice(MUL_OPS)} {d}, {rs()}, {rs()}"
    use = rng.choice(["alu", "mul", "store"])
    if use == "alu":
        op = rng.choice(["add", "sub", "xor", "sltu", "sra"])
        return [first, f"{op} {rd()}, {d}, {rs()}"]
    if use == "mul":
        return [first, f"{rng.choice(MUL_OPS)} {rd()}, {rs()}, {d}"]
    op, size = rng.choice([("sb", 1), ("sh", 2), ("sw", 4)])
    return [first, f"{op} {d}, {mem_offset(size, True)}(x31)"]


def div_block():
    """A divide with a special or dependent context."""
    d, op = rd(), rng.choice(DIV_OPS)
    kind = rng.choice(["plain", "zero", "minus1", "use", "load"])
    if kind == "zero":
        return [f"{op} {d}, {rs()}, x0"]
    if kind == "minus1":
        m = rd()
        return [f"addi {m}, x0, -1", f"{op} {d}, {rs()}, {m}"]
    if kind == "use":
        return [f"{op} {d}, {rs()}, {rs()}", f"{rng.choice(['add', 'xor', 'sltu'])} {rd()}, {d}, {rs()}"]
    if kind == "load":
        t = rd()
        return [f"lw {t}, {mem_offset(4, False)}(x31)", f"{op} {d}, {t}, {rs()}"]
    return [f"{op} {d}, {rs()}, {rs()}"]


def straight_op():
    """One random non-control instruction."""
    if "div" in EXT and rng.random() < 0.06:
        return "\n    ".join(div_block())
    if "mul" in EXT:
        kind = rng.choices(["r", "i", "shift", "u", "load", "store", "mul", "mulchain"],
                           [30, 25, 10, 5, 15, 15, 12, 6])[0]
        if kind == "mul":
            return f"{rng.choice(MUL_OPS)} {rd()}, {rs()}, {rs()}"
        if kind == "mulchain":
            return "\n    ".join(mul_chain())
    else:
        kind = rng.choices(["r", "i", "shift", "u", "load", "store"], [30, 25, 10, 5, 15, 15])[0]
    if kind == "r":
        op = rng.choice(["add", "sub", "sll", "slt", "sltu", "xor", "srl", "sra", "or", "and"])
        return f"{op} {rd()}, {rs()}, {rs()}"
    if kind == "i":
        op = rng.choice(["addi", "slti", "sltiu", "xori", "ori", "andi"])
        return f"{op} {rd()}, {rs()}, {imm12()}"
    if kind == "shift":
        op = rng.choice(["slli", "srli", "srai"])
        return f"{op} {rd()}, {rs()}, {rng.choice([0, 1, 31, rng.randint(0, 31)])}"
    if kind == "u":
        op = rng.choice(["lui", "auipc"])
        return f"{op} {rd()}, {rng.choice([0, 1, 0xFFFFF, rng.randint(0, 0xFFFFF)])}"
    if kind == "load":
        op, size = rng.choice([("lb", 1), ("lbu", 1), ("lh", 2), ("lhu", 2), ("lw", 4)])
        return f"{op} {rd()}, {mem_offset(size, True)}(x31)"
    op, size = rng.choice([("sb", 1), ("sh", 2), ("sw", 4)])
    return f"{op} {rs()}, {mem_offset(size, True)}(x31)"


def straight(n):
    return [straight_op() for _ in range(n)]


def forward_branch_block():
    op = rng.choice(["beq", "bne", "blt", "bge", "bltu", "bgeu"])
    skip = new_label()
    if "mul" in EXT and rng.random() < 0.3:
        # The branch compares a product made by the instruction before it.
        d = rd()
        return ([f"{rng.choice(MUL_OPS)} {d}, {rs()}, {rs()}", f"{op} {d}, {rs()}, {skip}"] +
                straight(rng.randint(1, 6)) + [f"{skip}:"])
    return [f"{op} {rs()}, {rs()}, {skip}"] + straight(rng.randint(1, 6)) + [f"{skip}:"]


def loop_block():
    top = new_label("loop")
    body = []
    for _ in range(rng.randint(2, 8)):
        body += forward_branch_block() if rng.random() < 0.2 else straight(1)
    return ([f"li x30, {rng.randint(1, 5)}", f"{top}:"] + body +
            ["addi x30, x30, -1", f"bnez x30, {top}"])


functions = []


def call_block():
    name = new_label("func")
    functions.append([f"{name}:"] + straight(rng.randint(1, 8)) + ["ret"])
    if rng.random() < 0.3:      # indirect call: computed target, not RAS-predicted
        return [f"la x29, {name}", "jalr x1, 0(x29)"]
    return [f"jal x1, {name}"]


def nested_calls():
    """A chain of calls 2-7 deep; x16-x22 keep the return addresses. A
    function may return one instruction further than it was called from."""
    names = [new_label("nest") for _ in range(rng.randint(2, 7))]
    for d, name in enumerate(names):
        f = [f"{name}:", f"mv x{16 + d}, x1"] + straight(rng.randint(0, 3))
        if d + 1 < len(names):
            f += [f"jal x1, {names[d + 1]}"] + straight(rng.randint(1, 3))
        skip = rng.random() < 0.25
        f += [f"addi x1, x{16 + d}, {4 if skip else 0}"] + straight(rng.randint(0, 2))
        functions.append(f + ["ret"])
    return [f"jal x1, {names[0]}", f"addi {rd()}, {rs()}, 1"]


def clash(bit):
    """A branch that waits for its operand, a jump right behind it, and
    another jump 32 bytes on, which takes the branch's place in an 8-entry
    target memory: fetch knows the second jump but not the first."""
    a, b, c = new_label("ca"), new_label("cb"), new_label("cc")
    op = lambda: f"addi {rd()}, {rs()}, {imm12()}"
    return (bit + ["mul x24, x24, x24", f"{rng.choice(['bnez', 'beqz'])} x24, {a}", f"j {b}", op(), f"{a}:", op(), op(),
            f"{b}:", op(), op(), op(), f"j {c}", op(), f"{c}:"])


def pattern_loop():
    """8-24 rounds over branches (either way, or a jump) steered by a random
    pattern in x23; sometimes calls inside."""
    top, body = new_label("pat"), []
    for _ in range(rng.randint(1, 4)):
        t = rng.choice(["fwd", "fwd", "back", "jump", "call", "clash"])
        skip = new_label()
        bit = [f"srli x24, x23, {rng.randint(0, 7)}", "andi x24, x24, 1"]
        if t == "fwd":
            body += bit + [f"{rng.choice(['bnez', 'beqz'])} x24, {skip}"] + straight(rng.randint(1, 3)) + [f"{skip}:"]
        elif t == "back":     # at most one extra round of its own
            body += [f"{skip}:"] + straight(1) + ["andi x24, x23, 1", "xor x23, x23, x24", f"bnez x24, {skip}"]
        elif t == "clash":
            body += clash(bit)
        elif t == "jump":
            body += [f"j {skip}"] + straight(rng.randint(1, 2)) + [f"{skip}:"]
        else:
            body += nested_calls() if rng.random() < 0.3 else call_block()
    pattern = rng.choice([0x55555555, 0x33333333, 0xFFFF0000, 0x77777777, rng.randint(0, 2**32 - 1)])
    return ([f"li x23, {pattern:#x}", f"li x30, {rng.randint(8, 24)}", f"{top}:"] + body +
            ["srli x25, x23, 1", "slli x23, x23, 31", "or x23, x23, x25", "addi x30, x30, -1", f"bnez x30, {top}"])


body = []
for _ in range(n_blocks):
    if "jump" in EXT and rng.random() < 0.3:
        body += nested_calls() if rng.random() < 0.4 else pattern_loop()
        continue
    kind = rng.choices(["straight", "fwd", "loop", "call"], [45, 25, 15, 15])[0]
    if kind == "straight":
        body += straight(rng.randint(1, 10))
    elif kind == "fwd":
        body += forward_branch_block()
    elif kind == "loop":
        body += loop_block()
    else:
        body += call_block()

prog = [f"# random RV32I program, seed {seed}", ".section .text", ".globl _start", "_start:",
        "li x31, 0x80800"]
# Start from known values (the core's registers reset to 0; Sail's too).
prog += [f"li {r}, {rng.randint(-2**31, 2**31 - 1)}" for r in POOL]
prog += body
prog += ["li x28, 0xC001C0DE", "li x27, 0x8FFF8", "sw x28, 0(x27)",
         "self_loop_pass:", "j self_loop_pass"]
if "jump" in EXT:
    prog += [".balign 8192"]
for f in functions:
    prog += f
prog += [".section .data"] + [f".word {rng.randint(0, 2**32 - 1):#010x}" for _ in range(DATA_BYTES // 4)]
open(out, "w").write("\n".join(prog) + "\n")
