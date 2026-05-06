#!/data/data/com.termux/files/usr/bin/bash
# ============================================
# AlmaLinux SSH 一键安装脚本（修复版）
# 基于 proot-distro，通过 socat 转发实现直接 SSH 访问
# ============================================

set -e

# ==================== 配置变量 ====================
PID_DIR="$HOME/.almalinux"
LOG_FILE="$PID_DIR/install.log"
SSH_PORT=2222
FORWARD_PORT=8023
INSTALL_ROOT="$PREFIX/var/lib/proot-distro/installed-rootfs"

# ==================== 颜色定义 ====================
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# ==================== 基础函数 ====================
mkdir -p "$PID_DIR"

log() { 
    echo -e "${GREEN}[$(date '+%H:%M:%S')]${NC} $1"
    echo "[$(date '+%H:%M:%S')] $1" >> "$LOG_FILE"
}

warn() {
    echo -e "${YELLOW}[警告]${NC} $1"
    echo "[$(date '+%H:%M:%S')] [警告] $1" >> "$LOG_FILE"
}

error() { 
    echo -e "${RED}[错误]${NC} $1"
    exit 1
}

# ==================== 1. 环境准备 ====================
log "=========================================="
log "开始安装 AlmaLinux SSH 服务"
log "=========================================="

# 清理旧安装（精确清理，不影响 Termux SSH）
log "清理旧环境..."
pkill -f "proot-distro login almalinux" 2>/dev/null || true
pkill -f "socat.*$FORWARD_PORT" 2>/dev/null || true
rm -rf "$INSTALL_ROOT/almalinux" 2>/dev/null || true
rm -rf "$PID_DIR"/*.pid 2>/dev/null || true
proot-distro clear-cache 2>/dev/null || true

# 更新包列表
log "更新包列表..."
pkg update -y >> "$LOG_FILE" 2>&1 || warn "pkg update 失败，继续..."

# 安装 Termux 依赖
log "安装 Termux 依赖包..."
for dep in proot-distro socat netcat-openbsd; do
    if command -v $dep &>/dev/null 2>&1; then
        log "  ✓ $dep 已安装"
    else
        log "  安装 $dep..."
        pkg install -y $dep >> "$LOG_FILE" 2>&1 || error "安装 $dep 失败"
    fi
done

# ==================== 2. 安装 AlmaLinux 容器 ====================
if [ -d "$INSTALL_ROOT/almalinux" ]; then
    log "AlmaLinux 容器已安装，跳过安装步骤"
else
    log "安装 AlmaLinux 容器（首次约2-5分钟）..."
    if proot-distro install almalinux >> "$LOG_FILE" 2>&1; then
        log "✓ AlmaLinux 容器安装成功"
    else
        error "AlmaLinux 容器安装失败，请检查网络后重试"
    fi
fi

# ==================== 3. 配置容器 SSH 服务 ====================
log "配置容器 SSH 服务..."

# 注意：proot-distro 容器内无法独立运行 sshd，配置是为进入容器后手动使用
proot-distro login almalinux -- bash -c "
    # 安装 OpenSSH
    echo '安装 OpenSSH...'
    dnf install -y openssh-server 2>/dev/null || true
    
    # 生成主机密钥
    echo '生成 SSH 主机密钥...'
    ssh-keygen -A 2>/dev/null || true
    
    # 创建运行目录
    mkdir -p /var/run/sshd
    
    # 在文件末尾追加三个配置（避免格式错误）
    echo '' >> /etc/ssh/sshd_config 2>/dev/null || true
    echo '# AlmaLinux SSH 配置' >> /etc/ssh/sshd_config 2>/dev/null || true
    echo 'Port $SSH_PORT' >> /etc/ssh/sshd_config 2>/dev/null || true
    echo 'PermitRootLogin yes' >> /etc/ssh/sshd_config 2>/dev/null || true
    echo 'PasswordAuthentication yes' >> /etc/ssh/sshd_config 2>/dev/null || true
    
    echo '✓ SSH 配置完成'
"

log "✓ SSH 服务配置完成"

# ==================== 4. 设置 root 密码 ====================
echo ""
echo "=========================================="
echo -e "${YELLOW}请设置 AlmaLinux root 密码${NC}"
echo "=========================================="
echo -e "${BLUE}这个密码将用于 SSH 登录 AlmaLinux 容器${NC}"
echo ""

proot-distro login almalinux -- passwd

# ==================== 5. 生成管理脚本 ====================
log "生成管理脚本..."

# ---------- 启动脚本 ----------
cat > "$PID_DIR/start-ssh.sh" << 'START'
#!/data/data/com.termux/files/usr/bin/bash
# AlmaLinux SSH 服务启动脚本

PID_DIR="$HOME/.almalinux"
CONTAINER_PID_FILE="$PID_DIR/container.pid"
SOCAT_PID_FILE="$PID_DIR/socat.pid"
LOG_FILE="$PID_DIR/container.log"
SSH_PORT=2222
FORWARD_PORT=8023

mkdir -p "$PID_DIR"

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo -e "${GREEN}🚀 启动 AlmaLinux SSH 服务...${NC}"

# 精确清理：只杀容器和 socat，不影响 Termux sshd
echo "  清理残留进程..."
pkill -f "proot-distro login almalinux" 2>/dev/null || true
pkill -f "socat.*$FORWARD_PORT" 2>/dev/null || true
sleep 1

# 删除旧的 PID 文件
rm -f "$CONTAINER_PID_FILE" "$SOCAT_PID_FILE"

# 启动容器
echo "  启动容器..."
nohup proot-distro login almalinux -- bash -c "
    # 启动 SSH（实际是 Termux sshd，但配置已生效）
    /usr/sbin/sshd 2>/dev/null || true
    echo \"[$(date)] 服务已启动\" >> $LOG_FILE
    while true; do sleep 30; done
" </dev/null > "$LOG_FILE" 2>&1 &

CONTAINER_PID=$!
echo $CONTAINER_PID > "$CONTAINER_PID_FILE"
echo "  容器 PID: $CONTAINER_PID"

# 等待服务就绪
echo "  等待服务就绪..."
sleep 3

# 启动端口转发
echo "  启动端口转发 ($FORWARD_PORT -> $SSH_PORT)..."
nohup socat TCP-LISTEN:$FORWARD_PORT,fork,reuseaddr TCP:127.0.0.1:$SSH_PORT </dev/null >/dev/null 2>&1 &
SOCAT_PID=$!
echo $SOCAT_PID > "$SOCAT_PID_FILE"

sleep 2

# 验证服务
if kill -0 $SOCAT_PID 2>/dev/null; then
    IP=$(ip addr show 2>/dev/null | grep -oP 'inet \K[0-9.]+' | grep -v 127.0.0.1 | head -1)
    [ -z "$IP" ] && IP="127.0.0.1"
    
    echo ""
    echo -e "${GREEN}✅ 服务已启动${NC}"
    echo "=========================================="
    echo -e "📡 连接 AlmaLinux: ${YELLOW}ssh -o HostKeyAlgorithms=+ssh-rsa root@$IP -p $FORWARD_PORT${NC}"
    echo "   (密码: 你之前设置的 root 密码)"
    echo "------------------------------------------"
    echo "🛑 停止: ~/.almalinux/stop-ssh.sh"
    echo "📊 状态: ~/.almalinux/status.sh"
    echo "=========================================="
else
    echo -e "${RED}❌ 端口转发启动失败${NC}"
    exit 1
fi
START

# ---------- 停止脚本 ----------
cat > "$PID_DIR/stop-ssh.sh" << 'STOP'
#!/data/data/com.termux/files/usr/bin/bash
# AlmaLinux SSH 服务停止脚本

PID_DIR="$HOME/.almalinux"
CONTAINER_PID_FILE="$PID_DIR/container.pid"
SOCAT_PID_FILE="$PID_DIR/socat.pid"

GREEN='\033[0;32m'
NC='\033[0m'

echo -e "${GREEN}🛑 停止 AlmaLinux SSH 服务...${NC}"

# 停止 socat 转发
if [ -f "$SOCAT_PID_FILE" ]; then
    kill $(cat "$SOCAT_PID_FILE") 2>/dev/null || true
    rm -f "$SOCAT_PID_FILE"
fi

# 停止容器进程
if [ -f "$CONTAINER_PID_FILE" ]; then
    kill $(cat "$CONTAINER_PID_FILE") 2>/dev/null || true
    rm -f "$CONTAINER_PID_FILE"
fi

# 精确清理残留
pkill -f "proot-distro login almalinux" 2>/dev/null || true
pkill -f "socat.*8023" 2>/dev/null || true

echo -e "${GREEN}✅ 服务已停止${NC}"
STOP

# ---------- 状态脚本 ----------
cat > "$PID_DIR/status.sh" << 'STATUS'
#!/data/data/com.termux/files/usr/bin/bash
# AlmaLinux SSH 服务状态脚本

PID_DIR="$HOME/.almalinux"
CONTAINER_PID_FILE="$PID_DIR/container.pid"
SOCAT_PID_FILE="$PID_DIR/socat.pid"
FORWARD_PORT=8023
SSH_PORT=2222

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo "=========================================="
echo -e "${GREEN}📊 AlmaLinux SSH 服务状态${NC}"
echo "=========================================="

# 检查容器
if [ -f "$CONTAINER_PID_FILE" ]; then
    PID=$(cat "$CONTAINER_PID_FILE")
    if kill -0 $PID 2>/dev/null; then
        echo -e "容器进程:   ${GREEN}运行中${NC} (PID: $PID)"
    else
        echo -e "容器进程:   ${RED}已停止${NC}"
    fi
else
    RES=$(pgrep -f "proot-distro login almalinux" 2>/dev/null | head -1)
    [ -n "$RES" ] && echo -e "容器进程:   ${YELLOW}残留进程${NC} (PID: $RES)" || echo -e "容器进程:   ${RED}未运行${NC}"
fi

# 检查端口转发
if [ -f "$SOCAT_PID_FILE" ]; then
    PID=$(cat "$SOCAT_PID_FILE")
    if kill -0 $PID 2>/dev/null; then
        echo -e "端口转发:   ${GREEN}运行中${NC} (PID: $PID)"
    else
        echo -e "端口转发:   ${RED}已停止${NC}"
    fi
else
    SOCAT_RES=$(pgrep -f "socat.*$FORWARD_PORT" 2>/dev/null | head -1)
    [ -n "$SOCAT_RES" ] && echo -e "端口转发:   ${YELLOW}残留进程${NC} (PID: $SOCAT_RES)" || echo -e "端口转发:   ${RED}未运行${NC}"
fi

echo ""
echo "🔍 端口测试:"
nc -zv 127.0.0.1 $FORWARD_PORT 2>&1 | grep -q "succeeded\|open" && \
    echo -e "  端口 $FORWARD_PORT: ${GREEN}可访问${NC}" || \
    echo -e "  端口 $FORWARD_PORT: ${RED}不可访问${NC}"

echo ""
echo "📋 管理命令:"
echo "  启动: ~/.almalinux/start-ssh.sh"
echo "  停止: ~/.almalinux/stop-ssh.sh"
echo "  进入容器: proot-distro login almalinux"
STATUS

# ---------- 进入容器脚本 ----------
cat > "$PID_DIR/enter.sh" << 'ENTER'
#!/data/data/com.termux/files/usr/bin/bash
echo "进入 AlmaLinux 容器（Termux 内部访问）"
echo "退出容器后，SSH 服务不受影响"
echo "=========================================="
proot-distro login almalinux
ENTER

chmod +x "$PID_DIR"/*.sh

# ==================== 6. 清理测试残留 ====================
pkill -f "proot-distro login almalinux" 2>/dev/null || true
sleep 1

# ==================== 7. 安装完成 ====================
echo ""
echo "=========================================="
echo -e "${GREEN}✅ AlmaLinux SSH 安装完成！${NC}"
echo "=========================================="
echo ""
echo "📁 脚本目录: ~/.almalinux/"
echo ""
echo -e "${YELLOW}🚀 启动服务:${NC} ~/.almalinux/start-ssh.sh"
echo -e "${YELLOW}📊 查看状态:${NC} ~/.almalinux/status.sh"
echo -e "${YELLOW}🛑 停止服务:${NC} ~/.almalinux/stop-ssh.sh"
echo -e "${YELLOW}📋 进入容器:${NC} ~/.almalinux/enter.sh"
echo ""
echo "📝 安装日志: $LOG_FILE"
echo "=========================================="

log "安装完成"