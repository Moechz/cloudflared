# PROVENANCE —— 构建溯源

本包是 **Cloudflare 官方 cloudflared 二进制的原样重打包**（repackaging），
不修改上游代码、不加壳、不嵌入第三方二进制。

## 1. 上游

| 项 | 值 |
|---|---|
| 项目 | cloudflared（Apache-2.0） |
| 版本 | 2026.11.2 |
| 发布页 | https://github.com/cloudflare/cloudflared/releases/tag/2026.11.2 |
| 二进制 | `cloudflared-linux-amd64` / `cloudflared-linux-arm64`（官方 Release 资产） |
| 源码 | https://github.com/cloudflare/cloudflared/tree/2026.11.2 |

## 2. 二进制清单（与上游逐字节一致）

| 架构 | 资产 | sha256 |
|---|---|---|
| x86_64 | `cloudflared-linux-amd64` | `56f13335143ec0e22772963290683a84a04114a35ec64cbc794a4d39ff9bb8cf` |
| aarch64 | `cloudflared-linux-arm64` | 见 `config.env` 的 `SHA256_BIN_ARM64` |

> cloudflared 启动时会打印自身校验值（"Checksum …"），可与上表互相验证。

## 3. 我们改动了什么（仅打包层）

- TOS 规范文件：`config.ini`、`cloudflared.lang`（23 语）、`images/icons/cloudflared.svg`、
  `init.d/cloudflared.service`、`nginx/cloudflared.conf`、`webui.bz2`；
- 自写 systemd 单元：专用非 root 用户 `cloudflared`、`NoNewPrivileges`、
  `ProtectSystem=strict`、`--no-autoupdate`（更新交给 TOS 应用版本管理）；
- 新增 `cloudflared-ui.service`（Python 标准库小后端，仅回环）与
  `cloudflared-restart.path`（token 变更时由 systemd 重启连接器，无需 sudo）；
- `preinst/postinst` 幂等且容错，任何非关键步骤失败只告警。

## 4. 可复现构建

```bash
./build.sh all          # fetch（下载 + sha256 校验）→ stage → verify → deb
TARGET_ARCH=arm64 ./build.sh all
```

构建只依赖 `bash`、`python3`、`ar`、`xz`、`curl`、`sha256sum`。
