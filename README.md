# 群晖 ACME 证书自动更新

在 **群晖 DSM 7** 上，用 [acme.sh](https://github.com/acmesh-official/acme.sh) + **Cloudflare DNS-01** 为 **Let's Encrypt** 证书做全自动 **签发 / 续期**，签发后**自动部署进 DSM 证书库**，并可选把证书**复制到指定目录**（自动对齐 DSM 共享文件夹权限）。

> 一条命令、设置一次、长期不用管。

---

## ✨ 功能特性

- **全自动**：首次签发、到期续期、强制重签，一个脚本搞定
- **交互菜单 + 命令行**：菜单 `1~8`，也支持 `bash syno-cert.sh <命令>` 直接运行
- **多种签发组合**：单域名 / 泛域名 `*.域名` / 两者一起
- **自动部署到 DSM**：通过 `synology_dsm` 钩子**临时管理员**把证书导入 DSM 证书库，**免存管理员明文凭据**
- **可选同步目录**：把证书复制到指定目录，并自动对齐属主与 ACL 权限
- **中文日志**：脚本输出中文摘要，acme.sh 的英文原始输出单独写日志，便于排查
- **续期用 DSM「任务计划」**：群晖没有可用的 `crontab`，故用任务计划，不依赖系统 cron
- **幂等**：证书没变化时不会重复部署 / 复制
- **一键卸载**

---

## 📋 环境要求

- 群晖 **DSM 7**，并开启 SSH（控制面板 → 终端机与 SNMP → 启用 SSH）
- 用 `administrators` 组账号 SSH 登录；脚本以 `root` 运行
- 一个托管在 **Cloudflare** 的域名 + **API Token**（权限：`Zone → DNS → Edit`）
- 一个**真实邮箱**（Let's Encrypt 通知用，不能用 example.com）
- `curl` 或 `wget`（DSM 自带）、`openssl`（DSM 自带）

---

## 🧑‍💻 首次使用（详细步骤）

> 前提：已开启 SSH（控制面板 → 终端机与 SNMP → 启用 SSH），并准备好 Cloudflare API Token（`Zone → DNS → Edit`）和一个真实邮箱。

### 第 1 步：把脚本放到 NAS 并赋权
- 用 SSH / File Station 把 `syno-cert.sh` 放到 NAS（示例 `/root/syno-cert.sh`）；
- 赋可执行权限：
  ```bash
  chmod +x /root/syno-cert.sh
  ```

### 第 2 步：填写配置区（脚本顶部）
用 `vi/nano` 或 DSM 文本编辑器打开脚本，逐项填写（详见下一节「配置区说明」）：
- `DOMAIN`：你的域名（不带 `www`、不带 `*`）；
- `INCLUDE_APEX` / `INCLUDE_WILDCARD`：单域名 / 泛域名 / 两者，按需选择；
- `CF_Token`：Cloudflare API Token，仅用于 DNS-01 验证域名归属；
- `ACME_EMAIL`：真实邮箱（接收 Let's Encrypt 到期通知）；
- `DSM_USE_TEMP_ADMIN`：默认 `yes`，部署时自动创建临时管理员、部署后删除，**不用填 DSM 管理员账号密码**（见「部署为什么不用填管理员密码？」）；
- `DSM_PORT` / `DSM_SCHEME`：默认 `5000` / `http`；你的 DSM 若用 HTTPS，改成 `5001` / `https` 或实际端口；
- `EXTRA_CERT_DIR`：可选，把证书再复制到目录就填绝对路径，多个目录用空格或逗号分隔，否则**留空**；
- 只有把 `DSM_USE_TEMP_ADMIN` 改成 `no`（回退已有管理员凭据）时才需要填 `DSM_USER` / `DSM_PASS`，开了两步验证再填 `DSM_DEVICE_NAME` / `DSM_DEVICE_ID`。

### 第 3 步：首次运行（选 1）
```bash
sudo bash /root/syno-cert.sh
```
出现菜单后选 **`1` 首次签发**。首次会自动下载安装 acme.sh（需联网），随后依次：**签发证书 → 部署到 DSM →（可选）同步到目录 → 打印中文摘要和证书到期时间**。

### 第 4 步：在 DSM 里启用证书
打开 **DSM → 控制面板 → 安全性 → 证书**：
- 找到新证书（描述名默认 `acme-你的域名`），点【设为默认】；
- 给反向代理 / Synology Drive 等需要它的服务绑定该证书。

### 第 5 步：验证
- 浏览器访问 `https://你的域名`，确认证书是新签发的；
- 或查看脚本末尾打印的证书路径（位于 `/root/.acme.sh/<证书标识>_ecc/`）。

### 第 6 步：设置自动续期（一次即可）
到 **DSM → 任务计划 → 新增 → 计划的任务 → 用户定义的脚本**，用户 `root`、每天一次，任务脚本：
```bash
/bin/bash "/root/syno-cert.sh" auto 2>&1 | tee -a /root/.acme.sh/acme-cron.log
```

### 第 7 步：验证续期任务
在该任务上点一次“运行”，打开 `/root/.acme.sh/acme-cron.log`，应能看到中文记录，例如：
`证书尚未到期，本次无需续签；下次续签时间：…`。

---

## 🖥️ 不想开 SSH？用「私有直链 + 任务计划」免 SSH 部署

连 SSH 都不用开：把**配置已填好**的 `syno-cert.sh` 放到一个**私有直链**，让 DSM「任务计划」用 `wget` 拉取并执行即可。

1. **准备带配置的脚本**：先编辑好 `DOMAIN / CF_Token / ACME_EMAIL / DSM_PORT / DSM_SCHEME ...`（临时管理员模式不用填 DSM 账号密码），把整份 `syno-cert.sh` 上传到你的**私有直链**（私有文件服务 / 私有对象存储等）。
   > ⚠️ 文件内含 **Cloudflare Token**，务必私有存放，切勿公开分享。
2. **DSM → 控制面板 → 任务计划 → 新增 → 计划的任务 → 用户定义的脚本**，用户选 `root`，计划每天一次。
3. **任务脚本**（一行，把 URL 换成你的私有直链）：
   ```bash
   wget --no-check-certificate -O /root/syno-cert.sh "https://你的私有直链/syno-cert.sh"&&chmod +x /root/syno-cert.sh&&/bin/bash /root/syno-cert.sh auto 2>&1 | tee -a /root/.acme.sh/acme-cron.log
   ```
   - `wget` 拉取 → `chmod` 赋权 → `auto` 执行（首次自动签发、之后到期才续期）→ `tee` 同时写日志（群晖任务计划前台可控是否发邮件）。
   - `--no-check-certificate` 仅用于自签证书的私有直链；受信任 HTTPS 可去掉。
   - 注意：命令里的 `&&` 前后**不要加空格**（否则可能提示连接符错误）。
4. 保存后**手动点一次"运行"**验证；成功后保持每天计划即可，长期不用管。

> 只想拉取一次、之后用本地脚本：把命令改成 `[ -f /root/syno-cert.sh ] || wget --no-check-certificate -O /root/syno-cert.sh "https://你的私有直链/syno-cert.sh"; chmod +x /root/syno-cert.sh; /bin/bash /root/syno-cert.sh auto 2>&1 | tee -a /root/.acme.sh/acme-cron.log`
>
> 安全建议：首次签发成功后，可把该私有直链下线或加访问限制；并定期轮换 Cloudflare Token。

## ⚙️ 配置区说明

| 变量 | 说明 |
|---|---|
| `DOMAIN` | 你的域名，**不带 `www`、不带 `*`**（例如 `example.com`） |
| `INCLUDE_APEX` | `yes/no`，是否包含裸域名 `DOMAIN` 本身 |
| `INCLUDE_WILDCARD` | `yes/no`，是否包含 `*.DOMAIN` 泛域名 |
| `CF_Token` | Cloudflare API Token（`Zone → DNS → Edit`） |
| `ACME_EMAIL` | 真实邮箱（接受 Let's Encrypt 通知） |
| `DSM_USE_TEMP_ADMIN` | 默认 `yes`：临时管理员部署，免存管理员明文凭据（本机 root 运行）；改 `no` 才回退已有管理员凭据 |
| `DSM_USER` / `DSM_PASS` | 仅 `DSM_USE_TEMP_ADMIN=no` 时填：DSM 管理员账号 / 密码（需在 `administrators` 组，会明文保存，不推荐） |
| `DSM_PORT` / `DSM_SCHEME` | 本地访问 DSM 的端口 / 协议，默认 `5000` / `http`；若你的 DSM 用 HTTPS，则改成 `5001` / `https` 或你的实际端口 |
| `DSM_CERT_DESC` | 证书在 DSM 里的描述名（默认 `acme-${DOMAIN}`） |
| `DSM_DEVICE_NAME` / `DSM_DEVICE_ID` | 仅回退模式且账号开了两步验证(OTP)时填：登录 DSM 勾“记住此设备”后填 device id；临时管理员模式不用 |
| `EXTRA_CERT_DIR` | **可选**：额外把证书复制到目录，多个用空格或逗号分隔；**留空则不复制** |
| `ACME_TARBALL_URL` | acme.sh 安装包来源，默认官方 GitHub；可换成自建镜像加速（失败会自动回退官方） |

**三种签发组合：**

| 需求 | INCLUDE_APEX | INCLUDE_WILDCARD |
|---|---|---|
| 只签单域名（`example.com`） | `yes` | `no` |
| 只签泛域名（`*.example.com`） | `no` | `yes` |
| 裸域名 + 泛域名都签 | `yes` | `yes` |

---

## 🔐 部署为什么不用填管理员密码？

- 本脚本在本机以 **root** 运行，部署时通过 acme.sh `synology_dsm` 钩子的**临时管理员**模式（`SYNO_USE_TEMP_ADMIN=1`）：钩子用群晖内置工具自动创建一个临时管理员，登录 DSM 本地 Web API（默认 `http://localhost:5000`）导入证书，**部署结束自动删除该临时管理员**。
- 因此**不用填写、也不保存你的 DSM 管理员账号密码**，两步验证(2FA)也不受影响。
- 若部署中途被强制中断（Ctrl+C、断电等），临时管理员可能残留：到 **控制面板 → 用户与群组** 确认并手动删除即可。
- 临时管理员模式只支持**在本机部署**（本脚本正是本机运行）；若你的 DSM 缺少钩子所需的内置工具，钩子会明确报错，此时可把 `DSM_USE_TEMP_ADMIN` 改为 `no` 并填写 `DSM_USER` / `DSM_PASS` 回退到已有管理员凭据（会明文保存，不推荐，脚本不会静默回退）。
- 旧版本保存过的管理员凭据：新版首次运行（临时管理员模式）会自动清除 acme 证书配置里保存的旧 `SYNO` 凭据行。

> 一句话：`CF_Token` 用来向 Let's Encrypt 证明「域名是你的」（DNS-01）；部署靠本机 root 临时管理员把证书「装进你的群晖」，不存你的管理员密码。

## 🔒 敏感信息存放在哪里？

| 敏感信息 | 存放位置 | 说明 |
|---|---|---|
| 你填写的原文（`CF_Token`；回退模式才有 DSM 账号密码） | `syno-cert.sh` 脚本本身 | 明文；建议 `chmod 600`，**切勿提交到公开仓库或公开分享** |
| 运行时使用的凭据（`CF_Token`；临时管理员模式无 DSM 凭据） | `/root/.acme.sh/acme_env`（权限 `600`） | 脚本运行时写入，供部署钩子与续期使用 |
| acme.sh 自行保存的 DNS/部署参数 | `/root/.acme.sh/` 下的 `account.conf`、各证书目录内的 `*.conf` | acme.sh 保存所需参数（仅 root 可读） |
| 私钥 / 证书 | `/root/.acme.sh/<证书标识>_ecc/` | 私钥敏感，勿外泄 |
| 运行日志 | `/root/.acme.sh/acme-raw.log`、`/root/.acme.sh/acme-cron.log` | 便于排查问题 |

**安全建议：**
- `/root/.acme.sh` 与 `syno-cert.sh` 建议仅 root 可读，不要放到公开共享目录；
- 用「私有直链」分发脚本时务必私有、加访问限制，首次签发成功后建议下线；
- 定期轮换 Cloudflare Token；
- 卸载（`bash syno-cert.sh uninstall`，删除 `/root/.acme.sh`）会连同 `acme_env` 与 acme.sh 保存的凭据一并清除。

---

## 🧭 菜单与命令

运行 `sudo bash syno-cert.sh` 会弹出交互菜单；也支持命令行直接指定：

| 序号 | 命令 | 作用 |
|---|---|---|
| `1` | `issue` | 首次签发（+ 部署到 DSM + 同步到目录） |
| `2` | `renew` | 续签检查（**到期才续**，未到期自动跳过） |
| `3` | `reissue` / `force` | 强制重新签发（无视到期时间，会生成新私钥） |
| `4` | `uninstall` | 卸载（仅删除 `/root/.acme.sh`，不动 DSM 和其它目录） |
| `5` | `redeploy` / `deploy` | 仅重新部署 + 同步当前证书（不重签） |
| `6` | `help` | 显示菜单 |
| `7` | `auto` | 自动：证书不存在→首次签发；已存在→到期才续（**放任务计划用**） |
| `8` | `upgrade` | 升级 acme.sh 到最新版（覆盖安装不动证书，并清除钉住的 `Le_RenewalDays` 续期天数） |

示例：

```bash
sudo bash syno-cert.sh 1        # 首次签发
sudo bash syno-cert.sh auto     # 自动（首次签发 / 到期续期）
sudo bash syno-cert.sh renew    # 立即做一次续签检查（未到期会跳过）
```

---

## ⏰ 自动续期（推荐：DSM 任务计划）

群晖没有可直接使用的 `crontab`，请用 **控制面板 → 任务计划**：

1. 控制面板 → 任务计划 → 新增 → **计划的任务** → **用户定义的脚本**
2. 用户：`root`
3. 计划：每天一次（例如 03:00）
4. 任务脚本（整段复制）：

```bash
/bin/bash "/root/syno-cert.sh" auto 2>&1 | tee -a /root/.acme.sh/acme-cron.log
```

- `auto`：证书不存在就直接签发；已存在则**到期才续签**（未到期自动跳过），设置一次长期不管。
- `tee -a`：同时写入日志文件并输出到标准输出 —— 群晖「任务计划」里可在前台控制**是否把运行结果发邮件**（关了就不发）。
- 注意：`/root/syno-cert.sh` 换成你实际的脚本路径。

---

## 📁 目录与日志

| 内容 | 路径 |
|---|---|
| acme.sh 与证书 | `/root/.acme.sh` |
| 凭据/参数（600） | `/root/.acme.sh/acme_env` |
| acme 英文原始日志 | `/root/.acme.sh/acme-raw.log` |
| 续期任务日志 | `/root/.acme.sh/acme-cron.log` |

---

## 📄 生成的证书文件说明

acme.sh 每次签发生成 4 个文件（ECC 证书位于 `/root/.acme.sh/<证书标识>_ecc/`；脚本同步到 `EXTRA_CERT_DIR` 时是同样内容的副本）：

| 文件 | 内容 | 用途 / 用在哪 |
|---|---|---|
| `<域名>.key` | 私钥（EC / RSA） | 服务器私钥，与证书配对使用，**务必保密** |
| `<域名>.cer` | **仅叶子证书**（你的站点证书，1 张） | 只含站点证书、**不含中间证书**；仅适合“证书/链分开填”的软件（如老式 Apache 的 `SSLCertificateFile`），单独拿去多数项目会因**缺中间证书**报错 |
| `ca.cer` | **中间证书**（Intermediate CA，1 张） | 配 `<域名>.cer` 用（Apache 的 `SSLCertificateChainFile`），或自行拼链 |
| `fullchain.cer` | **叶子 + 中间证书**（≥2 张） | **最常用**：一条即含完整链。nginx `ssl_certificate`、Go / Node / Python / Java、反向代理、“证书上传”等**通用推荐** |

要点说明：

- **`.cer` 只是文件名，内容是 PEM 文本**（以 `-----BEGIN CERTIFICATE-----` 开头），不是二进制 DER。
- **给第三方程序/服务，优先用 `fullchain.cer` + `<域名>.key`**。
- **群晖自动导入是“带中间证书”的**：`synology_dsm` 钩子会把 `key`（私钥）+ `cert`（叶子证书）+ `inter_cert`（中间证书）三部分一起导入 DSM，由 DSM 合成完整链，所以 **DSM 证书库不缺中间证书**。
- 需要 DER / PFX 等其它格式时自行转换（见「常见问题」）。

---

## ❓ 常见问题

- **acme.sh 安装失败**
  - 确认 NAS 能访问 `github.com` 或你填的镜像；
  - 脚本用 `--nocron` 安装，规避了群晖无 `crontab` 的报错；
  - 解压出的 `acme.sh` 已自动 `chmod +x` 并用 `sh` 调用，规避“无可执行位”。
- **部署到 DSM 失败（SSL 错误 / 连不上）**
  - `DSM_PORT` / `DSM_SCHEME` 必须和本地实际一致（默认 `http`+`5000`；若用 HTTPS 则 `https`+`5001` 或你的实际端口）；
  - 可在 NAS 上测试：`curl http://localhost:5000/webapi/query.cgi?api=SYNO.API.Info&version=1&method=query&query=SYNO.API.Auth`（按你的协议/端口改），能返回 JSON 即为通。
- **账号开了两步验证(2FA)**：临时管理员模式不受影响；只有回退模式（`DSM_USE_TEMP_ADMIN=no`）才需填 `DSM_DEVICE_ID` 或用关闭 2FA 的专用管理员。
- **部署后发现多了一个临时管理员账号**：部署被中断时可能残留，到控制面板 → 用户与群组手动删除即可。
- **续签显示“退出码 2”**：正常，表示证书**未到期、本次跳过**，不是失败。
- **证书复制到目录后 DSM 访问不到**：脚本会自动对齐属主与 ACL；若仍不行，检查该目录所在共享文件夹的权限设置。
- **`<域名>.cer` 导入某些项目报“证书错误”，换 `fullchain.cer` 就正常？**
  - `<域名>.cer` 只有叶子证书、**缺中间证书**；`fullchain.cer` = 叶子 + 中间，**链完整**。
  - 浏览器/系统常能自动补中间证书，但很多程序/库（Java、Go、Python、部分客户端）不会补 → 报“无法验证/证书不受信任”。
  - 结论：**给第三方统一用 `fullchain.cer`**；需要“证书/链分开”的用 `<域名>.cer`（cert）+ `ca.cer`（chain）。
  - 转 DER / PFX：`openssl x509 -in <域名>.cer -outform der -out <域名>.der`；`openssl pkcs12 -export -out <域名>.pfx -inkey <域名>.key -in fullchain.cer`。
- **安全提醒**：私钥敏感，请勿把权限改成 `777/666`。

---

## 🗑️ 卸载

```bash
sudo bash syno-cert.sh uninstall
# 或选菜单 4，输入 YES 确认
```

仅删除 `/root/.acme.sh`（acme.sh 本体、证书、日志、凭据都在里面）；**不会**动 DSM 证书库、任务计划和其他目录 — 这些如需清理请自行在 DSM 界面删除。

---

## 📄 许可

MIT License（使用即表示你自行承担相关风险；请妥善保管私钥与凭据）。
