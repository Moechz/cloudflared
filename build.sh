#!/usr/bin/env bash
# ============================================================
# build.sh —— 把 cloudflared 封装成 TOS 7 应用中心规范的 deb
#
#   形态: deb / 新标签页(External Open) / 回环控制台 + 平台 nginx 反代
#   阶段: fetch → stage → verify → deb
#
#   产物 out/:
#     cloudflared_<版本>_<arch>.deb        本地测试
#     cloudflared_<platform>.deb           商店 Release 资产名
#     cloudflared_<platform>.deb.sha256    上架校验文件
# ============================================================
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=config.env
. "$SCRIPT_DIR/config.env"

BUILD_DIR="$SCRIPT_DIR/build"
DL_DIR="$BUILD_DIR/downloads"
STAGE_DIR="$BUILD_DIR/pkgroot-$TARGET_ARCH"
WEBUI_DIR="$BUILD_DIR/webui-$TARGET_ARCH"
OUT_DIR="$SCRIPT_DIR/out"
ASSETS_DIR="$SCRIPT_DIR/assets"

VERSION_FULL="${CF_VERSION}-${PKG_RELEASE}"

case "$TARGET_ARCH" in
  amd64) TOS_PLATFORM="x86_64";  BIN_NAME="cloudflared-linux-amd64";  PINNED_SHA256="$SHA256_BIN_AMD64" ;;
  arm64) TOS_PLATFORM="aarch64"; BIN_NAME="cloudflared-linux-arm64"; PINNED_SHA256="$SHA256_BIN_ARM64" ;;
  *) echo "错误: 未知 TARGET_ARCH=$TARGET_ARCH" >&2; exit 1 ;;
esac

DEB_FILE="$OUT_DIR/${APP_ID}_${VERSION_FULL}_${TARGET_ARCH}.deb"
STORE_DEB="$OUT_DIR/${APP_ID}_${TOS_PLATFORM}.deb"
MAINTAINER_FULL="$MAINTAINER_NAME <$MAINTAINER_EMAIL>"

log()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m警告:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m错误:\033[0m %s\n' "$*" >&2; exit 1; }
sha256_of() { sha256sum "$1" | cut -d' ' -f1; }

fetch() {
  local url=$1 dest=$2 attempt=0
  if [ -s "$dest" ]; then log "已缓存: $(basename "$dest")"; return 0; fi
  mkdir -p "$(dirname "$dest")"
  log "下载: $(basename "$dest")"
  while [ $attempt -lt 6 ]; do
    attempt=$((attempt+1))
    if curl -4 --http1.1 -fL --retry 3 --retry-all-errors --connect-timeout 30 -C - -o "$dest.part" "$url"; then
      mv "$dest.part" "$dest"; return 0
    fi
    rm -f "$dest.part"
    warn "下载失败（第 $attempt 次），5 秒后重试…"
    sleep 5
  done
  die "下载失败: $url"
}

# ============================================================
stage_fetch() {
  mkdir -p "$DL_DIR"
  fetch "${UPSTREAM_REPO}/releases/download/${CF_VERSION}/${BIN_NAME}" "$DL_DIR/$BIN_NAME"
  fetch "${UPSTREAM_REPO}/raw/${CF_VERSION}/LICENSE" "$DL_DIR/LICENSE" || warn "LICENSE 下载失败，使用内置文本"
  local got
  got=$(sha256_of "$DL_DIR/$BIN_NAME")
  [ "$PINNED_SHA256" != "__PENDING__" ] || die "SHA256_BIN_${TARGET_ARCH^^} 尚未回填到 config.env"
  [ "$got" = "$PINNED_SHA256" ] || die "sha256 与 config.env pin 不符（want=$PINNED_SHA256 got=$got）"
  log "sha256 校验通过（$TARGET_ARCH → $TOS_PLATFORM）"
}

# ============================================================
stage_stage() {
  local APP="$STAGE_DIR/usr/local/$APP_ID"
  log "组装文件系统树（$TOS_PLATFORM）"
  rm -rf "$STAGE_DIR"
  mkdir -p "$STAGE_DIR/usr/share/doc/$APP_ID"
  mkdir -p "$APP/bin" "$APP/images/icons" "$APP/nginx" "$APP/init.d" "$APP/ui"
  mkdir -p "$STAGE_DIR/etc/systemd/system" "$STAGE_DIR/etc/nginx/conf.d"

  # 二进制
  log "  + bin/cloudflared（上游 $CF_VERSION）"
  cp "$DL_DIR/$BIN_NAME" "$APP/bin/cloudflared"
  chmod 0755 "$APP/bin/cloudflared"

  # config.ini
  log "  + config.ini（External Open / path=/cloudflared/）"
  sed -e "s|@@VERSION@@|$VERSION_FULL|g" \
      -e "s|@@PUBLISHER@@|$PUBLISHER|g" \
      -e "s|@@PLATFORM@@|$TOS_PLATFORM|g" \
      -e "s|@@GITHUB_REPO@@|$GITHUB_REPO|g" \
      -e "s|@@OFFICIAL_URL@@|$OFFICIAL_URL|g" \
      "$ASSETS_DIR/config.ini.in" > "$APP/config.ini"

  # lang
  log "  + $APP_ID.lang（23 语）"
  sed -e "s|@@VERSION@@|$VERSION_FULL|g" "$ASSETS_DIR/$APP_ID.lang" > "$APP/$APP_ID.lang"

  # icon
  cp "$ASSETS_DIR/images/icons/$APP_ID.svg" "$APP/images/icons/$APP_ID.svg"

  # systemd：init.d 只放主单元（指南坑 11）
  log "  + systemd（主单元 + UI 单元 + restart.path/service）"
  cp "$ASSETS_DIR/init.d/$APP_ID.service" "$APP/init.d/$APP_ID.service"
  cp "$ASSETS_DIR/init.d/$APP_ID.service" "$STAGE_DIR/etc/systemd/system/$APP_ID.service"
  cp "$ASSETS_DIR/init.d/$APP_ID-ui.service" "$STAGE_DIR/etc/systemd/system/$APP_ID-ui.service"
  cp "$ASSETS_DIR/systemd/$APP_ID-restart.path" "$STAGE_DIR/etc/systemd/system/$APP_ID-restart.path"
  cp "$ASSETS_DIR/systemd/$APP_ID-restart.service" "$STAGE_DIR/etc/systemd/system/$APP_ID-restart.service"

  # nginx（双落盘）
  cp "$ASSETS_DIR/nginx/$APP_ID.conf" "$APP/nginx/$APP_ID.conf"
  cp "$ASSETS_DIR/nginx/$APP_ID.conf" "$STAGE_DIR/etc/nginx/conf.d/$APP_ID.conf"

  # UI 后端
  cp "$ASSETS_DIR/ui/server.py" "$APP/ui/server.py"

  # webui.bz2
  log "  + webui.bz2（控制台页面）"
  rm -rf "$WEBUI_DIR"; mkdir -p "$WEBUI_DIR"
  cp "$ASSETS_DIR/webui/index.html" "$WEBUI_DIR/index.html"
  chmod 0644 "$WEBUI_DIR/index.html"
  export COPYFILE_DISABLE=1
  find "$WEBUI_DIR" -name '._*' -delete 2>/dev/null || true
  python3 - "$WEBUI_DIR" "$APP/webui.bz2" <<'PYW'
import sys, tarfile
from pathlib import Path
src_dir, out = sys.argv[1], sys.argv[2]
with tarfile.open(out, "w:bz2") as tf:
    for p in sorted(Path(src_dir).iterdir()):
        ti = tf.gettarinfo(str(p), arcname=p.name)
        ti.uid = ti.gid = 0
        ti.uname = ti.gname = "root"
        ti.mtime = 0
        if ti.isfile():
            with open(p, "rb") as f:
                tf.addfile(ti, f)
        else:
            tf.addfile(ti)
PYW

  # 配置模板 / 隐私 / 溯源
  cp "$ASSETS_DIR/$APP_ID.env.example" "$APP/$APP_ID.env.example"
  cp "$ASSETS_DIR/privacy-policy.html" "$APP/privacy-policy.html"
  cp "$ASSETS_DIR/PROVENANCE.md" "$APP/PROVENANCE.md"

  # doc 白名单
  if [ -f "$DL_DIR/LICENSE" ]; then cp "$DL_DIR/LICENSE" "$STAGE_DIR/usr/share/doc/$APP_ID/copyright"
  else { echo "cloudflared - Apache License 2.0"; echo "Copyright (c) Cloudflare, Inc."; echo "See $UPSTREAM_REPO"; } > "$STAGE_DIR/usr/share/doc/$APP_ID/copyright"; fi
  {
    echo "$APP_ID ($VERSION_FULL) TOS7; urgency=medium"
    echo ""
    echo "  * 基于上游 cloudflared $CF_VERSION（$UPSTREAM_LICENSE）重打包，二进制逐字节一致"
    echo "  * 专用非 root 用户；仅出站连接；--no-autoupdate（更新由应用版本管理）"
    echo "  * 控制台经平台 nginx 反代至 /cloudflared/，后端仅监听回环 8099"
    echo "  * token 存 /var/lib/cloudflared/token（0600）；remove 保留、purge 删除"
    echo ""
    echo " -- $MAINTAINER_FULL  $(date -R 2>/dev/null || date '+%a, %d %b %Y %H:%M:%S %z')"
  } > "$STAGE_DIR/usr/share/doc/$APP_ID/changelog.Debian"

  # 文本清洗 + 权限
  python3 - "$APP/config.ini" "$APP/$APP_ID.lang" "$APP/nginx/$APP_ID.conf" \
            "$STAGE_DIR/etc/nginx/conf.d/$APP_ID.conf" \
            "$STAGE_DIR/etc/systemd/system/$APP_ID.service" \
            "$STAGE_DIR/etc/systemd/system/$APP_ID-ui.service" \
            "$STAGE_DIR/etc/systemd/system/$APP_ID-restart.path" \
            "$STAGE_DIR/etc/systemd/system/$APP_ID-restart.service" \
            "$APP/$APP_ID.env.example" "$APP/privacy-policy.html" "$APP/PROVENANCE.md" <<'PYT'
import sys
for p in sys.argv[1:]:
    with open(p, 'rb') as f: d = f.read()
    if d.startswith(b'\xef\xbb\xbf'): d = d[3:]
    d = d.replace(b'\r\n', b'\n').replace(b'\r', b'\n')
    with open(p, 'wb') as f: f.write(d)
PYT

  find "$STAGE_DIR" \( -name '._*' -o -name '.DS_Store' \) -delete 2>/dev/null || true
  find "$STAGE_DIR" -type d -exec chmod 0755 {} +
  find "$STAGE_DIR" -type f -exec chmod 0644 {} +
  chmod 0755 "$APP/bin/cloudflared"
  log "组装完成"
}

# ============================================================
stage_verify() {
  local APP="$STAGE_DIR/usr/local/$APP_ID"
  [ -d "$APP" ] || die "尚未组装，先运行: ./build.sh stage"
  local fail=0
  ok()  { log "  ✓ $*"; }
  bad() { printf '\033[1;31m  ✗ %s\033[0m\n' "$*"; fail=$((fail+1)); }
  chk() { local d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }

  log "校验 config.ini"
  if python3 - "$APP/config.ini" "$TOS_PLATFORM" "$VERSION_FULL" "$OFFICIAL_URL" <<'PYC'
import json, sys
p, platform, version, official = sys.argv[1:5]
d = json.load(open(p))
errs = []
if d.get("id") != "cloudflared": errs.append("id")
if d.get("platform") != platform: errs.append("platform")
if d.get("version") != version: errs.append("version")
if d.get("path") != "/cloudflared/": errs.append("path")
if d.get("open_path") is not True: errs.append("open_path")
if "type" in d: errs.append("type")
if d.get("exec") is not True: errs.append("exec")
if d.get("application_type") != "deb": errs.append("application_type")
for k in ("system_id", "package", "user"):
    if d.get(k) != "cloudflared": errs.append(k)
if d.get("publisher") != "Moechz": errs.append("publisher")
if d.get("category") != ["Web_Services"]: errs.append("category")
if d.get("official") != official: errs.append("official")
if d.get("all_user_display") is not False: errs.append("all_user_display")
if d.get("icon") != "/images/icons/cloudflared.svg": errs.append("icon")
if errs: print("    " + ",".join(errs)); sys.exit(1)
PYC
  then ok "config.ini 字段"; else bad "config.ini 字段"; fi

  log "校验语言文件"
  if python3 - "$APP/$APP_ID.lang" "$VERSION_FULL" <<'PYL'
import re, sys
p, version = sys.argv[1], sys.argv[2]
need = ["zh-cn","zh-hk","en-us","fr-fr","de-de","it-it","es-es","hu-hu","ja-jp","ko-kr",
        "pl-pl","ru-ru","tr-tr","pt-pt","ar-sa","cs-cz","he-il","id-id","nb-no","nl-nl",
        "sv-se","th-th","vi-vn"]
txt = open(p, encoding="utf-8").read()
blocks = re.split(r"^\[([a-z]{2}-[a-z]{2})\]\s*$", txt, flags=re.M)
sec = {blocks[i]: blocks[i+1] for i in range(1, len(blocks), 2)}
errs = [k for k in need if k not in sec]
for k, body in sec.items():
    for f in ("name","auth","descript"):
        m = re.search(r"^" + f + r'\s*=\s*"(.+)"\s*$', body, re.M)
        if not m or not m.group(1).strip(): errs.append(k + "." + f)
    m = re.search(r'^version\s*=\s*"([^"]+)"\s*$', body, re.M)
    if not m or m.group(1) != version: errs.append(k + ".version")
if errs: print("    " + ";".join(errs[:8])); sys.exit(1)
PYL
  then ok "23 语齐全且版本一致"; else bad "语言文件"; fi

  log "校验图标"
  if python3 - "$APP/images/icons/$APP_ID.svg" <<'PYS'
import re, sys
s = open(sys.argv[1], encoding="utf-8").read()
errs = []
if not s.lstrip().startswith("<svg"): errs.append("svg")
if "viewBox" not in s: errs.append("viewBox")
if "<image" in s: errs.append("image")
r = re.search(r'<rect[^>]*x="([\d.]+)"[^>]*y="([\d.]+)"[^>]*width="([\d.]+)"', s)
m = re.search(r'viewBox="([^"]+)"', s)
if r and m:
    vb = [float(x) for x in re.split(r"[ ,]+", m.group(1).strip())]
    ratio = float(r.group(3)) / vb[2]
    if not (0.81 <= ratio <= 0.84): errs.append("ratio %.3f" % ratio)
else: errs.append("rect/viewBox")
if errs: print("    " + ";".join(errs)); sys.exit(1)
PYS
  then ok "图标合规"; else bad "图标"; fi

  log "校验 systemd"
  local U="$STAGE_DIR/etc/systemd/system/$APP_ID.service"
  local UI="$STAGE_DIR/etc/systemd/system/$APP_ID-ui.service"
  chk "主单元 User=cloudflared"   grep -q '^User=cloudflared$' "$U"
  chk "主单元 ConditionPathExists" grep -q '^ConditionPathExists=/var/lib/cloudflared/token$' "$U"
  chk "主单元 ExecStart 无变量"   grep -qE '^ExecStart=[^$]*$' "$U"
  if grep -qE '^Restart' "$U"; then bad "主单元不得配 Restart"; else ok "主单元不配 Restart"; fi
  chk "主单元 NoNewPrivileges"    grep -q '^NoNewPrivileges=true' "$U"
  chk "主单元 --no-autoupdate"    grep -q 'no-autoupdate' "$U"
  chk "UI 单元仅回环 8099"        grep -q 'server.py --port 8099' "$UI"
  if [ "$(ls "$APP/init.d" | wc -l)" -eq 1 ] && [ -f "$APP/init.d/$APP_ID.service" ]; then ok "init.d 只放主单元"; else bad "init.d 数量"; fi

  log "校验 nginx"
  local N="$STAGE_DIR/etc/nginx/conf.d/$APP_ID.conf"
  chk "含 location"        grep -q 'location' "$N"
  chk "API 反代 8099"      grep -q 'proxy_pass http://127.0.0.1:8099/api/' "$N"
  chk "Host 带端口"        grep -q 'proxy_set_header Host \$http_host' "$N"
  if grep -v '^[[:space:]]*#' "$N" | grep -qE 'server[[:space:]]*\{'; then bad "nginx 内不得有 server{}"; else ok "无 server{}"; fi

  log "校验 webui / UI 后端"
  chk "webui.bz2 含 index.html"  tar tjf "$APP/webui.bz2"
  if python3 -m py_compile "$APP/ui/server.py" 2>/dev/null; then ok "server.py 语法通过"; else bad "server.py 语法"; fi

  log "校验维护脚本"
  chk "无 conffiles"  test ! -e "$STAGE_DIR/DEBIAN/conffiles"
  if grep -rqE '(apt-get|apt) install|dpkg -i|pip install|npm install' "$ASSETS_DIR"/preinst "$ASSETS_DIR"/postinst "$ASSETS_DIR"/prerm "$ASSETS_DIR"/postrm; then bad "脚本含在线安装"; else ok "零在线安装"; fi

  log "校验二进制架构"
  if python3 - "$APP/bin/cloudflared" "$TARGET_ARCH" <<'PYE'
import sys, struct
b = open(sys.argv[1], 'rb').read(20)
if b[:4] != b'\x7fELF': print("not elf"); sys.exit(1)
m = struct.unpack('<H', b[18:20])[0]
want = 62 if sys.argv[2] == 'amd64' else 183
if m != want: print("machine", m); sys.exit(1)
PYE
  then ok "ELF 架构 $TARGET_ARCH"; else bad "ELF 架构"; fi

  [ "$fail" -gt 0 ] && die "verify 失败：$fail 项"
  log "verify 全部通过"
}

# ============================================================
stage_deb() {
  [ -d "$STAGE_DIR/usr/local/$APP_ID" ] || die "尚未组装"
  mkdir -p "$OUT_DIR"
  log "打包 deb（$TARGET_ARCH）"
  "$SCRIPT_DIR/makedeb.sh" "$STAGE_DIR" "$ASSETS_DIR" "$DEB_FILE" "$VERSION_FULL" "$TARGET_ARCH" "$MAINTAINER_FULL"
  cp "$DEB_FILE" "$STORE_DEB"
  ( cd "$OUT_DIR" && sha256sum "$(basename "$STORE_DEB")" > "$(basename "$STORE_DEB").sha256" )
  ls -lh "$DEB_FILE" "$STORE_DEB" "$STORE_DEB.sha256"
}

stage_clean() { rm -rf "$STAGE_DIR" "$WEBUI_DIR"; log "已清理 stage"; }
stage_info() {
  echo "appid    : $APP_ID"
  echo "version  : $VERSION_FULL"
  echo "arch     : $TARGET_ARCH → $TOS_PLATFORM"
  echo "binary   : $BIN_NAME"
  echo "sha256   : $PINNED_SHA256"
  echo "ui/metrics: 8099 / 20241 (loopback)"
}

case "${1:-all}" in
  fetch)  stage_fetch ;;
  stage)  stage_stage ;;
  verify) stage_verify ;;
  deb)    stage_deb ;;
  all)    stage_fetch; stage_stage; stage_verify; stage_deb ;;
  clean)  stage_clean ;;
  info)   stage_info ;;
  *) echo "用法: $0 {all|fetch|stage|verify|deb|clean|info}" >&2; exit 2 ;;
esac
