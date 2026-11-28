# Cloudflare Tunnel for TOS 7

把 [cloudflared](https://github.com/cloudflare/cloudflared) 官方二进制封装成
**TerraMaster TOS 7** 应用中心的 deb 包：在 NAS 上跑一个 Cloudflare Tunnel 连接器，
把本地服务发布到公网，**不需要公网 IP、不需要开放任何入站端口**。

> 非官方移植包，由 Moechz 打包；与 TerraMaster、Cloudflare 均无隶属关系。

## 特性

- **零入站端口**：连接器只向 Cloudflare 建立出站连接（QUIC/UDP 7844，失败自动回退 HTTP/2）。
- **网页配置**：桌面图标 → 粘贴 Tunnel Token → 连接器自动重启上线；Token 只存本机、不回显。
- **界面语言**：默认跟随浏览器（中文 / English），右上角可手动切换并记忆；其余语言回退英文。
- **最小权限**：专用非 root 用户 `cloudflared`，`NoNewPrivileges`、`ProtectSystem=strict`。
- **不自行升级**：`--no-autoupdate`，版本由 TOS 应用更新管理。
- **双架构**：`x86_64` / `aarch64`。
- **数据可控**：`apt remove` 保留 Token，`apt purge` 彻底删除。

## 安装

从 Releases 下载对应架构：

| 架构 | 资产 |
|---|---|
| x86_64 | `cloudflared_x86_64.deb` |
| aarch64 | `cloudflared_aarch64.deb` |

应用中心 → 设置 → 应用 → **手动安装**，或 `sudo apt install ./cloudflared_x86_64.deb`。

## 使用

1. 打开 Cloudflare Zero Trust → **Networks → Tunnels** → Create a tunnel → 选 **Cloudflared**；
2. 复制安装命令里的 token（`eyJ...` 长串）；
3. 打开 `https://<NAS>:5443/cloudflared/`，粘贴 token → 保存并重启；
4. 回到 Cloudflare 控制台，隧道状态变为 **Healthy** 即成功。

## 目录与数据

| 项 | 位置 |
|---|---|
| 二进制 | `/usr/local/cloudflared/bin/cloudflared` |
| Token | `/var/lib/cloudflared/token`（0600，`cloudflared` 用户） |
| 控制台后端 | `127.0.0.1:8099`（Python 标准库，仅回环） |
| Metrics | `127.0.0.1:20241`（经 nginx 暴露 `/cloudflared/metrics`） |

## 从源码构建

```bash
./build.sh info
./build.sh all                 # 默认 amd64
TARGET_ARCH=arm64 ./build.sh all
```

依赖：`bash`、`python3`、`ar`、`xz`、`curl`、`sha256sum`。二进制 sha256 钉在 `config.env`。

## 许可

- 打包脚本：MIT
- 随包二进制：cloudflared，Apache-2.0
- 图标：自绘（云 + 下行箭头），非 Cloudflare 官方标识
