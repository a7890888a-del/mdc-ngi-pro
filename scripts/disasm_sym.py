"""disasm_sym.py —— 反汇编并注解：直接调用/跳转解析到符号名，lea 到 rodata 解析成字符串"""
import bisect
import re
import sys

from capstone import Cs, CS_ARCH_X86, CS_MODE_64
from elftools.elf.elffile import ELFFile

PATH, VADDR = sys.argv[1], int(sys.argv[2], 16)
SIZE = int(sys.argv[3], 16) if len(sys.argv) > 3 else 0x200


def dm(n):
    s = re.sub(r"^_ZN(?:\d+)?", "", n)
    s = re.sub(r"17h[0-9a-f]{16}E$", "", s)
    s = s.replace("..", "::").replace("$LT$", "<").replace("$GT$", ">")
    s = s.replace("$u7b$", "{").replace("$u7d$", "}").replace("$u20$", " ").replace("$C$", ", ")
    return s


with open(PATH, "rb") as f:
    elf = ELFFile(f)
    text = elf.get_section_by_name(".text")
    ro = elf.get_section_by_name(".rodata")
    ro_addr, ro_data = ro["sh_addr"], ro.data()
    syms = []
    for s in elf.get_section_by_name(".symtab").iter_symbols():
        if s["st_value"] and s["st_size"]:
            syms.append((s["st_value"], s["st_size"], dm(s.name)))
    # 只保留函数级符号用于注解
    funcs = sorted([(a, z, n) for a, z, n in syms if z > 4 and not n.startswith("core3ptr")])
    starts = [a for a, _, _ in funcs]

    def resolve(addr):
        i = bisect.bisect_right(starts, addr) - 1
        if i >= 0:
            a, z, n = funcs[i]
            if a <= addr < a + z:
                return n[:110] + ("" if addr == a else "+%#x" % (addr - a))
        return ""

    def rodata_str(addr):
        off = addr - ro_addr
        if 0 <= off < len(ro_data):
            chunk = ro_data[off:off + 64]
            end = chunk.find(b"\x00")
            if end > 2:
                try:
                    s = chunk[:end].decode("utf-8")
                except Exception:
                    return ""
                if all(32 <= ord(c) < 127 or ord(c) > 127 for c in s):
                    return repr(s)[1:-1][:60]
        return ""

    off = VADDR - text["sh_addr"]
    md = Cs(CS_ARCH_X86, CS_MODE_64)
    for ins in md.disasm(text.data()[off:off + SIZE], VADDR):
        note = ""
        if ins.mnemonic in ("call", "jmp") and ins.op_str.startswith("0x"):
            note = resolve(int(ins.op_str, 16))
        elif ins.mnemonic in ("je", "jne", "jz", "jnz", "ja", "jb", "jg", "jl", "jae", "jbe"):
            note = ""
        elif "rip +" in ins.op_str or "rip -" in ins.op_str:
            m = re.search(r"\[rip ([+-]) (0x[0-9a-f]+)\]", ins.op_str)
            if m:
                delta = int(m.group(2), 16) * (1 if m.group(1) == "+" else -1)
                tgt = ins.address + ins.size + delta
                s = rodata_str(tgt)
                sym = resolve(tgt)
                if s:
                    note = "str=%s" % s
                elif sym:
                    note = "&%s" % sym
        print("  %#08x  %-24s %-8s %-40s %s" % (ins.address, ins.bytes.hex(), ins.mnemonic, ins.op_str, note))
