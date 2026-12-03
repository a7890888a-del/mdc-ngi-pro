# 原理与踩坑记录

## 1. 目标结构

| 组件 | 位置 | 说明 |
|---|---|---|
| 前端 | `/opt/mdc/builtin/frontend` | Next.js 15.5.9，监听 19218，`/api/*` 反代到后端 |
| 后端 | `/opt/mdc/builtin/backend/mdc-ngi` | **Rust + axum** 单文件 ELF，90.9 MB，**符号表未剥离** |
| 入口 | `/opt/mdc/entrypoint.py` | PID1 supervisor，分别拉起 backend / frontend |
| 状态目录 | `/data` | `config/`（config.json、license/、auth/）、任务库、日志 |
| 许可状态 | `GET /api/license/status` | `{"state":"standard"\|"active", ...}` |
| 许可推流 | `GET /internal/license-status` | SSE，需要 `X-NGi-License-Token`（`/data/config/license/bridge-token`）|
| 付费闸门 | `mdc_ngi::media_library::require_pro` + `mdc_ngi::license::http::ProAccess` | 未激活返回 403 `媒体管理仅 PRO 版可用` |
| 激活 | `POST /api/license/activate` | 32 位码，服务端 `https://license.peifeng.li/v1/activate` 验签 |

激活码由厂商私钥签名，**无法伪造**（内嵌公钥 + 在线校验），因此直接改判定逻辑。

## 2. 定位过程

```bash
# 1) 从容器里取出二进制
docker cp <container>:/opt/mdc/builtin/backend/mdc-ngi ./mdc-ngi.bin

# 2) 符号表还在，直接按名字找
python3 analyze_bin.py mdc-ngi.bin            # 列出 mdc_ngi::license::* 函数
# 关键符号：
#   mdc_ngi::license::http::ProAccess::is_active   @ 0x02c0d0b0
#   mdc_ngi::license::http::status                 @ 0x02c0c870
#   mdc_ngi::media_library::require_pro            （中间件，类型里能看到）

# 3) 找状态串 "standard"/"active" 的引用点
python3 find_xrefs.py mdc-ngi.bin active
#   0x02c0c978 -> "active"    在 license::http::status 内
#   0x02c0c971 -> "standard"  同一函数，7 字节前
```

`license::http::status` 里的关键序列：

```asm
0x2c0c911  movabs rbx, 0x8000000000000000   ; Rust niche：INT64_MIN 表示「未授权」
0x2c0c91b  xor    eax, eax
0x2c0c91d  cmp    r14, rbx
0x2c0c920  sete   al                        ; al = (r14 == INT64_MIN)  ①
0x2c0c946  lea    r12, [rax*2 + 6]          ; 6 = len("active") / 8 = len("standard")
0x2c0c96e  cmp    r14, rbx
0x2c0c971  lea    rax, [standard]
0x2c0c978  lea    rsi, [active]
0x2c0c97f  cmove  rsi, rax                  ; 相等时回落到 "standard"  ②
```

`ProAccess::is_active` 尾部：

```asm
0x2c0d103  mov   r15, [r14+0x138]
0x2c0d111  lock xadd [r14+0x130], rax        ; Arc 引用计数
0x2c0d124  neg   r15
0x2c0d127  setno al                          ; al = (r15 != INT64_MIN)  ③
```

## 3. 三处补丁

| # | 原始 vaddr | 文件偏移 | 原字节 → 新字节 | 作用 |
|---|---|---|---|---|
| ① | `0x02c0c920` | `0x2c0b920` | `0f94c0` → `b00090` | 长度恒 6（"active"），`mov al,0` 不动 EFLAGS |
| ② | `0x02c0c97f` | `0x2c0b97f` | `480f44f0` → `90909090` | 不再回落 "standard"，**必须写满 4 字节** |
| ③ | `0x02c0d127` | `0x2c0c127` | `0f91c0` → `b00190` | 判定恒真，保留加锁与 Arc 副作用 |

文件偏移换算：`.text` 段 `sh_addr = 0x2065240`、`sh_offset = 0x2064240`，**file_off = vaddr − 0x1000**。
但 `patch_auto.py` 不依赖这个常数，它按字节特征搜索，官方改版后仍能定位。

## 4. 踩过的坑（都真实复现过）

| 症状 | 原因 | 修法 |
|---|---|---|
| `"state":"standa"` | 只改长度没改指针，长度与内容不匹配 | ①② 必须成对 |
| 请求 status 即 SIGILL（空数据） | `xor al,al` 清 EFLAGS，后续分支跳飞 | 用 `mov al,0`（不改标志位） |
| 同上 | `cmove` 是 4 字节，只写 3 个 NOP 残留 `f0`（LOCK 前缀） | 写满 4 个 `90` |
| 真实数据下必崩（exit -4） | 整函数 stub 成 `mov al,1; ret` 跳过了加锁/Arc 引用计数 | 只改尾部 `setno al` |
| 补丁包与容器二进制 sha 不符 | 部署脚本把本地旧补丁覆盖了远端 | 上传时跳过 `*.bin/*.patched`，远端用 `patch_auto.py` 现算 |

## 5. 回归基线（原版 vs 补丁版，同数据）

| 接口 | 原版 | 补丁版 |
|---|---|---|
| `/api/license/status` | `standard` | `active` |
| `/api/media-library` | **403** | **200** |
| `/api/media-library/settings` | **403** | **200** |
| 其余 15 个接口 | 200/501 | 完全一致，零回归 |

`501 module_not_reconstructed` 的接口是官方未实现模块；`transfer-quota` 等授权迁移接口需要真实 grant 文件。

## 6. 工具

| 工具 | 用途 |
|---|---|
| `analyze_bin.py` | 解析 ELF 符号表，按关键词列出函数及地址 |
| `find_xrefs.py` | 找 rodata 字符串的所有 `lea` 引用点（带符号归属） |
| `disasm_sym.py` | 反汇编并注解：直接调用解析成符号名、`lea` 解析成字符串 |
| `patch_auto.py` | 按字节特征定位并打三处补丁（**生产用**） |
