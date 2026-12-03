"""analyze_bin.py —— 解析 ELF 符号表，定位 license/Pro 相关函数"""
import re
import sys

from elftools.elf.elffile import ELFFile

PATH = sys.argv[1] if len(sys.argv) > 1 else "mdc-ngi.bin"
PAT = re.compile(sys.argv[2] if len(sys.argv) > 2 else r"pro|licen", re.I)


def demangle(n: str) -> str:
    s = n
    if s.startswith("_ZN"):
        s = re.sub(r"^_ZN(?:\d+)?", "", s)
    s = re.sub(r"17h[0-9a-f]{16}E$", "", s)
    s = re.sub(r"\.llvm\.[0-9a-f.]+$", "", s)
    s = s.replace("..", "::").replace("$LT$", "<").replace("$GT$", ">")
    s = s.replace("$u7b$", "{").replace("$u7d$", "}").replace("$u20$", " ").replace("$C$", ", ")
    s = re.sub(r"^_ZN", "", s)
    return s


with open(PATH, "rb") as f:
    elf = ELFFile(f)
    print("== sections ==")
    for sec in elf.iter_sections():
        if sec.name in (".text", ".rodata", ".symtab", ".strtab", ".data.rel.ro", ".gcc_except_table"):
            print("  %-16s addr=%#x size=%#x" % (sec.name, sec["sh_addr"], sec["sh_size"]))
    symtab = elf.get_section_by_name(".symtab")
    if symtab is None:
        print("\n!! 无 .symtab（已 strip）")
        sys.exit(1)
    syms = []
    for s in symtab.iter_symbols():
        if s["st_info"]["type"] == "STT_FUNC" and s["st_size"] > 0:
            syms.append((s.name, s["st_value"], s["st_size"]))
    print("== FUNC 符号总数:", len(syms))

    def show(title, pred, limit=40):
        hits = [(n, a, z) for n, a, z in syms if pred(n)]
        print("\n== %s (%d) ==" % (title, len(hits)))
        for n, a, z in sorted(hits, key=lambda x: x[2])[:limit]:
            print("  %#010x size=%-6d %s" % (a, z, demangle(n)[:150]))

    show("license 模块", lambda n: "license" in n.lower())
    show("ProAccess / require_pro", lambda n: "proaccess" in n.lower() or "require_pro" in n.lower())
    show("is_pro / pro_active / state 谓词",
         lambda n: re.search(r"(is_pro|pro_active|ispaid|is_active|active$|state)", n, re.I))
EOF_MARK = None
