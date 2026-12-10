#!/bin/bash

# 获取系统架构
get_architecture() {
    ARCH=$(uname -m)
    case $ARCH in
        x86_64)
            echo "amd64"
            ;;
        aarch64|arm64)
            echo "arm64"
            ;;
        *)
            echo "amd64"  # 默认使用 amd64
            ;;
    esac
}

# 构建下载地址
build_download_url() {
    local ARCH=$(get_architecture)
    echo "https://github.com/Teminuosi/Tms/releases/latest/download/gost-${ARCH}"
}

INSTALL_DIR="/etc/gost"
FORCE_CN=0                                       # -c 强制走国内 GitHub 镜像(国内机器 ipinfo 常超时/失败)
GH_MIRROR="${GH_MIRROR:-https://ghfast.top/}"    # 国内 GitHub 加速镜像,可用环境变量覆盖



# 显示菜单
show_menu() {
  echo "==============================================="
  echo "              管理脚本"
  echo "==============================================="
  echo "请选择操作："
  echo "1. 安装"
  echo "2. 更新"  
  echo "3. 卸载"
  echo "4. 退出"
  echo "==============================================="
}

# 删除脚本自身
delete_self() {
  echo ""
  echo "🗑️ 操作已完成，正在清理脚本文件..."
  SCRIPT_PATH="$(readlink -f "$0" 2>/dev/null || realpath "$0" 2>/dev/null || echo "$0")"
  sleep 1
  rm -f "$SCRIPT_PATH" && echo "✅ 脚本文件已删除" || echo "❌ 删除脚本文件失败"
}

# 检查并安装 tcpkill
check_and_install_tcpkill() {
  # 检查 tcpkill 是否已安装
  if command -v tcpkill &> /dev/null; then
    return 0
  fi
  
  # 检测操作系统类型
  OS_TYPE=$(uname -s)
  
  # 检查是否需要 sudo
  if [[ $EUID -ne 0 ]]; then
    SUDO_CMD="sudo"
  else
    SUDO_CMD=""
  fi
  
  if [[ "$OS_TYPE" == "Darwin" ]]; then
    if command -v brew &> /dev/null; then
      brew install dsniff &> /dev/null
    fi
    return 0
  fi
  
  # 检测 Linux 发行版并安装对应的包
  if [ -f /etc/os-release ]; then
    . /etc/os-release
    DISTRO=$ID
  elif [ -f /etc/redhat-release ]; then
    DISTRO="rhel"
  elif [ -f /etc/debian_version ]; then
    DISTRO="debian"
  else
    return 0
  fi
  
  # tcpkill 只是可选的(没有它 gost 照常转发)。以前这里 apt 输出全丢、不设超时:
  # 机器刚重启时系统自动更新占着 apt 锁、或 apt 弹交互提示,脚本就一直干等,客户端卡在「开始安装 GOST」(2026-12-10 车友反馈)。
  # 现在:先说一声在干什么,不弹交互,每条命令最多等 PKG_WAIT 秒,装不上就跳过。
  echo "🔧 安装 tcpkill(可选组件,最多等 $((PKG_WAIT * 2 / 60)) 分钟,装不上就跳过)..."
  local TO=""
  command -v timeout &> /dev/null && TO="timeout -k 10 $PKG_WAIT"
  case $DISTRO in
    ubuntu|debian)
      $SUDO_CMD $TO env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get update < /dev/null &> /dev/null
      $SUDO_CMD $TO env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get install -y -o DPkg::Lock::Timeout=60 -o Dpkg::Options::=--force-confold dsniff < /dev/null &> /dev/null
      ;;
    centos|rhel|fedora)
      if command -v dnf &> /dev/null; then
        $SUDO_CMD $TO dnf install -y dsniff < /dev/null &> /dev/null
      elif command -v yum &> /dev/null; then
        $SUDO_CMD $TO yum install -y dsniff < /dev/null &> /dev/null
      fi
      ;;
    alpine)
      $SUDO_CMD $TO apk add --no-cache dsniff < /dev/null &> /dev/null
      ;;
    arch|manjaro)
      $SUDO_CMD $TO pacman -S --noconfirm dsniff < /dev/null &> /dev/null
      ;;
    opensuse*|sles)
      $SUDO_CMD $TO zypper --non-interactive install -y dsniff < /dev/null &> /dev/null
      ;;
    gentoo)
      $SUDO_CMD $TO emerge --ask=n net-analyzer/dsniff < /dev/null &> /dev/null
      ;;
    void)
      $SUDO_CMD $TO xbps-install -Sy dsniff < /dev/null &> /dev/null
      ;;
  esac
  if command -v tcpkill &> /dev/null; then
    echo "✅ tcpkill 已装好"
  else
    echo "⚠️ tcpkill 没装上(不影响转发),跳过"
  fi
  return 0
}
PKG_WAIT=90


# 获取用户输入的配置参数
get_config_params() {
  if [[ -z "$SERVER_ADDR" || -z "$SECRET" ]]; then
    echo "请输入配置参数："
    
    if [[ -z "$SERVER_ADDR" ]]; then
      read -p "服务器地址: " SERVER_ADDR
    fi
    
    if [[ -z "$SECRET" ]]; then
      read -p "密钥: " SECRET
    fi
    
    if [[ -z "$SERVER_ADDR" || -z "$SECRET" ]]; then
      echo "❌ 参数不完整，操作取消。"
      exit 1
    fi
  fi
}

# 解析命令行参数
while getopts "a:s:c" opt; do
  case $opt in
    a) SERVER_ADDR="$OPTARG" ;;
    s) SECRET="$OPTARG" ;;
    c) FORCE_CN=1 ;;
    *) echo "❌ 无效参数"; exit 1 ;;
  esac
done

# 计算 gost 下载地址(国内或 -c 时走镜像;ipinfo 检测加超时,避免无网时卡死)
DOWNLOAD_URL=$(build_download_url)
if [ "$FORCE_CN" = "1" ]; then
  COUNTRY="CN"
else
  COUNTRY=$(curl -s --max-time 5 https://ipinfo.io/country 2>/dev/null || echo "")
fi
if [ "$COUNTRY" = "CN" ]; then
  DOWNLOAD_URL="${GH_MIRROR}${DOWNLOAD_URL}"
  echo "🌏 使用国内镜像: ${GH_MIRROR}"
fi

# 下载 gost 到临时文件并校验:必须是本机架构的 ELF 程序、大小正常。
# 镜像 / GitHub 出错时回的是网页,以前会被当成程序装上去,gost 起不来、转发全断。
# 不合格:删掉临时文件、返回 1,现有程序和服务一概不动。
MIN_GOST_SIZE=5000000
download_gost() {
  local dest="$1" arch want magic mach size
  rm -f "$dest"
  if ! curl -fL --retry 2 --connect-timeout 15 "$DOWNLOAD_URL" -o "$dest"; then
    echo "❌ 下载失败(网络不通,或下载地址返回了错误): $DOWNLOAD_URL"
    rm -f "$dest"
    return 1
  fi
  arch=$(get_architecture)
  case "$arch" in
    arm64) want="b700" ;;   # ELF e_machine = EM_AARCH64
    *)     want="3e00" ;;   # ELF e_machine = EM_X86_64
  esac
  magic=$(head -c 4 "$dest" 2>/dev/null | od -An -tx1 | tr -d ' \n')
  mach=$(od -An -tx1 -j 18 -N 2 "$dest" 2>/dev/null | tr -d ' \n')
  size=$(wc -c < "$dest" 2>/dev/null | tr -d ' ')
  if [[ "$magic" != "7f454c46" ]]; then
    echo "❌ 下载到的不是 gost 程序(多半是镜像或 GitHub 返回了错误页),已丢弃;现有程序和服务没有改动。"
    rm -f "$dest"
    return 1
  fi
  if [[ "$mach" != "$want" ]]; then
    echo "❌ 下载到的 gost 架构不对(本机需要 ${arch}),已丢弃;现有程序和服务没有改动。"
    rm -f "$dest"
    return 1
  fi
  if [[ -z "$size" || "$size" -lt "$MIN_GOST_SIZE" ]]; then
    echo "❌ 下载到的 gost 文件太小(${size:-0} 字节),可能不完整,已丢弃;现有程序和服务没有改动。"
    rm -f "$dest"
    return 1
  fi
  chmod +x "$dest"
  echo "🔍 校验通过: ${arch} 程序,大小 $((size / 1024 / 1024)) MB"
  return 0
}

# 等几秒确认 gost 真的稳定在跑:等 3 秒,再连着 3 次(隔 5 秒)都 active、主进程 PID 没变(崩了被 systemd 拉起来 PID 会变)、
# NRestarts 不涨(CentOS 7 的 systemd 219 没有 NRestarts,取到空,就只看 PID)
gost_stays_active() {
  local i ok=0 pid last="" n0
  sleep 3
  n0=$(systemctl show -p NRestarts gost 2>/dev/null | cut -d= -f2)
  for i in 1 2 3 4 5 6; do
    if systemctl is-active --quiet gost 2>/dev/null; then
      pid=$(systemctl show -p MainPID gost 2>/dev/null | cut -d= -f2)
      pid="${pid:-0}"
      if [[ "$pid" != "0" && "$pid" = "$last" && "$(systemctl show -p NRestarts gost 2>/dev/null | cut -d= -f2)" = "$n0" ]]; then
        ok=$((ok + 1))
      else
        ok=1
        n0=$(systemctl show -p NRestarts gost 2>/dev/null | cut -d= -f2)
      fi
      last="$pid"
      [[ $ok -ge 3 ]] && return 0
    else
      ok=0
      last=""
    fi
    sleep 5
  done
  return 1
}

# 从 gost 日志里读版本号(节点连上面板时写 version=x.y.z)。那行日志带着节点密钥,只摘版本号,绝不整行打印
gost_log_version() {
  journalctl -u gost --no-pager --since "$1" 2>/dev/null | grep -o 'version=[0-9][0-9.]*' | tail -n 1 | cut -d= -f2
}

# 安装功能
install_gost() {
  echo "🚀 开始安装 GOST..."
  get_config_params

    # 检查并安装 tcpkill
  check_and_install_tcpkill
  

  local new_dir=0
  [[ -d "$INSTALL_DIR" ]] || new_dir=1
  mkdir -p "$INSTALL_DIR"

  # 下载 gost(先下到临时文件并校验;不合格就停在这里:不停旧服务、不删旧程序、不写配置和服务)
  echo "⬇️ 下载 gost 中..."
  if ! download_gost "$INSTALL_DIR/gost.new"; then
    echo "❌ 下载失败，请检查网络或下载链接。"
    [[ "$new_dir" = 1 ]] && rmdir "$INSTALL_DIR" 2>/dev/null
    return 1
  fi

  # 停止并禁用已有服务
  if systemctl list-units --full -all | grep -Fq "gost.service"; then
    echo "🔍 检测到已存在的gost服务"
    systemctl stop gost 2>/dev/null && echo "🛑 停止服务"
    systemctl disable gost 2>/dev/null && echo "🚫 禁用自启"
  fi

  # 删除旧文件
  [[ -f "$INSTALL_DIR/gost" ]] && echo "🧹 删除旧文件 gost" && rm -f "$INSTALL_DIR/gost"

  mv "$INSTALL_DIR/gost.new" "$INSTALL_DIR/gost"
  chmod +x "$INSTALL_DIR/gost"
  echo "✅ 下载完成"

  # 写入 config.json (安装时总是创建新的)
  CONFIG_FILE="$INSTALL_DIR/config.json"
  echo "📄 创建新配置: config.json"
  cat > "$CONFIG_FILE" <<EOF
{
  "addr": "$SERVER_ADDR",
  "secret": "$SECRET"
}
EOF

  # 写入 gost.json
  GOST_CONFIG="$INSTALL_DIR/gost.json"
  if [[ -f "$GOST_CONFIG" ]]; then
    echo "⏭️ 跳过配置文件: gost.json (已存在)"
  else
    echo "📄 创建新配置: gost.json"
    cat > "$GOST_CONFIG" <<EOF
{}
EOF
  fi

  # 加强权限
  chmod 600 "$INSTALL_DIR"/*.json

  # 创建 systemd 服务
  SERVICE_FILE="/etc/systemd/system/gost.service"
  cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=Gost Proxy Service
After=network.target

[Service]
WorkingDirectory=$INSTALL_DIR
ExecStart=$INSTALL_DIR/gost
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF

  # 启动服务
  systemctl daemon-reload
  systemctl enable gost
  systemctl start gost

  # 检查状态
  echo "🔄 检查服务状态..."
  if gost_stays_active; then
    echo "✅ 安装完成，gost服务已启动并设置为开机启动。"
    echo "📁 配置目录: $INSTALL_DIR"
    echo "🔧 服务状态: $(systemctl is-active gost)"
  else
    echo "❌ gost服务启动失败，请执行以下命令查看日志："
    echo "journalctl -u gost -f"
    return 1
  fi
}

# 更新功能
update_gost() {
  echo "🔄 开始更新 GOST..."
  
  if [[ ! -d "$INSTALL_DIR" ]]; then
    echo "❌ GOST 未安装，请先选择安装。"
    return 1
  fi
  
  echo "📥 使用下载地址: $DOWNLOAD_URL"
  
  # 检查并安装 tcpkill
  check_and_install_tcpkill
  
  # 先下载新版本(下到临时文件并校验,不合格就停在这里,现有程序和服务不动)
  echo "⬇️ 下载最新版本..."
  if ! download_gost "$INSTALL_DIR/gost.new"; then
    echo "❌ 下载失败。"
    return 1
  fi

  # 记下更新前服务在不在跑,并备份当前程序(新程序起不来时换回)
  local was_active=0 since ver i
  systemctl is-active --quiet gost 2>/dev/null && was_active=1
  if [[ -f "$INSTALL_DIR/gost" ]]; then
    if ! cp -f "$INSTALL_DIR/gost" "$INSTALL_DIR/gost.bak"; then
      echo "❌ 备份当前程序失败(磁盘满了?),没有更新,现有程序和服务没有改动。"
      rm -f "$INSTALL_DIR/gost.new" "$INSTALL_DIR/gost.bak"
      return 1
    fi
    echo "💾 已备份当前程序: $INSTALL_DIR/gost.bak"
  fi

  # 停止服务
  if systemctl list-units --full -all | grep -Fq "gost.service"; then
    echo "🛑 停止 gost 服务..."
    systemctl stop gost
  fi

  # 替换文件
  mv "$INSTALL_DIR/gost.new" "$INSTALL_DIR/gost"
  chmod +x "$INSTALL_DIR/gost"

  # 重启服务
  since=$(date '+%Y-%m-%d %H:%M:%S')
  echo "🔄 重启服务..."
  systemctl start gost

  # 确认新程序真的起来了;原来在跑、现在起不来 → 换回旧程序
  if ! gost_stays_active; then
    if [[ "$was_active" = 1 && -f "$INSTALL_DIR/gost.bak" ]]; then
      echo "❌ 新程序启动失败,正在换回旧版本..."
      systemctl stop gost 2>/dev/null
      cp -f "$INSTALL_DIR/gost.bak" "$INSTALL_DIR/gost"
      chmod +x "$INSTALL_DIR/gost"
      systemctl reset-failed gost 2>/dev/null
      systemctl start gost
      if gost_stays_active; then
        echo "↩️ 已换回旧版本,服务已恢复运行。"
      else
        echo "❌ 换回旧版本后服务仍未运行,请执行以下命令查看日志："
        echo "journalctl -u gost -f"
      fi
      echo "❌ 更新失败,已回滚到更新前的程序。"
      return 1
    fi
    echo "⚠️ gost 服务当前没有在运行(更新前也没有在运行),请执行以下命令查看日志："
    echo "journalctl -u gost -f"
  fi

  # 打印版本(只从日志里摘 version=x.y.z;不执行 gost -V:TMS 的 gost 没有 -V,在 /etc/gost 里跑会起第二个节点)
  ver=""
  for i in 1 2 3; do
    ver=$(gost_log_version "$since")
    [[ -n "$ver" ]] && break
    sleep 2
  done
  echo "🔎 新版本：${ver:-暂未读到(节点连上面板后会写进日志)}"

  echo "✅ 更新完成，服务已重新启动。"
}

# 卸载功能
uninstall_gost() {
  echo "🗑️ 开始卸载 GOST..."
  
  read -p "确认卸载 GOST 吗？此操作将删除所有相关文件 (y/N): " confirm
  if [[ "$confirm" != "y" && "$confirm" != "Y" ]]; then
    echo "❌ 取消卸载"
    return 0
  fi

  # 停止并禁用服务
  if systemctl list-units --full -all | grep -Fq "gost.service"; then
    echo "🛑 停止并禁用服务..."
    systemctl stop gost 2>/dev/null
    systemctl disable gost 2>/dev/null
  fi

  # 协议功能会在本机装 sing-box(服务文件在 /etc/systemd/system,不在安装目录里),
  # 不一起清掉的话:二进制被删、服务还注册着 → systemd 会一直重启失败刷日志
  if systemctl list-units --full -all | grep -Fq "sing-box.service"; then
    echo "🛑 停止并禁用 sing-box 服务..."
    systemctl stop sing-box 2>/dev/null
    systemctl disable sing-box 2>/dev/null
  fi

  # 删除服务文件
  if [[ -f "/etc/systemd/system/gost.service" ]]; then
    rm -f "/etc/systemd/system/gost.service"
    echo "🧹 删除服务文件"
  fi
  if [[ -f "/etc/systemd/system/sing-box.service" ]]; then
    rm -f "/etc/systemd/system/sing-box.service"
    echo "🧹 删除 sing-box 服务文件"
  fi
  # sing-box 的 systemd 覆盖配置(排查重启限流时可能加过)
  rm -rf /etc/systemd/system/sing-box.service.d 2>/dev/null

  # target 的 .wants 里残留的软链接。正常情况 systemctl disable 会删掉,
  # 但服务本身已经异常、或当初是手工 enable 的话就会留下来 ——
  # 结果是 systemctl list-units --all 里一直挂着一条 not-found,看着像没卸干净
  find /etc/systemd /run/systemd \( -name 'gost.service' -o -name 'sing-box.service' \) -delete 2>/dev/null

  # 删除安装目录(gost 二进制、sing-box 二进制、配置、自签证书都在这里)
  if [[ -d "$INSTALL_DIR" ]]; then
    rm -rf "$INSTALL_DIR"
    echo "🧹 删除安装目录: $INSTALL_DIR"
  fi

  # 重载 systemd 并清掉 failed 记录
  systemctl daemon-reload
  systemctl reset-failed 2>/dev/null

  echo "✅ 卸载完成(gost + sing-box + 配置 + 证书 已全部清除)"
}

# 主逻辑
main() {
  # 如果提供了命令行参数，直接执行安装
  if [[ -n "$SERVER_ADDR" && -n "$SECRET" ]]; then
    install_gost
    rc=$?
    delete_self
    exit $rc
  fi

  # 显示交互式菜单
  while true; do
    show_menu
    read -p "请输入选项 (1-5): " choice
    
    case $choice in
      1)
        install_gost
        rc=$?
        delete_self
        exit $rc
        ;;
      2)
        update_gost
        rc=$?
        delete_self
        exit $rc
        ;;
      3)
        uninstall_gost
        delete_self
        exit 0
        ;;
      4)
        block_protocol
        delete_self
        exit 0
        ;;
      5)
        echo "👋 退出脚本"
        delete_self
        exit 0
        ;;
      *)
        echo "❌ 无效选项，请输入 1-5"
        echo ""
        ;;
    esac
  done
}

# 执行主函数
main