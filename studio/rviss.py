#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
rviss.py - golden-reference RV32I(+M) instruction-set simulator (one instruction per step).

It is independent of the RTL (it executes one instruction per step, no pipeline) and it uses the
same architectural rules as the RTL:
    * unified memory: one program image (code + data) from address 0, `mem_words` 32-bit words,
      the word index wraps (address bits above the memory size are ignored)
    * the program must not modify its own code (the RTL has no FENCE.I / cache coherence)
    * LW/SW ignore addr[1:0], LH/LHU/SH ignore addr[0]  (the programs use aligned accesses)
    * unknown / unsupported encodings (incl. CSR instructions and the zero word) execute as NOP
    * ECALL / EBREAK halt the machine (the halting instruction itself retires)

Output files (same text formats are written by tb/tb_soc.v, so they can be compared with diff):
    <prefix>.ret    one line per retired instruction:   PC(hex8) RD(dec, 0 = no write) VALUE(hex8)
    <prefix>.st     one line per store:                 ADDR(hex8) SIZE(1|2|4) VALUE(hex8, masked to size)
    <prefix>.final  x0..x31 and every non-zero memory word (word index, value)
"""
import argparse
import sys

M32 = 0xFFFFFFFF
NOP = 0x00000013


def s32(v):
    v &= M32
    return v - (1 << 32) if v & 0x80000000 else v


def sx(v, bits):
    v &= (1 << bits) - 1
    return v - (1 << bits) if v >> (bits - 1) else v


def read_hex(path, fill=0):
    """read a $readmemh style file (plain words, optional @word-address lines)"""
    words, pos = [], 0
    with open(path) as f:
        for line in f:
            line = line.split("//")[0].split("#")[0].strip()
            if not line:
                continue
            for tok in line.split():
                if tok.startswith("@"):
                    pos = int(tok[1:], 16)
                    continue
                while len(words) <= pos:
                    words.append(fill)
                words[pos] = int(tok, 16) & M32
                pos += 1
    return words


class ISS:
    def __init__(self, image, mem_words=16384, has_m=True):
        self.dsize = mem_words * 4
        assert self.dsize & (self.dsize - 1) == 0, "mem_words must be a power of two"
        self.dmem = bytearray(self.dsize)
        for i, w in enumerate((image or [])[:mem_words]):
            self.dmem[4 * i:4 * i + 4] = (w & M32).to_bytes(4, "little")
        self.x = [0] * 32
        self.pc = 0
        self.has_m = has_m
        self.ret = []
        self.st = []
        self.halted = False
        self.n = 0
        self.illegal = 0
        self.dual_ok = None

    # ---------------------------------------------------------------- memory
    def _word_off(self, addr):
        return (addr & ~3) & (self.dsize - 1)

    def _rd_word(self, addr):
        o = self._word_off(addr)
        return int.from_bytes(self.dmem[o:o + 4], "little")

    def load(self, addr, f3):
        w = self._rd_word(addr)
        if f3 == 0:
            return sx(w >> ((addr & 3) * 8), 8) & M32
        if f3 == 1:
            return sx(w >> ((addr & 2) * 8), 16) & M32
        if f3 == 2:
            return w
        if f3 == 4:
            return (w >> ((addr & 3) * 8)) & 0xFF
        if f3 == 5:
            return (w >> ((addr & 2) * 8)) & 0xFFFF
        raise ValueError("bad load funct3")

    def store(self, addr, f3, val):
        o = self._word_off(addr)
        if f3 == 0:
            o += addr & 3
            self.dmem[o] = val & 0xFF
            self.st.append((addr & M32, 1, val & 0xFF))
        elif f3 == 1:
            o += addr & 2
            self.dmem[o:o + 2] = (val & 0xFFFF).to_bytes(2, "little")
            self.st.append((addr & ~1 & M32, 2, val & 0xFFFF))
        else:
            self.dmem[o:o + 4] = (val & M32).to_bytes(4, "little")
            self.st.append((addr & ~3 & M32, 4, val & M32))

    # ------------------------------------------------------------- M extension
    @staticmethod
    def muldiv(f3, a, b):
        sa, sb = s32(a), s32(b)
        if f3 == 0:
            return (a * b) & M32
        if f3 == 1:
            return ((sa * sb) >> 32) & M32
        if f3 == 2:
            return ((sa * b) >> 32) & M32
        if f3 == 3:
            return ((a * b) >> 32) & M32
        if f3 == 4:  # DIV
            if b == 0:
                return M32
            if sa == -(1 << 31) and sb == -1:
                return a
            q = abs(sa) // abs(sb)
            if (sa < 0) != (sb < 0):
                q = -q
            return q & M32
        if f3 == 5:  # DIVU
            return M32 if b == 0 else (a // b) & M32
        if f3 == 6:  # REM
            if b == 0:
                return a
            if sa == -(1 << 31) and sb == -1:
                return 0
            q = abs(sa) // abs(sb)
            if (sa < 0) != (sb < 0):
                q = -q
            return (sa - q * sb) & M32
        return a if b == 0 else (a % b) & M32  # REMU

    # ------------------------------------------------------------------- step
    def step(self):
        pc = self.pc
        inst = self._rd_word(pc)
        op = inst & 0x7F
        rd = (inst >> 7) & 31
        f3 = (inst >> 12) & 7
        rs1 = (inst >> 15) & 31
        rs2 = (inst >> 20) & 31
        f7 = (inst >> 25) & 0x7F
        x = self.x
        a, b = x[rs1], x[rs2]
        imm_i = sx(inst >> 20, 12)
        imm_s = sx(((inst >> 25) << 5) | ((inst >> 7) & 31), 12)
        imm_b = sx(((inst >> 31) << 12) | (((inst >> 7) & 1) << 11) | (((inst >> 25) & 0x3F) << 5) |
                   (((inst >> 8) & 0xF) << 1), 13)
        imm_u = inst & 0xFFFFF000
        imm_j = sx(((inst >> 31) << 20) | (((inst >> 12) & 0xFF) << 12) | (((inst >> 20) & 1) << 11) |
                   (((inst >> 21) & 0x3FF) << 1), 21)
        npc = (pc + 4) & M32
        wr = None   # value written to rd (None = no register write)
        halt = False

        if op == 0x37:                                  # LUI
            wr = imm_u
        elif op == 0x17:                                # AUIPC
            wr = (pc + imm_u) & M32
        elif op == 0x6F:                                # JAL
            wr = npc
            npc = (pc + imm_j) & M32
        elif op == 0x67 and f3 == 0:                    # JALR
            wr = npc
            npc = (a + imm_i) & M32 & ~1
        elif op == 0x63 and f3 in (0, 1, 4, 5, 6, 7):   # BRANCH
            t = {0: a == b, 1: a != b, 4: s32(a) < s32(b), 5: s32(a) >= s32(b),
                 6: a < b, 7: a >= b}[f3]
            if t:
                npc = (pc + imm_b) & M32
        elif op == 0x03 and f3 in (0, 1, 2, 4, 5):      # LOAD
            wr = self.load((a + imm_i) & M32, f3)
        elif op == 0x23 and f3 in (0, 1, 2):            # STORE
            self.store((a + imm_s) & M32, f3, b)
        elif op == 0x13:                                # OP-IMM
            sh = rs2
            if f3 == 0:
                wr = (a + imm_i) & M32
            elif f3 == 2:
                wr = 1 if s32(a) < imm_i else 0
            elif f3 == 3:
                wr = 1 if a < (imm_i & M32) else 0
            elif f3 == 4:
                wr = a ^ (imm_i & M32)
            elif f3 == 6:
                wr = a | (imm_i & M32)
            elif f3 == 7:
                wr = a & (imm_i & M32)
            elif f3 == 1 and f7 == 0:
                wr = (a << sh) & M32
            elif f3 == 5 and f7 == 0:
                wr = a >> sh
            elif f3 == 5 and f7 == 0x20:
                wr = (s32(a) >> sh) & M32
            else:
                self.illegal += 1
        elif op == 0x33:                                # OP
            if f7 == 0x01 and self.has_m:
                wr = self.muldiv(f3, a, b)
            elif f7 == 0x00 and f3 == 0:
                wr = (a + b) & M32
            elif f7 == 0x20 and f3 == 0:
                wr = (a - b) & M32
            elif f7 == 0x00 and f3 == 1:
                wr = (a << (b & 31)) & M32
            elif f7 == 0x00 and f3 == 2:
                wr = 1 if s32(a) < s32(b) else 0
            elif f7 == 0x00 and f3 == 3:
                wr = 1 if a < b else 0
            elif f7 == 0x00 and f3 == 4:
                wr = a ^ b
            elif f7 == 0x00 and f3 == 5:
                wr = a >> (b & 31)
            elif f7 == 0x20 and f3 == 5:
                wr = (s32(a) >> (b & 31)) & M32
            elif f7 == 0x00 and f3 == 6:
                wr = a | b
            elif f7 == 0x00 and f3 == 7:
                wr = a & b
            else:
                self.illegal += 1
        elif op == 0x0F:                                # FENCE / FENCE.I -> NOP
            pass
        elif op == 0x73 and f3 == 0 and rd == 0 and rs1 == 0 and (inst >> 20) in (0, 1):
            halt = True                                 # ECALL / EBREAK
        else:
            self.illegal += 1                           # illegal / CSR -> NOP

        if wr is not None and rd != 0:
            x[rd] = wr & M32
            self.ret.append((pc, rd, wr & M32))
        else:
            self.ret.append((pc, 0, 0))
        self.n += 1
        if halt:
            self.halted = True
        else:
            self.pc = npc

    def run(self, max_instr=2_000_000):
        while not self.halted and self.n < max_instr:
            self.step()
        return self.halted

    # ---------------------------------------------------------------- outputs
    def write_logs(self, prefix):
        with open(prefix + ".ret", "w") as f:
            for pc, rd, v in self.ret:
                f.write("%08x %d %08x\n" % (pc, rd, v))
        with open(prefix + ".st", "w") as f:
            for a, s, v in self.st:
                f.write("%08x %d %08x\n" % (a, s, v))
        with open(prefix + ".final", "w") as f:
            for i in range(32):
                f.write("x%d %08x\n" % (i, self.x[i]))
            for i in range(self.dsize // 4):
                w = int.from_bytes(self.dmem[4 * i:4 * i + 4], "little")
                if w:
                    f.write("mem %04x %08x\n" % (i, w))


def main():
    ap = argparse.ArgumentParser(description="RV32IM golden-reference ISS (unified memory)")
    ap.add_argument("image_hex", help="program image ($readmemh format)")
    ap.add_argument("--mem-words", type=int, default=16384)
    ap.add_argument("--max", type=int, default=2_000_000, help="max instructions")
    ap.add_argument("--no-m", action="store_true", help="treat M extension as illegal")
    ap.add_argument("-o", "--out", required=True, help="output prefix")
    ap.add_argument("--trace", action="store_true", help="print retire trace")
    args = ap.parse_args()
    iss = ISS(read_hex(args.image_hex), args.mem_words, has_m=not args.no_m)
    ok = iss.run(args.max)
    iss.write_logs(args.out)
    if args.trace:
        for pc, rd, v in iss.ret:
            print("%08x  x%-2d <= %08x" % (pc, rd, v))
    print("rviss: %s after %d instructions (illegal/NOP-executed: %d)" %
          ("halted" if ok else "NOT HALTED (max instructions)", iss.n, iss.illegal))
    sys.exit(0 if ok else 2)


if __name__ == "__main__":
    main()
