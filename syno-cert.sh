#!/bin/bash
#
# 群晖 DSM 7  +  Cloudflare DNS-01  →  Let's Encrypt 证书 全自动签发/续签
#
# 用法：
#   bash syno-cert.sh            # 交互菜单（推荐）
#   bash syno-cert.sh 1          # 首次签发（= issue）
#   bash syno-cert.sh 2          # 续签（= renew）
#   bash syno-cert.sh 3          # 强制重新签发（= reissue / force）
#   bash syno-cert.sh 4          # 卸载（= uninstall）
#   bash syno-cert.sh 5          # 仅重新部署+同步当前证书（不重签，= redeploy / deploy）
#   bash syno-cert.sh 6          # 帮助（= help）
#   bash syno-cert.sh 7          # 自动：首次签发/到期续签（放 DSM 任务计划用，= auto）
#   bash syno-cert.sh 8          # 升级 acme.sh（= upgrade）
#
# acme.sh 用 tarball 安装（--nocron：群晖无 crontab）；证书续签用 DSM「任务计划」。
#
set -euo pipefail

########################################################################
# ① 配置区（只改这里）
########################################################################
DOMAIN="example.com"                      # 你的域名（不带 www、不带 *）
INCLUDE_APEX="no"                         # 是否包含裸域名 DOMAIN 本身（yes/no）
INCLUDE_WILDCARD="yes"                    # 是否包含 *.DOMAIN 泛域名（yes/no）
# 单域名：APEX=yes + WILDCARD=no；只签泛域名：APEX=no + WILDCARD=yes；两个都签：yes + yes
CF_Token="在这里填Cloudflare_API_Token"     # CF API Token，权限：Zone → DNS → Edit
ACME_EMAIL="you@your-real-domain.com"     # 接收 Let's Encrypt 通知的邮箱（不能用 example.com）

DSM_USE_TEMP_ADMIN="yes"                  # yes=临时管理员部署（默认，免存管理员明文凭据，本机 root 运行才可用）
DSM_USER=""                               # 仅 DSM_USE_TEMP_ADMIN=no 时填：DSM 管理员账号（必须在 administrators 组）
DSM_PASS=""                               # 仅 DSM_USE_TEMP_ADMIN=no 时填：DSM 密码（会明文保存，不推荐）
DSM_PORT="5000"                           # DSM 端口，默认 5000（HTTP）；如你的 DSM 用 HTTPS，改成 5001 或实际端口
DSM_SCHEME="http"                         # 本地访问 DSM 的协议：http(默认5000) 或 https(默认5001)，须与端口匹配
DSM_CERT_DESC="acme-${DOMAIN}"            # 证书在 DSM 里的描述名，随便起（不要含反斜杠）

# 以下两项仅 DSM_USE_TEMP_ADMIN=no 且账号开两步验证(OTP)时才需要，临时管理员模式不用填。
# 登录 DSM 勾选“记住此设备”，再把 device id 填到 DSM_DEVICE_ID（可为空）。
DSM_DEVICE_NAME=""
DSM_DEVICE_ID=""

# 可选：把签好的证书额外同步到一个或多个目录，方便下载 / 给其他服务取用。
# 留空 "" 则不额外同步；填绝对路径则：在【首次签发 / 续签成功 / 尚未成功部署过 / 手动 redeploy】时才同步到这些目录（单纯重跑不会重复同步）。
# 多个目录用空格或逗号分隔，如：EXTRA_CERT_DIR="/volume1/cert /volume1/docker/app/cert"
EXTRA_CERT_DIR=""

# acme.sh 安装包来源（默认官方 GitHub；如需加速可改自建镜像，失败会自动回退官方）。
ACME_TARBALL_URL="https://github.com/acmesh-official/acme.sh/archive/master.tar.gz"
########################################################################

# ---- 脚本自己管理的文件统一放在 ACME_HOME 下（要换目录只改这一处，避免各处路径不一致）----
ACME_HOME="/root/.acme.sh"                       # acme.sh 安装目录（统一根目录）
ACME_BIN="${ACME_HOME}/acme.sh"
ENV_FILE="${ACME_HOME}/acme_env"                 # 凭据/参数环境文件
DEPLOY_MARKER="${ACME_HOME}/.syno_cert_deployed" # 「已部署」标记
RAW_LOG="${ACME_HOME}/acme-raw.log"              # acme 英文原始日志
CRON_LOG="${ACME_HOME}/acme-cron.log"            # DSM 任务计划续签日志
SELF="$(cd "$(dirname "$0")" >/dev/null 2>&1 && pwd)/$(basename "$0")"
log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
run_acme() {
  # 用法：run_acme "中文动作" <acme 参数...>；acme 原始英文输出写入 RAW_LOG，只在日志里显示中文摘要
  # 任务进行中显示动态进度条（终端）或每 10 秒一条进行中日志（任务计划等非终端）
  local desc="$1"; shift
  local out rc _tmp _pid _start _elapsed _pos _bar _i
  _tmp="$(mktemp)"
  "$ACME_BIN" "$@" >"$_tmp" 2>&1 &
  _pid=$!
  _start="$(date +%s)"
  while kill -0 "$_pid" 2>/dev/null; do
    _elapsed=$(( $(date +%s) - _start ))
    if [ -t 1 ]; then
      _pos=$(( _elapsed % 20 ))
      _bar=""
      for _i in $(seq 0 19); do
        if [ "$_i" -eq "$_pos" ]; then _bar="${_bar}█"; else _bar="${_bar}░"; fi
      done
      printf '\r[%s] %s [%s] %ds ' "$(date '+%H:%M:%S')" "$desc" "$_bar" "$_elapsed"
    elif [ "$_elapsed" -gt 0 ] && [ $(( _elapsed % 10 )) -eq 0 ]; then
      log "… ${desc} 进行中（已 ${_elapsed}s）"
    fi
    sleep 1
  done
  if wait "$_pid"; then rc=0; else rc=$?; fi
  [ -t 1 ] && printf '\r%*s\r' 80 ''
  out="$(cat "$_tmp")"; rm -f "$_tmp"
  LAST_ACME_OUT="$out"
  printf '===== [%s] %s =====\n%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$desc" "$out" >>"$RAW_LOG"
  if [ "$rc" -ne 0 ]; then
    if [ "$rc" != "${ACME_SKIP_RC:-}" ]; then
      log "✗ ${desc} 失败（退出码 $rc）；英文详情见 ${RAW_LOG}"
    fi
    return "$rc"
  fi
  log "✓ ${desc} 完成（$(( $(date +%s) - _start ))s）"
  return 0
}
cert_conf_file() {
  if [ -f "${ACME_HOME}/${CERT_ID}_ecc/${CERT_ID}.conf" ]; then
    echo "${ACME_HOME}/${CERT_ID}_ecc/${CERT_ID}.conf"
  elif [ -f "${ACME_HOME}/${CERT_ID}/${CERT_ID}.conf" ]; then
    echo "${ACME_HOME}/${CERT_ID}/${CERT_ID}.conf"
  fi
}
cert_next_renew() {
  local conf; conf="$(cert_conf_file)"
  [ -n "$conf" ] || return 0
  grep '^Le_NextRenewTimeStr=' "$conf" 2>/dev/null | head -1 | cut -d= -f2- | tr -d "'"
}
print_cert_summary() {
  local next
  if [ -z "$(cert_conf_file)" ]; then
    log "未找到证书配置：${CERT_ID}"
    return 0
  fi
  next="$(cert_next_renew)"
  log "证书标识：${CERT_ID}"
  log "到期/下次续签时间：${next:-（未知）}"
}

# ---------- 通用函数 ----------
require_root() {
  [ "$(id -u)" -eq 0 ] || { echo "请用 root 运行： sudo bash $0"; exit 1; }
}

check_config() {
  case "$CF_Token" in
    *在这里填*) echo "请先编辑脚本，填写 CF_Token 后再运行"; exit 1;;
  esac
  if [ "$DSM_USE_TEMP_ADMIN" != "yes" ]; then
    # 显式回退到已有管理员凭据时才要求填写（临时管理员模式不存明文、不静默回退）
    if [ -z "$DSM_USER" ] || [ -z "$DSM_PASS" ]; then
      echo "DSM_USE_TEMP_ADMIN=no 时必须填写 DSM_USER 和 DSM_PASS；或改回 yes 用临时管理员免存凭据"; exit 1
    fi
    case "$DSM_PASS" in
      *在这里填*) echo "请先编辑脚本，填写 DSM_PASS 后再运行"; exit 1;;
    esac
  fi
  case "$ACME_EMAIL" in
    *@example.com|*@example.org) echo "ACME_EMAIL 不能用 example.com（LE 会拒绝注册），请填真实邮箱"; exit 1;;
  esac
}

install_acme() {
  if [ -x "$ACME_BIN" ]; then
    echo ">> acme.sh 已就绪：$("$ACME_BIN" --version 2>/dev/null | tail -1)"
    return 0
  fi
  download_install_acme "安装"
}

# 下载 tarball 并安装/覆盖升级 acme.sh（证书与配置在 ACME_HOME 下，覆盖安装不动它们）
download_install_acme() {
  local _verb="$1"
  if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
    echo "   ✗ 需要 curl 或 wget 才能安装 acme.sh"; exit 1
  fi
  local TMP_DIR="/tmp/acme_install_$$" installed="" url _src_bin _src_dir attempt
  rm -rf "$TMP_DIR"; mkdir -p "$TMP_DIR"
  for attempt in 1 2 3; do
    echo ">> ${_verb} acme.sh ...（第 ${attempt}/3 次）"
    for url in "${ACME_TARBALL_URL:-}" "https://github.com/acmesh-official/acme.sh/archive/master.tar.gz"; do
      if [ -z "$url" ]; then continue; fi
      echo "   下载：$url"
      if command -v curl >/dev/null 2>&1; then
        curl -fSLk --retry 3 --retry-delay 2 "$url" -o "$TMP_DIR/acme.tar.gz" || { echo "   ✗ 下载失败，换下一个源"; continue; }
      else
        wget --no-check-certificate -q "$url" -O "$TMP_DIR/acme.tar.gz" || { echo "   ✗ 下载失败，换下一个源"; continue; }
      fi
      if [ ! -s "$TMP_DIR/acme.tar.gz" ]; then echo "   ✗ 文件为空，换下一个源"; continue; fi
      rm -rf "$TMP_DIR/src"; mkdir -p "$TMP_DIR/src"
      tar xzf "$TMP_DIR/acme.tar.gz" -C "$TMP_DIR/src" || { echo "   ✗ 解压失败，换下一个源"; continue; }
      _src_bin="$(find "$TMP_DIR/src" -type f -name acme.sh 2>/dev/null | head -1)"
      if [ -z "$_src_bin" ] || [ ! -f "$_src_bin" ]; then echo "   ✗ 包结构不对，换下一个源"; continue; fi
      _src_dir="$(dirname "$_src_bin")"
      chmod +x "$_src_bin" 2>/dev/null || true
      echo "   ${_verb}：sh acme.sh --install --nocron --noprofile"
      if ( cd "$_src_dir" && sh ./acme.sh --install --nocron --noprofile --home "$ACME_HOME" -m "$ACME_EMAIL" >"$TMP_DIR/install.log" 2>&1 ); then
        installed=1; break
      else
        echo "   ✗ ${_verb}失败，错误如下（末尾几行）："; tail -8 "$TMP_DIR/install.log" 2>/dev/null || true; echo "   （换下一个源重试）"
      fi
    done
    if [ -n "$installed" ]; then break; fi
    echo "   本次未完成，3 秒后重试 ..."; sleep 3
  done
  rm -rf "$TMP_DIR"
  if [ -f "$ACME_BIN" ] && [ ! -x "$ACME_BIN" ]; then chmod +x "$ACME_BIN" 2>/dev/null || true; fi
  [ -x "$ACME_BIN" ] || { echo "acme.sh ${_verb}失败（多次重试仍失败），请检查网络或 ACME_TARBALL_URL 后重跑"; exit 1; }
  echo ">> acme.sh 已就绪：$("$ACME_BIN" --version 2>/dev/null | tail -1)"
}

write_env() {
  (
    umask 077
    {
      echo "export CF_Token=\"${CF_Token}\""
      if [ "$DSM_USE_TEMP_ADMIN" = "yes" ]; then
        # 临时管理员：钩子用群晖内置工具自动建临时管理员、部署后删除，不需也不保存管理员凭据
        echo 'export SYNO_USE_TEMP_ADMIN="1"'
      else
        echo "export SYNO_USERNAME=\"${DSM_USER}\""
        echo "export SYNO_PASSWORD=\"${DSM_PASS}\""
        echo "export SYNO_Username=\"${DSM_USER}\""
        echo "export SYNO_Password=\"${DSM_PASS}\""
        if [ -n "$DSM_DEVICE_NAME" ]; then
          echo "export SYNO_DEVICE_NAME=\"${DSM_DEVICE_NAME}\""
          echo "export SYNO_DEVICE_ID=\"${DSM_DEVICE_ID}\""
          echo "export SYNO_Device_Name=\"${DSM_DEVICE_NAME}\""
          echo "export SYNO_Device_ID=\"${DSM_DEVICE_ID}\""
        fi
      fi
      echo "export SYNO_CERTIFICATE=\"${DSM_CERT_DESC}\""
      echo "export SYNO_SCHEME=\"${DSM_SCHEME}\""
      echo 'export SYNO_HOSTNAME="localhost"'
      echo "export SYNO_PORT=\"${DSM_PORT}\""
      echo 'export SYNO_CREATE="1"'
      echo "export SYNO_Certificate=\"${DSM_CERT_DESC}\""
      echo "export SYNO_Scheme=\"${DSM_SCHEME}\""
      echo 'export SYNO_Hostname="localhost"'
      echo "export SYNO_Port=\"${DSM_PORT}\""
      echo 'export SYNO_Create="1"'
    } > "$ENV_FILE"
  )
  chmod 600 "$ENV_FILE"
  # 清掉当前进程里可能残留的旧凭据变量，避免临时管理员模式误用
  if [ "$DSM_USE_TEMP_ADMIN" = "yes" ]; then
    unset SYNO_USERNAME SYNO_PASSWORD SYNO_Username SYNO_Password SYNO_DEVICE_NAME SYNO_DEVICE_ID SYNO_Device_Name SYNO_Device_ID
  fi
  # shellcheck disable=SC1090
  . "$ENV_FILE"
  # 临时管理员模式：清除 acme 以前保存的管理员凭据（旧版部署会明文存进证书 conf）
  if [ "$DSM_USE_TEMP_ADMIN" = "yes" ]; then
    local _conf
    for _conf in "${ACME_HOME}"/*/*.conf "${ACME_HOME}/account.conf"; do
      [ -f "$_conf" ] || continue
      if grep -qE '^SAVED_SYNO_(Username|Password|USERNAME|PASSWORD|DEVICE_ID|Device_ID|TOTP_SECRET)=' "$_conf" 2>/dev/null; then
        sed -i -E '/^SAVED_SYNO_(Username|Password|USERNAME|PASSWORD|DEVICE_ID|Device_ID|TOTP_SECRET)=/d' "$_conf"
        log "已清除 acme 保存的旧 DSM 管理员凭据：${_conf}"
      fi
    done
  fi
}

build_cert_id() {
  DOMAIN_ARGS=()
  CERT_ID=""
  if [ "$INCLUDE_APEX" = "yes" ]; then
    DOMAIN_ARGS+=(-d "$DOMAIN"); CERT_ID="$DOMAIN"
  fi
  if [ "$INCLUDE_WILDCARD" = "yes" ]; then
    DOMAIN_ARGS+=(-d "*.${DOMAIN}")
    [ -z "$CERT_ID" ] && CERT_ID="*.${DOMAIN}"
  fi
  [ "${#DOMAIN_ARGS[@]}" -gt 0 ] || { echo "INCLUDE_APEX 和 INCLUDE_WILDCARD 不能都为 no，至少要签一个域名"; exit 1; }
  [ -n "${QUIET_CERT_ID:-}" ] || echo ">> 证书标识：${CERT_ID}"
}

cert_exists() {
  [ -d "${ACME_HOME}/${CERT_ID}_ecc" ] || [ -d "${ACME_HOME}/${CERT_ID}" ]
}

# 部署到 DSM + 同步到目录。$1=force 时强制，否则仅在「新签发 / 从未成功部署过」时执行。
deploy_and_sync() {
  local force="${1:-}" need="" _ref_dir _f
  if [ -n "${CERT_JUST_ISSUED:-}" ] || [ ! -f "$DEPLOY_MARKER" ] || [ -n "$force" ]; then
    need=1
  fi
  if [ -z "$need" ]; then
    log "证书未变化，跳过部署到 DSM 与同步（如需强制：bash $0 redeploy）"
    return 0
  fi
  run_acme "[部署] 部署证书到群晖 DSM" --deploy -d "$CERT_ID" --deploy-hook synology_dsm
  if [ "$DSM_USE_TEMP_ADMIN" = "yes" ]; then
    log "临时管理员部署完成（钩子应已自动删除临时管理员；若曾中断部署，请到控制面板→用户与群组确认无残留临时管理员）"
  fi
  if [ -n "$EXTRA_CERT_DIR" ]; then
    local _dir
    for _dir in ${EXTRA_CERT_DIR//,/ }; do
      log "同步证书到：${_dir}"
      mkdir -p "$_dir"
      run_acme "[同步] 同步证书到目录 ${_dir}" --install-cert -d "$CERT_ID" \
        --key-file       "${_dir}/${DOMAIN}.key" \
        --fullchain-file "${_dir}/${DOMAIN}.fullchain.cer" \
        --cert-file      "${_dir}/${DOMAIN}.cer" \
        --ca-file        "${_dir}/${DOMAIN}.ca.cer"
      _ref_dir="$(dirname "$_dir")"
      if stat -c '%u:%g' "$_ref_dir" >/dev/null 2>&1; then
        chown -R "$(stat -c '%u:%g' "$_ref_dir")" "$_dir" 2>/dev/null || true
      fi
      if command -v synoacltool >/dev/null 2>&1; then
        synoacltool -enforce-inherit "$_dir" >/dev/null 2>&1 || true
        for _f in "$_dir"/*; do
          [ -f "$_f" ] || continue
          synoacltool -enforce-inherit "$_f" >/dev/null 2>&1 || true
        done
      fi
    done
  fi
  touch "$DEPLOY_MARKER"
  if [ -n "$EXTRA_CERT_DIR" ]; then
    log "部署与同步完成"
  else
    log "部署完成（未配置同步目录 EXTRA_CERT_DIR，已跳过复制）"
  fi
}

print_summary() {
  echo ""
  print_cert_summary
  echo ""
  echo "======================================================================"
  echo "【定时任务】群晖没有 crontab，请用 DSM「任务计划」每天运行一次“自动”（首次自动签发，之后到期才续签）："
  echo "  控制面板 → 任务计划 → 新增 → 计划的任务 → 用户定义的脚本"
  echo "    · 用户：root"
  echo "    · 计划：每天 03:00（时间自定）"
  echo "    · 脚本（整段复制进“任务脚本”）："
  echo "        /bin/bash \"${SELF}\" auto 2>&1 | tee -a ${CRON_LOG}"
  echo "  （auto：证书不存在→首次签发+部署+同步；已存在→仅到期续签、未到期跳过；不依赖系统 cron）"
  echo "  （tee 会同时写入上面日志并输出到标准输出；群晖「任务计划」可在前台控制是否把运行结果发邮件）"
  echo "======================================================================"
  echo ""
  echo "【必做一次】打开 DSM → 控制面板 → 安全性 → 证书："
  echo "  1) 新证书（描述名 ${DSM_CERT_DESC}）首次不会自动成为默认，请手动点【设为默认】；"
  echo "  2) 给需要它的服务（反向代理 / Synology Drive 等）确认已绑定该证书。"
  echo "======================================================================"
}

# ---------- 各操作 ----------
do_issue() {
  check_config
  install_acme
  "$ACME_BIN" --set-default-ca --server letsencrypt >/dev/null 2>&1 || true
  write_env
  build_cert_id
  CERT_JUST_ISSUED=""
  if cert_exists; then
    log "证书已存在，跳过签发"
  else
    log "开始通过 Cloudflare DNS-01 签发证书 ..."
    run_acme "[签发] 签发证书" --issue --dns dns_cf "${DOMAIN_ARGS[@]}"
    CERT_JUST_ISSUED=1
  fi
  deploy_and_sync
  print_summary
}

do_reissue() {
  check_config
  install_acme
  "$ACME_BIN" --set-default-ca --server letsencrypt >/dev/null 2>&1 || true
  write_env
  build_cert_id
  log "开始强制重新签发证书（无视到期时间，会生成新私钥）..."
  run_acme "[签发] 强制重新签发证书" --issue --dns dns_cf "${DOMAIN_ARGS[@]}" --force
  CERT_JUST_ISSUED=1
  deploy_and_sync 1
  print_summary
}

do_renew() {
  check_config
  if [ ! -x "$ACME_BIN" ]; then echo "acme.sh 未安装，请先执行『首次签发』"; exit 1; fi
  write_env
  build_cert_id
  mkdir -p "$ACME_HOME"
  log "开始续签检查（仅对临近/到期证书续签，未到期自动跳过）..."
  local out rc _next
  rc=0; ACME_SKIP_RC=2 run_acme "[续签] 续签检查" --renew -d "$CERT_ID" --home "$ACME_HOME" || rc=$?
  out="${LAST_ACME_OUT:-}"
  # acme.sh 退出码：0=已续签成功；2=RENEW_SKIP(未到期，正常跳过)；其它=真正出错
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 2 ]; then
    log "✗ 续签失败（退出码 $rc）；英文详情见 $RAW_LOG"
    return 1
  fi
  if [ "$rc" -eq 2 ] || printf '%s' "$out" | grep -qiE 'skip|not yet|next renewal'; then
    _next="$(cert_next_renew)"
    if [ -n "$_next" ]; then log "证书尚未到期，本次无需续签；下次续签时间：$_next"; else log "证书尚未到期，本次无需续签。"; fi
  else
    log "续签已完成，重新部署到 DSM 并同步到全部目录 ..."
    # acme.sh 只保存最后一次 --install-cert 的目录，多目录同步须由脚本逐个执行
    deploy_and_sync 1
  fi
  log "结束。"
}

do_auto() {
  # 自动：证书不存在→首次签发；已存在且已部署→续签（到期才续）；已存在但未部署→补部署
  check_config
  QUIET_CERT_ID=1 build_cert_id
  if cert_exists && [ -f "$DEPLOY_MARKER" ]; then
    do_renew
  else
    do_issue
  fi
}

do_deploy_only() {
  check_config
  if [ ! -x "$ACME_BIN" ]; then log "acme.sh 未安装，请先执行『首次签发』"; exit 1; fi
  write_env
  build_cert_id
  if ! cert_exists; then log "证书尚未签发，无法仅部署；请先执行『首次签发』"; exit 1; fi
  CERT_JUST_ISSUED=""
  deploy_and_sync 1
}

do_upgrade_acme() {
  check_config
  if [ -x "$ACME_BIN" ]; then
    echo ">> 当前 acme.sh：$("$ACME_BIN" --version 2>/dev/null | tail -1)"
  else
    echo ">> acme.sh 未安装，将直接安装最新版"
  fi
  download_install_acme "升级"
  # 清掉手动 --days 钉进证书 conf 的 Le_RenewalDays：升级不删它，不清则续期仍按旧天数
  local _conf _n=0
  for _conf in "$ACME_HOME"/*/*.conf; do
    [ -f "$_conf" ] || continue
    if grep -q '^Le_RenewalDays=' "$_conf"; then
      sed -i '/^Le_RenewalDays=/d' "$_conf" && _n=$((_n+1)) && echo ">> 已清除 $_conf 里的 Le_RenewalDays（续期改按新版默认）"
    fi
  done
  [ "$_n" -eq 0 ] && echo ">> 证书配置里没有 Le_RenewalDays，续期按新版默认"
  echo ">> 完成。续期时间下次 auto/renew 检查时按新版规则计算。"
}

do_uninstall() {
  echo "==== 卸载：将删除 ${ACME_HOME}（含 acme.sh 与证书），不影响 DSM 和其他目录 ===="
  printf "确认请输入 YES（其它任意输入取消）："
  read -r _ans || true
  if [ "$_ans" != "YES" ]; then echo "已取消，未做任何更改。"; exit 0; fi
  echo ">> 删除 ${ACME_HOME} ..."
  rm -rf "$ACME_HOME"
  echo "完成。"
}

show_menu() {
  echo "请选择操作："
  echo "  1) 首次签发证书（签发 + 部署到 DSM + 同步到目录）"
  echo "  2) 续签证书（到期续签，成功自动重新部署 + 同步）"
  echo "  3) 强制重新签发证书（强制重签 + 部署 + 同步）"
  echo "  4) 卸载（仅删除 ${ACME_HOME}，不动 DSM 和其它目录）"
  echo "  5) 仅重新部署+同步当前证书（不重签）"
  echo "  6) 帮助"
  echo "  7) 自动（未签发则首次签发，已签发则到期续签；放任务计划用）"
  echo "  8) 升级 acme.sh（覆盖升级到最新版，并清除钉住的续期天数）"
}

# ---------- 主调度 ----------
require_root

ACTION="${1:-}"
if [ -z "$ACTION" ]; then
  show_menu
  printf "请输入序号 [1-8]："
  read -r ACTION || true
fi

case "$ACTION" in
  1|issue|first)              do_issue ;;
  2|renew)                    do_renew ;;
  3|reissue|force|--force)    do_reissue ;;
  4|uninstall|-u|--uninstall) do_uninstall ;;
  5|redeploy|deploy|deploy-only) do_deploy_only ;;
  6|help|-h|--help)           show_menu; exit 0 ;;
  7|auto|ensure)              do_auto ;;
  8|upgrade|update)           do_upgrade_acme ;;
  *)
    echo "未识别的操作：${ACTION}"
    show_menu
    exit 1 ;;
esac
