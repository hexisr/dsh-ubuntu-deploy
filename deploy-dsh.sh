#!/usr/bin/env bash
# DeepSeek Harness (dsh) Web 版 —— Ubuntu / Debian 服务器一键部署脚本
#
# 用法（在服务器上以 root 执行）：
#   bash deploy-dsh.sh
#
# 可用环境变量覆盖默认值：
#   DSH_USER=dsh               运行 dsh 的专用系统用户
#   DSH_WS=/srv/dsh/workspace  agent 的默认工作区目录
#   DSH_PORT=3080              监听端口（只监听 127.0.0.1）
#   NODE_VERSION=v24.18.1      Node.js 版本
#   DSH_VERSION=latest         @deepseek-ai/dsh 的 npm 版本
#   NPM_REGISTRY=https://registry.npmjs.org   npm 源（国内可换 https://registry.npmmirror.com）
#
# 幂等：可以重复执行，已完成的步骤会跳过。

set -euo pipefail

DSH_USER="${DSH_USER:-dsh}"
DSH_WS="${DSH_WS:-/srv/dsh/workspace}"
DSH_PORT="${DSH_PORT:-3080}"
NODE_VERSION="${NODE_VERSION:-v24.18.1}"
DSH_VERSION="${DSH_VERSION:-latest}"
NPM_REGISTRY="${NPM_REGISTRY:-https://registry.npmjs.org}"
SERVICE="dsh-web"
NODE_INSTALL_DIR="/usr/local/lib/nodejs"

log()  { printf '\033[32m[+]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[!]\033[0m %s\n' "$*"; }
die()  { printf '\033[31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "请用 root 执行： sudo bash $0"

# ---------------------------------------------------------------- 0. 环境检查
[ -f /etc/os-release ] || die "不认识的发行版（缺少 /etc/os-release）"
. /etc/os-release
case "${ID:-}${ID_LIKE:-}" in
  *debian*|*ubuntu*) : ;;
  *) warn "未在 Ubuntu/Debian 上验证过（检测到 ${PRETTY_NAME:-unknown}），继续尝试" ;;
esac
case "$(uname -m)" in
  x86_64)  NODE_ARCH=x64 ;;
  aarch64|arm64) NODE_ARCH=arm64 ;;
  *) die "不支持的 CPU 架构：$(uname -m)" ;;
esac
log "系统：${PRETTY_NAME:-unknown} / $(uname -m)"

MEM_MB=$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo)
log "内存：${MEM_MB} MB"
if [ "$MEM_MB" -lt 1800 ]; then
  if [ "$(swapon --show=NAME --noheadings 2>/dev/null | wc -l)" -eq 0 ]; then
    warn "内存偏小且没有 swap，Node + dsh 可能被 OOM killer 干掉。建议先加 2G swap："
    warn "  fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile"
    warn "  echo '/swapfile none swap sw 0 0' >> /etc/fstab"
  fi
fi

# ---------------------------------------------------------------- 1. 基础依赖
export DEBIAN_FRONTEND=noninteractive
if command -v apt-get >/dev/null 2>&1; then
  log "安装基础依赖（curl / xz / ca-certificates / git / build-essential）"
  apt-get update -qq
  apt-get install -y -qq curl xz-utils ca-certificates git build-essential python3 >/dev/null
else
  warn "没有 apt-get，跳过依赖安装；请自行确保 curl / tar / xz 可用"
fi

# ---------------------------------------------------------------- 2. Node.js
NODE_OK=0
if command -v node >/dev/null 2>&1; then
  CUR=$(node -v)
  CUR_MAJOR=${CUR#v}; CUR_MAJOR=${CUR_MAJOR%%.*}
  if [ "$CUR_MAJOR" -ge 22 ] 2>/dev/null; then
    log "已存在 Node.js $CUR（满足要求），跳过安装"
    NODE_OK=1
  else
    warn "已存在 Node.js $CUR 版本过低（dsh 需要 >= 22），将安装 $NODE_VERSION 并接管 /usr/local/bin"
  fi
fi

if [ "$NODE_OK" -eq 0 ]; then
  PKG="node-${NODE_VERSION}-linux-${NODE_ARCH}"
  TMP=/tmp/${PKG}.tar.xz
  log "下载 Node.js ${NODE_VERSION} (${NODE_ARCH})"
  if ! curl -fsSL --retry 3 -o "$TMP" "https://nodejs.org/dist/${NODE_VERSION}/${PKG}.tar.xz"; then
    warn "nodejs.org 下载失败，改用 npmmirror 镜像"
    curl -fsSL --retry 3 -o "$TMP" "https://npmmirror.com/mirrors/node/${NODE_VERSION}/${PKG}.tar.xz" \
      || die "Node.js 下载失败，请检查网络"
  fi
  mkdir -p "$NODE_INSTALL_DIR"
  rm -rf "${NODE_INSTALL_DIR:?}/${PKG}"
  tar -xJf "$TMP" -C "$NODE_INSTALL_DIR"
  for b in node npm npx corepack; do
    [ -e "${NODE_INSTALL_DIR}/${PKG}/bin/${b}" ] && ln -sf "${NODE_INSTALL_DIR}/${PKG}/bin/${b}" "/usr/local/bin/${b}"
  done
  hash -r
  log "Node.js 安装完成：$(node -v) / npm $(npm -v)"
fi

# ---------------------------------------------------------------- 3. 安装 dsh
log "安装 @deepseek-ai/dsh@${DSH_VERSION}（源：${NPM_REGISTRY}）"
npm install -g --registry="$NPM_REGISTRY" "@deepseek-ai/dsh@${DSH_VERSION}" --no-fund --no-audit
DSH_BIN=$(command -v dsh || true)
[ -n "$DSH_BIN" ] || die "dsh 安装后找不到可执行文件，请检查 npm 全局路径 (npm prefix -g)"
log "dsh 可执行文件：$DSH_BIN ($($DSH_BIN --version 2>/dev/null || echo '版本未知'))"

# ---------------------------------------------------------------- 4. 运行用户与目录
if ! id -u "$DSH_USER" >/dev/null 2>&1; then
  log "创建系统用户 $DSH_USER"
  useradd -m -s /bin/bash "$DSH_USER"
else
  log "用户 $DSH_USER 已存在"
fi
install -d -o "$DSH_USER" -g "$DSH_USER" -m 0755 "$DSH_WS"
install -d -o root -g "$DSH_USER" -m 0750 /etc/dsh
if [ ! -f /etc/dsh/dsh.env ]; then
  cat > /etc/dsh/dsh.env <<'EOF'
# DeepSeek Harness 环境变量（本文件由部署脚本创建，权限 0640，只有 root 与 dsh 用户可读）
# 也可以什么都不填，启动后在网页「设置 → 模型」里填 API Key。
# DEEPSEEK_API_KEY=sk-xxxxxxxxxxxxxxxx
EOF
  chmod 0640 /etc/dsh/dsh.env
  chown root:"$DSH_USER" /etc/dsh/dsh.env
fi

# ---------------------------------------------------------------- 5. systemd 服务
log "写入 systemd 服务 /etc/systemd/system/${SERVICE}.service"
cat > "/etc/systemd/system/${SERVICE}.service" <<EOF
[Unit]
Description=DeepSeek Harness Web UI (dsh web)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${DSH_USER}
Group=${DSH_USER}
WorkingDirectory=${DSH_WS}
Environment=HOME=/home/${DSH_USER}
Environment=NODE_ENV=production
EnvironmentFile=-/etc/dsh/dsh.env
ExecStart=${DSH_BIN} web --no-open --port ${DSH_PORT}
Restart=on-failure
RestartSec=3
# dsh 的 agent 会跑大量子进程与文件句柄
LimitNOFILE=65536
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now "$SERVICE" >/dev/null 2>&1 || systemctl restart "$SERVICE"

# ---------------------------------------------------------------- 6. 等待就绪并取出带 token 的访问链接
log "等待 dsh 启动并就绪（最多 90 秒）…"
URL=""
for _ in $(seq 1 45); do
  sleep 2
  URL=$(journalctl -u "$SERVICE" -n 200 --no-pager -o cat 2>/dev/null \
        | grep -o 'http://127\.0\.0\.1:[0-9][^[:space:]]*' | tail -n 1 || true)
  [ -n "$URL" ] && break
  systemctl is-active --quiet "$SERVICE" || break
done

cat > /usr/local/bin/dsh-url <<EOF
#!/bin/sh
# 打印当前 dsh web 进程的带 token 访问链接（每次重启 token 都会变）
journalctl -u ${SERVICE} -n 300 --no-pager -o cat 2>/dev/null \\
  | grep -o 'http://127\.0\.0\.1:[0-9][^[:space:]]*' | tail -n 1
EOF
chmod 0755 /usr/local/bin/dsh-url

CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://127.0.0.1:${DSH_PORT}/" || echo 000)

echo
echo "==================== 部署结果 ===================="
if systemctl is-active --quiet "$SERVICE"; then
  echo "服务状态：运行中 (systemctl status ${SERVICE})"
else
  echo "服务状态：未运行！请执行 journalctl -u ${SERVICE} -n 80 --no-pager 查看原因"
fi
echo "本地探测：http://127.0.0.1:${DSH_PORT}/ -> HTTP ${CODE}"
echo
if [ -n "$URL" ]; then
  echo "访问链接（含一次性启动 token，等同于密码，不要发到公开的地方）："
  echo "  $URL"
else
  echo "暂时没抓到访问链接，请手动执行： dsh-url   或   journalctl -u ${SERVICE} -n 80 --no-pager"
fi
echo
echo "在你自己电脑上开隧道（Windows PowerShell / macOS 终端都可以）："
echo "  ssh -N -L ${DSH_PORT}:127.0.0.1:${DSH_PORT} <你的登录账号>@<服务器公网IP> -p <端口>"
echo "然后浏览器打开上面的链接即可（隧道会把 127.0.0.1:${DSH_PORT} 转过去）。"
echo
echo "工作区目录：${DSH_WS}（agent 默认读写这里）"
echo "配置/会话：/home/${DSH_USER}/.dsh"
echo "环境变量文件：/etc/dsh/dsh.env"
echo "=================================================="
