#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
rvasm.py - small RV32I(+M) assembler for the dual-issue RISC-V project.

Unified memory model (same as the RTL, see rtl/soc_top.v):
    .text  ->  address 0x00000000 ...            (reset PC = 0)
    .data  ->  address DATA_BASE ... (default 0x00002000, option --data-base)
    One program image is written: <name>.hex ($readmemh format, one 32-bit word per line,
    word 0 = address 0). The last line "@<addr> 00000000" marks the end of the memory, so
    the simulator does not print a "not enough words" warning.
    Stack: the programs set sp themselves (top of the 64 KB memory = 0x00010000).

Usage:
    python3 tools/rvasm.py programs/fib.S -o programs/build/fib
        writes  fib.hex  fib.lst (listing)  fib.sym (symbols)

Supported
    * every RV32I instruction + the M extension, ecall/ebreak, fence
    * pseudo instructions: nop li la mv not neg seqz snez sltz sgtz j jal jr jalr
      ret call beqz bnez blez bgez bltz bgtz bgt ble bgtu bleu
    * directives: .text .data .word .half .byte .space/.zero .align .equ
      .ascii .asciz/.string .globl/.global (ignored)
    * expressions: numbers, labels, + - * << >> & | ~ ( ), %hi(x) %lo(x)
    * comments: '#', '//' and ';'
"""
import argparse
import os
import re
import sys

ABI = ["zero", "ra", "sp", "gp", "tp", "t0", "t1", "t2", "s0", "s1", "a0", "a1",
       "a2", "a3", "a4", "a5", "a6", "a7", "s2", "s3", "s4", "s5", "s6", "s7",
       "s8", "s9", "s10", "s11", "t3", "t4", "t5", "t6"]
REG = {"x%d" % i: i for i in range(32)}
REG.update({n: i for i, n in enumerate(ABI)})
REG["fp"] = 8

R_TYPE = {  # name: (funct7, funct3)
    "add": (0x00, 0), "sub": (0x20, 0), "sll": (0x00, 1), "slt": (0x00, 2),
    "sltu": (0x00, 3), "xor": (0x00, 4), "srl": (0x00, 5), "sra": (0x20, 5),
    "or": (0x00, 6), "and": (0x00, 7),
    "mul": (0x01, 0), "mulh": (0x01, 1), "mulhsu": (0x01, 2), "mulhu": (0x01, 3),
    "div": (0x01, 4), "divu": (0x01, 5), "rem": (0x01, 6), "remu": (0x01, 7),
}
I_ARITH = {"addi": 0, "slti": 2, "sltiu": 3, "xori": 4, "ori": 6, "andi": 7}
SHIFT_I = {"slli": (0x00, 1), "srli": (0x00, 5), "srai": (0x20, 5)}
LOADS = {"lb": 0, "lh": 1, "lw": 2, "lbu": 4, "lhu": 5}
STORES = {"sb": 0, "sh": 1, "sw": 2}
BRANCHES = {"beq": 0, "bne": 1, "blt": 4, "bge": 5, "bltu": 6, "bgeu": 7}

OP_LUI, OP_AUIPC, OP_JAL, OP_JALR = 0x37, 0x17, 0x6F, 0x67
OP_BRANCH, OP_LOAD, OP_STORE, OP_IMM, OP_REG = 0x63, 0x03, 0x23, 0x13, 0x33


class AsmError(Exception):
    pass


# ----------------------------------------------------------------- encoders
def enc_r(f7, rs2, rs1, f3, rd, op):
    return (f7 << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op


def enc_i(imm, rs1, f3, rd, op, ln=0):
    if not -2048 <= imm <= 2047:
        raise AsmError("line %d: 12-bit immediate out of range: %d" % (ln, imm))
    return ((imm & 0xFFF) << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op


def enc_s(imm, rs2, rs1, f3, op, ln=0):
    if not -2048 <= imm <= 2047:
        raise AsmError("line %d: store offset out of range: %d" % (ln, imm))
    return (((imm >> 5) & 0x7F) << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | ((imm & 0x1F) << 7) | op


def enc_b(imm, rs2, rs1, f3, op, ln=0):
    if imm & 1 or not -4096 <= imm <= 4094:
        raise AsmError("line %d: branch offset out of range / odd: %d" % (ln, imm))
    return (((imm >> 12) & 1) << 31) | (((imm >> 5) & 0x3F) << 25) | (rs2 << 20) | (rs1 << 15) | \
           (f3 << 12) | (((imm >> 1) & 0xF) << 8) | (((imm >> 11) & 1) << 7) | op


def enc_u(imm20, rd, op):
    return ((imm20 & 0xFFFFF) << 12) | (rd << 7) | op


def enc_j(imm, rd, op, ln=0):
    if imm & 1 or not -(1 << 20) <= imm <= (1 << 20) - 2:
        raise AsmError("line %d: jal offset out of range / odd: %d" % (ln, imm))
    return (((imm >> 20) & 1) << 31) | (((imm >> 1) & 0x3FF) << 21) | (((imm >> 11) & 1) << 20) | \
           (((imm >> 12) & 0xFF) << 12) | (rd << 7) | op


def hi20(v):
    return ((v + 0x800) >> 12) & 0xFFFFF


def lo12(v):
    lo = v & 0xFFF
    return lo - 4096 if lo >= 2048 else lo


# ---------------------------------------------------------------- utilities
def split_operands(s):
    out, depth, cur = [], 0, ""
    for ch in s:
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
        if ch == "," and depth == 0:
            out.append(cur.strip())
            cur = ""
        else:
            cur += ch
    if cur.strip():
        out.append(cur.strip())
    return out


def strip_comment(line):
    # remove comments but keep '#' / ';' / '//' inside string literals
    out, in_str, i = "", False, 0
    while i < len(line):
        ch = line[i]
        if ch == '"':
            in_str = not in_str
        if not in_str:
            if ch in "#;":
                break
            if line.startswith("//", i):
                break
        out += ch
        i += 1
    return out.strip()


class Statement:
    __slots__ = ("seg", "ln", "kind", "name", "ops", "size", "addr", "src", "nwords")

    def __init__(self, seg, ln, kind, name, ops, src):
        self.seg, self.ln, self.kind, self.name, self.ops, self.src = seg, ln, kind, name, ops, src
        self.size = 0
        self.addr = 0
        self.nwords = 0


class Assembler:
    def __init__(self):
        self.sym = {}
        self.stmts = []
        self.pc = {"text": 0, "data": 0}
        self.image = {"text": bytearray(), "data": bytearray()}
        self.listing = []

    # -------------------------------------------------------- expressions
    def eval(self, expr, ln, allow_undef=False):
        e = expr.strip()
        if not e:
            raise AsmError("line %d: empty expression" % ln)

        def hl(m):
            v = self.eval(m.group(2), ln, allow_undef) & 0xFFFFFFFF
            return str(hi20(v)) if m.group(1) == "hi" else str(lo12(v))

        prev = None
        while prev != e:
            prev = e
            e = re.sub(r"%(hi|lo)\(([^()]*)\)", hl, e)

        def sy(m):
            n = m.group(0)
            if n in self.sym:
                return str(self.sym[n])
            if allow_undef:
                raise KeyError(n)
            raise AsmError("line %d: undefined symbol '%s'" % (ln, n))

        e = re.sub(r"(?<![\w.$])[A-Za-z_.$][\w.$]*", sy, e)
        if not re.fullmatch(r"[0-9a-fA-FxXbB+\-*<>&|~()\s]*", e):
            raise AsmError("line %d: bad expression '%s'" % (ln, expr))
        try:
            return int(eval(e, {"__builtins__": {}}, {}))
        except Exception:
            raise AsmError("line %d: cannot evaluate '%s'" % (ln, expr))

    def reg(self, tok, ln):
        t = tok.strip().lower()
        if t not in REG:
            raise AsmError("line %d: unknown register '%s'" % (ln, tok))
        return REG[t]

    # ------------------------------------------------------------- pass 1
    def parse(self, text):
        seg = "text"
        for ln, raw in enumerate(text.splitlines(), 1):
            line = strip_comment(raw)
            while True:
                m = re.match(r"^([A-Za-z_.$][\w.$]*)\s*:\s*(.*)$", line)
                if not m:
                    break
                self.stmts.append(Statement(seg, ln, "label", m.group(1), [], raw))
                line = m.group(2).strip()
            if not line:
                continue
            m = re.match(r"^(\S+)\s*(.*)$", line)
            name, rest = m.group(1).lower(), m.group(2)
            if name == ".text":
                seg = "text"
                continue
            if name == ".data":
                seg = "data"
                continue
            if name.startswith("."):
                self.stmts.append(Statement(seg, ln, "dir", name, split_operands(rest) if name not in
                                            (".ascii", ".asciz", ".string") else [rest.strip()], raw))
            else:
                self.stmts.append(Statement(seg, ln, "ins", name, split_operands(rest), raw))

    def ins_words(self, st):
        """number of 32-bit words an instruction statement expands to (decided in pass 1)"""
        n, ops = st.name, st.ops
        if n == "li":
            try:
                v = self.eval(ops[1], st.ln, allow_undef=True) & 0xFFFFFFFF
            except KeyError:
                return 2
            sv = v - (1 << 32) if v & 0x80000000 else v
            if -2048 <= sv <= 2047:
                return 1
            return 1 if lo12(v) == 0 else 2
        if n == "la":
            return 2
        return 1

    def layout(self, data_base=0x2000):
        pc = {"text": 0, "data": data_base}
        for st in self.stmts:
            a = pc[st.seg]
            st.addr = a
            if st.kind == "label":
                self.sym[st.name] = a
                continue
            if st.kind == "dir":
                d, ops = st.name, st.ops
                if d == ".equ" or d == ".set":
                    self.sym[ops[0]] = self.eval(ops[1], st.ln)
                    continue
                if d in (".globl", ".global", ".type", ".size", ".section", ".option", ".attribute"):
                    continue
                if d == ".align" or d == ".balign" or d == ".p2align":
                    n = self.eval(ops[0], st.ln)
                    al = (1 << n) if d != ".balign" else n
                    st.size = (-a) % al
                elif d == ".word":
                    st.size = 4 * len(ops)
                elif d == ".half" or d == ".short":
                    st.size = 2 * len(ops)
                elif d == ".byte":
                    st.size = len(ops)
                elif d in (".space", ".zero", ".skip"):
                    st.size = self.eval(ops[0], st.ln)
                elif d in (".ascii", ".asciz", ".string"):
                    s = self.unquote(ops[0], st.ln)
                    st.size = len(s) + (0 if d == ".ascii" else 1)
                else:
                    raise AsmError("line %d: unknown directive %s" % (st.ln, d))
                pc[st.seg] += st.size
            else:
                if st.seg != "text":
                    raise AsmError("line %d: instruction in .data" % st.ln)
                st.nwords = self.ins_words(st)
                st.size = 4 * st.nwords
                pc[st.seg] += st.size
        self.pc = pc

    @staticmethod
    def unquote(s, ln):
        m = re.fullmatch(r'"(.*)"', s.strip())
        if not m:
            raise AsmError("line %d: string literal expected" % ln)
        return m.group(1).encode().decode("unicode_escape").encode("latin-1")

    # ------------------------------------------------------------- pass 2
    def mem_operand(self, op, ln):
        m = re.fullmatch(r"(.*)\(\s*([\w$.]+)\s*\)", op.strip())
        if not m:
            raise AsmError("line %d: expected imm(reg), got '%s'" % (ln, op))
        imm = self.eval(m.group(1), ln) if m.group(1).strip() else 0
        return imm, self.reg(m.group(2), ln)

    def encode(self, st):
        n, ops, ln, pc = st.name, st.ops, st.ln, st.addr
        E = lambda x: self.eval(x, ln)
        R = lambda x: self.reg(x, ln)

        def need(k):
            if len(ops) != k:
                raise AsmError("line %d: '%s' expects %d operands" % (ln, n, k))

        # ---- pseudo instructions ------------------------------------------------
        if n == "nop":
            return [enc_i(0, 0, 0, 0, OP_IMM)]
        if n == "li":
            need(2)
            rd, v = R(ops[0]), E(ops[1]) & 0xFFFFFFFF
            sv = v - (1 << 32) if v & 0x80000000 else v
            if st.nwords == 1:
                if -2048 <= sv <= 2047:
                    return [enc_i(sv, 0, 0, rd, OP_IMM, ln)]
                return [enc_u(hi20(v), rd, OP_LUI)]
            return [enc_u(hi20(v), rd, OP_LUI), enc_i(lo12(v), rd, 0, rd, OP_IMM, ln)]
        if n == "la":
            need(2)
            rd, v = R(ops[0]), E(ops[1]) & 0xFFFFFFFF
            return [enc_u(hi20(v), rd, OP_LUI), enc_i(lo12(v), rd, 0, rd, OP_IMM, ln)]
        if n == "mv":
            need(2)
            return [enc_i(0, R(ops[1]), 0, R(ops[0]), OP_IMM)]
        if n == "not":
            need(2)
            return [enc_i(-1, R(ops[1]), 4, R(ops[0]), OP_IMM)]
        if n == "neg":
            need(2)
            return [enc_r(0x20, R(ops[1]), 0, 0, R(ops[0]), OP_REG)]
        if n == "seqz":
            need(2)
            return [enc_i(1, R(ops[1]), 3, R(ops[0]), OP_IMM)]
        if n == "snez":
            need(2)
            return [enc_r(0, R(ops[1]), 0, 3, R(ops[0]), OP_REG)]
        if n == "sltz":
            need(2)
            return [enc_r(0, 0, R(ops[1]), 2, R(ops[0]), OP_REG)]
        if n == "sgtz":
            need(2)
            return [enc_r(0, R(ops[1]), 0, 2, R(ops[0]), OP_REG)]
        if n == "j":
            need(1)
            return [enc_j(E(ops[0]) - pc, 0, OP_JAL, ln)]
        if n == "call":
            need(1)
            return [enc_j(E(ops[0]) - pc, 1, OP_JAL, ln)]
        if n == "jr":
            need(1)
            return [enc_i(0, R(ops[0]), 0, 0, OP_JALR)]
        if n == "ret":
            return [enc_i(0, 1, 0, 0, OP_JALR)]
        if n in ("beqz", "bnez", "blez", "bgez", "bltz", "bgtz"):
            need(2)
            r, off = R(ops[0]), E(ops[1]) - pc
            return {
                "beqz": [enc_b(off, 0, r, 0, OP_BRANCH, ln)],
                "bnez": [enc_b(off, 0, r, 1, OP_BRANCH, ln)],
                "blez": [enc_b(off, r, 0, 5, OP_BRANCH, ln)],
                "bgez": [enc_b(off, 0, r, 5, OP_BRANCH, ln)],
                "bltz": [enc_b(off, 0, r, 4, OP_BRANCH, ln)],
                "bgtz": [enc_b(off, r, 0, 4, OP_BRANCH, ln)],
            }[n]
        if n in ("bgt", "ble", "bgtu", "bleu"):
            need(3)
            a, b, off = R(ops[0]), R(ops[1]), E(ops[2]) - pc
            f3 = {"bgt": 4, "ble": 5, "bgtu": 6, "bleu": 7}[n]
            return [enc_b(off, a, b, f3, OP_BRANCH, ln)]  # operands swapped
        # ---- base instructions --------------------------------------------------
        if n in R_TYPE:
            need(3)
            f7, f3 = R_TYPE[n]
            return [enc_r(f7, R(ops[2]), R(ops[1]), f3, R(ops[0]), OP_REG)]
        if n in I_ARITH:
            need(3)
            return [enc_i(E(ops[2]), R(ops[1]), I_ARITH[n], R(ops[0]), OP_IMM, ln)]
        if n in SHIFT_I:
            need(3)
            f7, f3 = SHIFT_I[n]
            sh = E(ops[2])
            if not 0 <= sh <= 31:
                raise AsmError("line %d: shift amount out of range" % ln)
            return [enc_r(f7, sh, R(ops[1]), f3, R(ops[0]), OP_IMM)]
        if n in LOADS:
            need(2)
            imm, rs1 = self.mem_operand(ops[1], ln)
            return [enc_i(imm, rs1, LOADS[n], R(ops[0]), OP_LOAD, ln)]
        if n in STORES:
            need(2)
            imm, rs1 = self.mem_operand(ops[1], ln)
            return [enc_s(imm, R(ops[0]), rs1, STORES[n], OP_STORE, ln)]
        if n in BRANCHES:
            need(3)
            return [enc_b(E(ops[2]) - pc, R(ops[1]), R(ops[0]), BRANCHES[n], OP_BRANCH, ln)]
        if n == "lui":
            need(2)
            return [enc_u(E(ops[1]), R(ops[0]), OP_LUI)]
        if n == "auipc":
            need(2)
            return [enc_u(E(ops[1]), R(ops[0]), OP_AUIPC)]
        if n == "jal":
            if len(ops) == 1:
                return [enc_j(E(ops[0]) - pc, 1, OP_JAL, ln)]
            need(2)
            return [enc_j(E(ops[1]) - pc, R(ops[0]), OP_JAL, ln)]
        if n == "jalr":
            if len(ops) == 1:
                return [enc_i(0, R(ops[0]), 0, 1, OP_JALR)]
            if len(ops) == 2:
                imm, rs1 = self.mem_operand(ops[1], ln)
                return [enc_i(imm, rs1, 0, R(ops[0]), OP_JALR, ln)]
            need(3)
            return [enc_i(E(ops[2]), R(ops[1]), 0, R(ops[0]), OP_JALR, ln)]
        if n == "fence.i":
            need(0)
            return [0x0000100F]
        if n == "ecall":
            return [0x00000073]
        if n == "ebreak":
            return [0x00100073]
        if n == "fence":
            return [0x0FF0000F]
        raise AsmError("line %d: unknown instruction '%s'" % (ln, n))

    def emit(self):
        buf = {"text": bytearray(), "data": bytearray()}
        for st in self.stmts:
            b = buf[st.seg]
            if st.kind == "label":
                continue
            if st.kind == "dir":
                d, ops = st.name, st.ops
                if d in (".equ", ".set", ".globl", ".global", ".type", ".size", ".section", ".option", ".attribute"):
                    continue
                if d in (".align", ".balign", ".p2align", ".space", ".zero", ".skip"):
                    b += bytes(st.size)
                elif d == ".word":
                    for o in ops:
                        b += (self.eval(o, st.ln) & 0xFFFFFFFF).to_bytes(4, "little")
                elif d in (".half", ".short"):
                    for o in ops:
                        b += (self.eval(o, st.ln) & 0xFFFF).to_bytes(2, "little")
                elif d == ".byte":
                    for o in ops:
                        b += bytes([self.eval(o, st.ln) & 0xFF])
                elif d in (".ascii", ".asciz", ".string"):
                    s = self.unquote(ops[0], st.ln)
                    b += s + (b"" if d == ".ascii" else b"\0")
                if len(b) - st.size != st.addr and d not in (".equ",):
                    pass
                continue
            words = self.encode(st)
            if len(words) != st.nwords:
                raise AsmError("line %d: internal size mismatch" % st.ln)
            for i, w in enumerate(words):
                self.listing.append((st.addr + 4 * i, w, st.src.strip() if i == 0 else "   (cont.)"))
                b += (w & 0xFFFFFFFF).to_bytes(4, "little")
        for k in buf:
            while len(buf[k]) % 4:
                buf[k] += b"\0"
            self.image[k] = buf[k]

    def words(self, seg):
        b = self.image[seg]
        return [int.from_bytes(b[i:i + 4], "little") for i in range(0, len(b), 4)]


def assemble_text(text, data_base=0x2000):
    a = Assembler()
    a.parse(text)
    a.layout(data_base)
    a.emit()
    a.data_base = data_base
    return a


def build_image(a):
    """unified memory image: .text at word 0, .data at data_base"""
    text = a.words("text")
    data = a.words("data")
    if not data:
        return list(text)
    base = a.data_base // 4
    if len(text) > base:
        raise AsmError(".text (%d bytes) overlaps .data at 0x%x - use --data-base" % (4 * len(text), a.data_base))
    return list(text) + [0] * (base - len(text)) + list(data)


def write_hex(path, words, mem_words=16384):
    """$readmemh image; '@last 00000000' at the end covers the whole memory range"""
    if len(words) > mem_words:
        raise AsmError("%s: %d words do not fit into a %d-word memory" % (path, len(words), mem_words))
    with open(path, "w") as f:
        for w in words:
            f.write("%08x\n" % (w & 0xFFFFFFFF))
        if len(words) < mem_words:
            f.write("@%x\n00000000\n" % (mem_words - 1))


def main():
    ap = argparse.ArgumentParser(description="RV32IM assembler (unified image: .text at 0, .data at --data-base)")
    ap.add_argument("source")
    ap.add_argument("-o", "--out", help="output prefix (default: source name without extension)")
    ap.add_argument("--data-base", type=lambda v: int(v, 0), default=0x2000, help="address of .data (default 0x2000)")
    ap.add_argument("--mem-words", type=int, default=16384, help="memory size in words (default 16384 = 64 KB)")
    args = ap.parse_args()
    prefix = args.out or os.path.splitext(args.source)[0]
    os.makedirs(os.path.dirname(os.path.abspath(prefix)), exist_ok=True)
    try:
        with open(args.source) as f:
            a = assemble_text(f.read(), args.data_base)
    except AsmError as e:
        print("rvasm: error:", e, file=sys.stderr)
        sys.exit(1)
    try:
        write_hex(prefix + ".hex", build_image(a), args.mem_words)
    except AsmError as e:
        print("rvasm: error:", e, file=sys.stderr)
        sys.exit(1)
    with open(prefix + ".lst", "w") as f:
        for addr, w, src in a.listing:
            f.write("%08x:  %08x   %s\n" % (addr, w, src))
    with open(prefix + ".sym", "w") as f:
        for k, v in sorted(a.sym.items(), key=lambda kv: kv[1]):
            f.write("%08x %s\n" % (v & 0xFFFFFFFF, k))
    print("rvasm: %s -> %d instruction words, %d data words at 0x%x" %
          (args.source, len(a.words("text")), len(a.words("data")), args.data_base))


if __name__ == "__main__":
    main()
