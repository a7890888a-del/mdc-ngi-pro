"""find_xrefs.py —— 找出 rodata 里某字符串的所有 lea 引用点（带符号归属）"""
import bisect
import re
import sys

from elftools.elf.elffile import ELFFile

PATH, NEEDLE = sys.argv[1], sys.argv[2].encode()


def dm(n):
    s = re.sub(r"^_ZN(?:\d+)?", "", n)
    s = re.sub(r"17h[0-9a-f]{16}E$", "", s)
    return s.replace("..", "::").replace("$LT$", "<").replace("$GT$", ">")[:110]


with open(PATH, "rb") as f:
    elf = ELFFile(f)
    text = elf.get_section_by_name(".text")
    ta, td = text["sh_addr"], text.data()
    ro = elf.get_section_by_name(".rodata")
    ra, rd = ro["sh_addr"], ro.data()
    funcs = sorted((s["st_value"], s["st_size"], dm(s.name))
                   for s in elf.get_section_by_name(".symtab").iter_symbols()
                   if s["st_size"] > 8 and not dm(s.name).startswith("core3ptr"))
    starts = [a for a, _, _ in funcs]

    def owner(addr):
        i = bisect.bisect_right(starts, addr) - 1
        if i >= 0:
            a, z, n = funcs[i]
            if a <= addr < a + z:
                return "%s+%#x" % (n, addr - a)
        return "?"

    # 目标字符串的 vaddr 集合
    targets = []
    i = rd.find(NEEDLE)
    while i != -1:
        targets.append(ra + i)
        i = rd.find(NEEDLE, i + 1)
    print("字符串 %r 在 rodata 中出现 %d 次: %s" % (NEEDLE.decode(), len(targets),
                                              ", ".join(hex(t) for t in targets[:12])))
    if not targets:
        sys.exit(0)
    tset = set(targets)

    # 扫 lea r64, [rip+disp32] —— REX.W 8d /r，modrm=05/0d/15/1d/25/2d/35/3d
    hits = []
    MODRM = {0x05, 0x0D, 0x15, 0x1D, 0x25, 0x2D, 0x35, 0x3D}
    for p in range(len(td) - 7):
        if td[p] in (0x48, 0x4C) and td[p + 1] == 0x8D and td[p + 2] in MODRM:
            ins_addr = ta + p
            disp = int.from_bytes(td[p + 3:p + 7], "little", signed=True)
            tgt = ins_addr + 7 + disp
            if tgt in tset:
                hits.append((ins_addr, tgt))
    print("引用点 %d 个:" % len(hits))
    for a, t in hits:
        print("  %#010x -> %#x   %s" % (a, t, owner(a)))
