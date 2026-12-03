# MDC-NGi PRO 解锁镜像 · 一键部署

官方 `leolitaly/mdc-ngi` 的 PRO 授权闸门在 Rust 后端二进制里（`mdc_ngi::license::http::ProAccess`
+ `mdc_ngi::media_library::require_pro`）。本项目**不改官方镜像层**，只在其上叠一个打好补丁的后端二进制，
用 overlay 镜像让「授权判定」恒为已激活。

- 不碰 `/data`（配置、账号、任务库原样保留）
- 不碰你宿主机
- 镜像可回滚：`docker compose` 把 image 换回 `leolitaly/mdc-ngi:latest` 即可

## 一键部署

```bash
git clone https://github.com/a7890888a-del/mdc-ngi-pro.git
cd mdc-ngi-pro
cp .env.example .env      # 按需改端口/数据目录/时区
docker compose up -d
```

镜像来源有两种，`docker-compose.yml` 里用 `MDC_IMAGE` 控制：

| 方式 | `.env` 里写 | 说明 |
|---|---|---|
| 预构建（最快） | `MDC_IMAGE=ghcr.io/a7890888a-del/mdc-ngi-pro:latest` | 由 GitHub Actions 自动构建推送 |
| 本地构建 | `MDC_IMAGE=leolitaly/mdc-ngi:pro` + 先跑 `./scripts/install.sh --build` | 需要机器上有 python3 |

> ghcr 的包默认是**私有**：第一次 Actions 构建完成后，去
> `https://github.com/users/a7890888a-del/packages/container/mdc-ngi-pro/settings`
> 把 Visibility 改成 Public，否则别人（和你的 NAS）匿名拉取会 401 → `install.sh` 会自动退回本地构建。

不想用 compose，也可以直接跑一键脚本（自动判断「拉镜像」还是「本地补丁构建」）：

```bash
sudo ./scripts/install.sh                 # 自动：优先拉预构建镜像，失败则本地构建
sudo ./scripts/install.sh --build         # 强制本地构建：拉官方镜像→提取二进制→打补丁→构建
sudo ./scripts/install.sh --dir /vol1/1000/docker2/mdc-ngi   # 指定数据目录并生成 compose
```

装完自检：

```bash
sudo ./scripts/verify.sh
```

## 它到底改了什么

后端 `mdc-ngi`（Rust/axum，90.9 MB，符号未剥离）里三处字节：

| # | 位置（原始 vaddr） | 原字节 → 新字节 | 作用 |
|---|---|---|---|
| ① | `0x02c0c920` | `0f94c0` → `b00090` | `sete al` → `mov al,0`：状态串长度恒 6（"active" 的长度） |
| ② | `0x02c0c97f` | `480f44f0` → `90909090` | `cmove rsi,rax` → 4×nop：调用路径不再回落 "standard" |
| ③ | `0x02c0d127` | `0f91c0` → `b00190` | `ProAccess::is_active` 尾部 `setno al` → `mov al,1` |

`scripts/patch_auto.py` **按字节特征定位**，不依赖硬编码偏移，官方发新版本偏移变化时仍能重新定位。

验证口径：`GET /api/license/status` 由 `"state":"standard"` 变 `"state":"active"`；
`GET /api/media-library` 由 `403 媒体管理仅 PRO 版可用` 变 `200`。

详细分析与踩坑记录见 [docs/TECH.md](docs/TECH.md)。

## 官方升级后

OTA 会替换后端二进制，补丁失效。两种兜底：

```bash
sudo ./scripts/guard.sh           # 手动：检测到被替换就自动重打补丁+重建+重启
# 或者装成定时任务（每 10 分钟）
sudo cp scripts/guard.sh /usr/local/bin/mdc-guard && sudo chmod +x /usr/local/bin/mdc-guard
echo '*/10 * * * * root /usr/local/bin/mdc-guard' | sudo tee /etc/cron.d/mdc-ngi-guard
```

## 已知限制

- `/api/license/transfer-quota`、`backup`、`export-state` 等**授权迁移**接口需要真实的官方 grant 文件，
  解锁只放开功能闸门，不会凭空生成可迁移的授权记录。
- `/api/version`、`/api/v1/actors/custom-mappings` 等返回 `501 module_not_reconstructed` 的接口是官方未实现模块，与解锁无关。

## 目录

```
├── docker-compose.yml        一键起（用 MDC_IMAGE 指定镜像）
├── .env.example
├── Dockerfile                overlay 构建
├── scripts/
│   ├── patch_auto.py         字节特征定位 + 打补丁
│   ├── install.sh            一键安装（拉镜像 / 本地构建 / 生成 compose）
│   ├── verify.sh             健康自检
│   └── guard.sh              OTA 后自动重打补丁
├── .github/workflows/build.yml  自动构建并推 ghcr.io
└── docs/TECH.md              原理与踩坑
```

## License

脚本与文档 MIT。本项目不分发任何官方二进制或镜像内容；构建时由你的机器/CI 从官方镜像取用。
请仅用于你已合法持有的部署的备份与兼容性研究。
