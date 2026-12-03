#!/usr/bin/env python3
"""patch_auto.py —— 按字节特征自动定位并打补丁（换版本偏移变了也能用）

三处：
  ① `31 c0 49 39 de 0f 94 c0`（xor eax,eax; cmp r14,rbx; sete al）→ 末 3 字节改 `b0 00 90`
  ② lea -> "active" 紧跟 `48 0f 44 f0`（cmove rsi,rax）        → 改 4×nop
  ③ `0f 91 c0 5b 41 5e 41 5f c3`（setno al; pop…; ret）         → 首 3 字节改 `b0 01 90`

用法: python3 patch_auto.py 输入.bin 输出.bin
"""
import shutil
import struct
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else "mdc-ngi.bin"
DST = sys.argv[2] if len(sys.argv) > 2 else "mdc-ngi.patched"

SHF_EXECINSTR = 0x4


def load_sections(path):
    with open(path, "rb") as f:
        hdr = f.read(64)
        if hdr[:4] != b"\x7fELF":
            raise SystemExit("不是 ELF")
        e_shoff, = struct.unpack_from("<Q", hdr, 0x28)
        e_shentsize, e_shnum = struct.unpack_from("<HH", hdr, 0x3A)
        f.seek(e_shoff)
        raw = f.read(e_shentsize * e_shnum)
    out = []
    for i in range(e_shnum):
        b = i * e_shentsize
        sh_addr, sh_offset, sh_size = struct.unpack_from("<QQQ", raw, b + 0x10)
        sh_flags, = struct.unpack_from("<Q", raw, b + 0x8)
        out.append({"addr": sh_addr, "off": sh_offset, "size": sh_size, "flags": sh_flags})
    return out


data = open(SRC, "rb").read()
secs = [s for s in load_sections(SRC) if s["size"] and s["addr"]]
text = max((s for s in secs if s["flags"] & SHF_EXECINSTR), key=lambda s: s["size"])
tb = data[text["off"]:text["off"] + text["size"]]
print(".text: vaddr=%#x off=%#x size=%#x" % (text["addr"], text["off"], text["size"]))


def v2f(vaddr):
    for s in secs:
        if s["addr"] <= vaddr < s["addr"] + s["size"]:
            return s["off"] + (vaddr - s["addr"])
    return None


def f2v(off):
    for s in secs:
        if s["off"] <= off < s["off"] + s["size"]:
            return s["addr"] + (off - s["off"])
    return None


need = []

# ---- ① sete al
sig1 = bytes.fromhex("31c0") + bytes.fromhex("4939de") + bytes.fromhex("0f94c0")
i = tb.find(sig1)
print("① 命中数:", tb.count(sig1))
if i >= 0:
    need.append((text["off"] + i + len(sig1) - 3, bytes.fromhex("0f94c0"), bytes.fromhex("b00090"), "sete al"))

# ---- ② lea->"active" 后紧跟 cmove
cands = []
pos = 0
while True:
    j = data.find(b"active", pos)
    if j < 0:
        break
    pos = j + 1
    v = f2v(j)
    if v is None:
        continue
    for p in range(len(tb) - 11):
        if tb[p] == 0x48 and tb[p + 1] == 0x8D and tb[p + 2] in (0x05, 0x0D, 0x15, 0x1D, 0x25, 0x2D, 0x35, 0x3D):
            va = text["addr"] + p
            disp = int.from_bytes(tb[p + 3:p + 7], "little", signed=True)
            if va + 7 + disp == v and tb[p + 7:p + 10] == bytes.fromhex("480f44"):
                cands.append(p + 7)
print("② 候选数:", len(cands))
if len(cands) == 1:
    need.append((text["off"] + cands[0], bytes.fromhex("480f44f0"), bytes.fromhex("90909090"), "cmove->nop"))

# ---- ③ is_active 尾部
sig3 = bytes.fromhex("0f91c0") + bytes.fromhex("5b") + bytes.fromhex("415e") + bytes.fromhex("415f") + bytes.fromhex("c3")
c3 = tb.count(sig3)
print("③ 命中数:", c3)
if c3 == 1:
    need.append((text["off"] + tb.find(sig3), bytes.fromhex("0f91c0"), bytes.fromhex("b00190"), "is_active setno al"))

print("待打补丁:", len(need))
shutil.copyfile(SRC, DST)
ok = 0
with open(DST, "r+b") as f:
    for off, old, new, name in need:
        f.seek(off)
        cur = f.read(len(old))
        st = "OK" if cur == old else "MISMATCH"
        addr = f2v(off)
        print("  vaddr=%#010x file=%#x %-18s %s %s -> %s" % (addr or 0, off, name, st, cur.hex(), new.hex()))
        if cur == old:
            f.seek(off)
            f.write(new)
            ok += 1
print("已打补丁 %d/%d -> %s" % (ok, len(need), DST))
sys.exit(0 if len(need) == 3 and ok == 3 else 3)
