# 在 Ubuntu / Debian 上部署 DeepSeek Harness（Web 版）

一个可重复执行的部署脚本：在云服务器上装好 Node.js、`@deepseek-ai/dsh`，创建专用系统用户，注册 systemd 服务，让 `dsh web` 长期在 `127.0.0.1:3080` 上跑。你从自己电脑通过 SSH 隧道访问，不把端口暴露到公网。

> 非官方脚本，只是把官方 `dsh web` 的部署步骤固化下来。DSH 本身由 DeepSeek 维护。

## 基于什么 / 实现了什么

**基于**：官方 `@deepseek-ai/dsh` npm 包、Node.js、systemd，以及可选的 Caddy + SSH 端口转发；本项目只负责部署编排，不修改 DSH 源码。

**实现**：

- `deploy-dsh.sh`：装 Node、`npm i -g @deepseek-ai/dsh`、建 `dsh` 用户、写 systemd、抓取带 token 的访问链接；
- 幂等：重复执行会跳过已完成步骤；
- `dsh-url`：随时打印当前带 token 的 URL；
- `Caddyfile.example`：HTTPS + Basic Auth 反向代理示例；
- SSH 隧道访问方式，不暴露 3080。

---

## 架构

```
你的浏览器  ──SSH 隧道──▶  服务器 127.0.0.1:3080  (dsh web)
```

关键点：

- `dsh web` 默认只监听 `127.0.0.1:3080`，并且拒绝绑定 `0.0.0.0`。
- 启动时会打印一条**带一次性 token 的 URL**，token 就是登录凭据（换取签名 cookie）。
- 所以**不要把 3080 直接开到公网**。远程访问用 SSH 端口转发，或反向代理 + HTTPS。

---

## 快速开始

在服务器上以 root 执行：

```bash
sudo bash deploy-dsh.sh
```

脚本会：

| 步骤 | 动作 |
|---|---|
| 0 | 检查发行版 / 架构 / 内存，内存不足时提示加 swap |
| 1 | `apt install curl xz-utils ca-certificates git build-essential python3` |
| 2 | 安装 Node.js v24.18.1（已存在 ≥ 22 则跳过；下载失败自动切 npmmirror） |
| 3 | `npm i -g @deepseek-ai/dsh` |
| 4 | 创建系统用户 `dsh`、工作区 `/srv/dsh/workspace`、`/etc/dsh/dsh.env` |
| 5 | 写 `dsh-web.service`，`Restart=on-failure`，开机自启 |
| 6 | 等待就绪，抓取带 token 的访问链接，并安装 `dsh-url` 小命令 |

装完输出类似：

```
服务状态：运行中
本地探测：http://127.0.0.1:3080/ -> HTTP 200
访问链接（含一次性启动 token）：
  http://127.0.0.1:3080/?<token>
```

可用环境变量覆盖默认值：

```bash
DSH_USER=dsh
DSH_WS=/srv/dsh/workspace
DSH_PORT=3080
NODE_VERSION=v24.18.1
DSH_VERSION=latest
NPM_REGISTRY=https://registry.npmjs.org   # 国内可换 https://registry.npmmirror.com
```

例如：

```bash
sudo DSH_PORT=3081 NPM_REGISTRY=https://registry.npmmirror.com bash deploy-dsh.sh
```

---

## 从本机访问

Windows PowerShell / macOS 终端都自带 ssh：

```bash
ssh -N -L 3080:127.0.0.1:3080 <user>@<server-ip> -p 22
```

保持这个窗口开着，浏览器打开服务器输出的那条 `http://127.0.0.1:3080/?<token>`。

token 每次重启都会变，随时可以重新取：

```bash
dsh-url
```

---

## 可选：Caddy 反向代理 + HTTPS

想让手机或其他人访问时，用域名 + HTTPS，而不是暴露 3080。

1. 域名 A 记录指向服务器公网 IP；
2. 安全组只放行 80 / 443，**不要放行 3080**；
3. 安装 Caddy，使用仓库里的 `Caddyfile.example`；
4. 生成密码 hash：

   ```bash
   caddy hash-password --plaintext '你的密码'
   ```

5. 修改 `Caddyfile.example` 里的域名和 hash，`caddy reload`；
6. 让 dsh 知道自己的公开地址（否则 Host/Origin 校验会拒绝）：

   ```bash
   # 修改 systemd 的 ExecStart，加上：
   --public-url https://dsh.example.com/ --trusted-host dsh.example.com
   ```

Caddy 默认保留 Host 头并自动透传 WebSocket 升级，这两点都是 dsh 必需的，不要额外改写 Host。

---

## 运维

```bash
systemctl status dsh-web
journalctl -u dsh-web -n 100 --no-pager
systemctl restart dsh-web
```

配置文件：

- 环境变量：`/etc/dsh/dsh.env`（权限 0640，只有 root 和 dsh 用户可读）
- 工作区：`/srv/dsh/workspace`
- 会话与配置：`/home/dsh/.dsh`

API Key 可以写在 `/etc/dsh/dsh.env`：

```bash
DEEPSEEK_API_KEY=sk-xxxxxxxx
```

也可以启动后在网页「设置 → 模型」里填。

### 升级

```bash
sudo npm i -g @deepseek-ai/dsh@latest
sudo systemctl restart dsh-web
dsh-url
```

### 卸载

```bash
sudo systemctl disable --now dsh-web
sudo rm /etc/systemd/system/dsh-web.service
sudo rm -rf /srv/dsh /home/dsh/.dsh /etc/dsh
sudo npm uninstall -g @deepseek-ai/dsh
```

---

## 安全提醒

- 访问 URL 里的 token 等同于密码，不要发到群里、截图或提交进 git。
- 不要把 3080 绑到 `0.0.0.0`，也不要在安全组里放行它。
- 如果一定要公网访问，至少加 HTTPS + Basic Auth（Caddy 示例已包含）。
- 本脚本创建的 `dsh` 用户不是 root；agent 只在自己的工作区里有写权限。

---

## 目录

```
deploy-dsh.sh       一键部署脚本
Caddyfile.example   Caddy 反向代理示例
```

## 引用与第三方

- [@deepseek-ai/dsh](https://www.npmjs.com/package/@deepseek-ai/dsh)：DeepSeek 官方 npm 包，版权归其作者；本仓库不打包 DSH。
- [Node.js](https://nodejs.org/)（MIT）、[systemd](https://systemd.io/)（LGPL-2.1-or-later）、[Caddy](https://caddyserver.com/)（Apache-2.0）为外部依赖。
- 本项目是社区部署脚本，与 DeepSeek 官方无隶属或背书关系。

## License

MIT
