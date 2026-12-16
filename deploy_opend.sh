#!/bin/bash
set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

ENV_FILE=".env"

load_env() {
    local env_path="$1"
    if [[ "$env_path" != /* ]]; then
        env_path="$SCRIPT_DIR/$env_path"
    fi
    if [ -f "$env_path" ]; then
        echo -e "${BLUE}[INFO]${NC} 加载环境变量: $env_path"
        set -a
        source <(grep -v '^#' "$env_path" | grep -v '^$')
        set +a
    else
        echo -e "${RED}[ERROR]${NC} 环境变量文件不存在: $env_path"
        exit 1
    fi
    # 旧的版本变量已废弃（改为单一的 FUTU_OPEND_VERSION），留着会被静默忽略导致版本悄悄变化
    if [ -n "${FUTU_OPEND_PKG_NAME:-}" ] || [ -n "${FUTU_OPEND_DOWNLOAD_URL:-}" ]; then
        echo -e "${RED}[ERROR]${NC} .env 里的 FUTU_OPEND_PKG_NAME / FUTU_OPEND_DOWNLOAD_URL 已弃用，"
        echo "        请改为 FUTU_OPEND_VERSION=<版本号>（如 FUTU_OPEND_VERSION=10.5.6508），不设则用 Dockerfile 默认版本"
        exit 1
    fi
}

COMPOSE_SERVICE="futu-opend"

ensure_network() {
    local network_name="${NETWORK_NAME:-futu-network}"
    if docker network ls --format '{{.Name}}' | grep -q "^${network_name}$"; then
        echo -e "${GREEN}[NETWORK]${NC} 网络 ${network_name} 已存在"
    else
        echo -e "${BLUE}[NETWORK]${NC} 创建网络: ${network_name}"
        docker network create --driver bridge "${network_name}"
        echo -e "${GREEN}[NETWORK]${NC} 网络 ${network_name} 创建成功"
    fi
}

# 需要 stdin 的调用（如 printf ... | compose_exec nc 发验证码）
compose_exec() {
    docker-compose exec -T "${COMPOSE_SERVICE}" "$@"
}

# 查询类调用：屏蔽宿主机 stdin —— docker exec 默认会把它读空，之后的 read 会读到 EOF
compose_query() {
    docker-compose exec -T "${COMPOSE_SERVICE}" "$@" </dev/null
}

compose_exec_interactive() {
    docker-compose exec "${COMPOSE_SERVICE}" "$@"
}

# ── 登录状态（判定逻辑在镜像内 /app/opend_ctl.sh，状态词含义见那里）──
login_status() { compose_query /app/opend_ctl.sh login-status 2>/dev/null | tr -d '\r\n ' || true; }
login_info()   { compose_query /app/opend_ctl.sh login-info 2>/dev/null | tr -d '\r' || true; }

# wait_login_status "A B C" 超时秒 → 轮询到任一状态即回显；超时回显当时状态（可能为空）
wait_login_status() {
    local want=" $1 " timeout="$2" s="" i
    for ((i = 0; i < timeout; i += 2)); do
        s=$(login_status)
        case "$want" in *" $s "*) break ;; esac
        sleep 2
    done
    echo "$s"
}

# 以指定登录模式重建 futu-opend（只动它，不动 captcha-solver；不重新 build）
recreate_login_mode() {
    FUTU_OPEND_LOGIN_MODE="$1" docker-compose up -d --no-build --no-deps --force-recreate "$COMPOSE_SERVICE" >/dev/null </dev/null
}

# ≥10.10 镜像以临时 xml（首登模式）跑着 → 需要切回默认模式(remember)才能自动登录
need_switch_back() {
    case "$(login_info)" in *"tmpl=new"*"mode=xml"*) return 0 ;; esac
    return 1
}

# 首登成功后切回默认登录模式重建，验证「记住密码」自动登录真的成立
finish_first_login() {
    need_switch_back || return 0
    echo -e "${BLUE}[FIRST-LOGIN]${NC} 切回默认登录模式(${FUTU_OPEND_LOGIN_MODE:-auto})重建，验证「记住密码」自动登录..."
    recreate_login_mode "${FUTU_OPEND_LOGIN_MODE:-auto}"
    local s
    s=$(wait_login_status "READY WAIT NEED_FIRST_LOGIN LOCKED" 90)
    case "$s" in
        READY) echo -e "${GREEN}[FIRST-LOGIN]${NC} ✓ 记住密码自动登录成功，之后重启无需再输密码"; return 0 ;;
        WAIT)  echo -e "${YELLOW}[FIRST-LOGIN]${NC} 记住密码登录需短信验证码，见下方提示"; return 0 ;;
        NEED_FIRST_LOGIN)
            echo -e "${RED}[FIRST-LOGIN]${NC} ✗ 首登后切回 remember 仍无记住密码信息 —— 「记住密码」未生效"
            echo -e "${YELLOW}[TIP]${NC} 可在 .env 设 FUTU_OPEND_LOGIN_MODE=xml 固定首登模式后重跑，并反馈此问题"
            return 1 ;;
        *)     echo -e "${RED}[FIRST-LOGIN]${NC} ✗ 切回后状态 ${s:-未知}，请查看日志: $0 opend-logs"; return 1 ;;
    esac
}

show_help() {
    echo -e "${BLUE}FutuOpenD Docker 部署脚本${NC}"
    echo ""
    echo "用法: $0 [选项] [命令]"
    echo ""
    echo "选项:"
    echo "  -e, --env <file>    指定环境变量文件 (默认: .env)"
    echo ""
    echo "容器命令:"
    echo "  start       启动容器"
    echo "  stop        停止容器"
    echo "  restart     重启容器"
    echo "  rebuild     重新构建并启动容器（版本由 .env FUTU_OPEND_VERSION 或 Dockerfile 默认决定）"
    echo "  logs        查看容器日志"
    echo "  status      查看容器状态 + OpenD 登录状态"
    echo "  ps          查看容器状态"
    echo "  exec        进入容器"
    echo ""
    echo "OpenD 命令:"
    echo "  first-login                          首次登录（按 OpenD 版本自适应：≤10.5 输短信验证码；"
    echo "                                       ≥10.10 引导输入一次密码并记住，之后重启自动登录）"
    echo "  login-status                         打印 OpenD 版本 / 登录模式 / 登录状态一行"
    echo "                                       (WAIT 等短信码 / READY 就绪 / NEED_FIRST_LOGIN 需首登 /"
    echo "                                        LOGIN_PROMPT 等输账号 / PASSWORD_PROMPT 等输密码 / LOCKED 锁定)"
    echo "  input_phone_verify_code -code=XXXXXX 直接发送短信验证码"
    echo "  captcha-logs                         查看图形验证码自动识别日志"
    echo "  opend-logs                           查看 OpenD 日志"
    echo ""
    echo "标准流程:"
    echo "  1. $0 rebuild                                  # 构建并启动"
    echo "  2. $0 first-login                              # 首登：输密码(≥10.10 首次) / 输短信验证码"
    echo "  或 $0 input_phone_verify_code -code=123456     # 直接发送验证码"
    echo ""
}

first_login_tip() {
    echo -e "${YELLOW}[TIP]${NC} 首登 / 短信验证 / 需要记住密码: '$0 first-login'（按 OpenD 版本自适应）"
}

image_opend_version() {
    docker image inspect -f '{{index .Config.Labels "futu.opend.version"}}' "${IMAGE_NAME:-futu-opend}:${IMAGE_TAG:-latest}" 2>/dev/null || echo '?'
}

start_service() {
    echo -e "${GREEN}[START]${NC} 启动容器..."
    ensure_network
    echo -e "${BLUE}[INFO]${NC} 端口映射: OpenD=${FUTU_OPEND_PORT:-11111}, Telnet=${FUTU_TELNET_PORT:-22222}"
    docker-compose up -d </dev/null
    echo -e "${GREEN}[DONE]${NC} 容器已启动（镜像 OpenD 版本: $(image_opend_version)）"
    first_login_tip
    show_status
}

stop_service() {
    echo -e "${YELLOW}[STOP]${NC} 停止容器..."
    docker-compose down </dev/null
    echo -e "${GREEN}[DONE]${NC} 容器已停止"
}

restart_service() {
    echo -e "${YELLOW}[RESTART]${NC} 重启容器..."
    docker-compose restart </dev/null
    echo -e "${GREEN}[DONE]${NC} 容器已重启"
    show_status
}

rebuild_service() {
    local build_args=""
    if [ "${NO_CACHE:-false}" = "true" ]; then
        build_args="--no-cache"
        echo -e "${BLUE}[BUILD]${NC} 重新构建镜像（无缓存；有本地离线包仍用本地包，否则重新下载 OpenD）..."
    else
        echo -e "${BLUE}[BUILD]${NC} 重新构建镜像..."
    fi
    ensure_network
    docker-compose build $build_args </dev/null
    echo -e "${GREEN}[BUILD]${NC} 镜像 OpenD 版本: $(image_opend_version)"
    echo -e "${GREEN}[START]${NC} 启动容器..."
    docker-compose up -d --force-recreate </dev/null
    echo -e "${GREEN}[DONE]${NC} 容器已重建并启动"
    first_login_tip
    show_status
}

show_logs() {
    echo -e "${BLUE}[LOGS]${NC} 查看容器日志 (Ctrl+C 退出)..."
    docker-compose logs -f --tail=100 </dev/null
}

show_status() {
    echo -e "${BLUE}[STATUS]${NC} 容器状态:"
    docker-compose ps </dev/null
    echo ""
    echo -e "${BLUE}[INFO]${NC} OpenD 进程:"
    if compose_query pgrep -x FutuOpenD >/dev/null 2>&1; then
        echo "OpenD 运行中"
    else
        echo "OpenD 未运行"
    fi
    echo -e "${BLUE}[INFO]${NC} 登录状态: $(login_info)"
}

exec_container() {
    echo -e "${BLUE}[EXEC]${NC} 进入容器..."
    compose_exec_interactive /bin/bash
}

is_first_login_done() {
    [ "$(login_status)" = READY ]
}

needs_phone_verify() {
    [ "$(login_status)" = WAIT ]
}

send_verify_code() {
    local code="$1"
    local telnet_port="${FUTU_TELNET_PORT:-22222}"
    if [ -z "$code" ]; then
        echo -e "${RED}[ERROR]${NC} 验证码不能为空"
        exit 1
    fi
    echo -e "${BLUE}[VERIFY]${NC} 发送验证码到容器 telnet_port=$telnet_port ..."
    printf "input_phone_verify_code -code=${code}\r\n" | \
        compose_exec nc -q 2 127.0.0.1 "$telnet_port"
    echo ""
    echo -e "${GREEN}[DONE]${NC} 验证码已发送，等待 OpenD 验证..."
    sleep 3
    if is_first_login_done; then
        echo -e "${GREEN}[OK]${NC} 登录成功！"
    else
        echo -e "${YELLOW}[WARN]${NC} 未检测到登录成功日志，请查看日志: $0 opend-logs"
    fi
}

# 首登总入口：按 OpenD 版本/当前状态自适应
#   READY          已就绪，无事可做
#   WAIT           等短信码（≤10.5 帐密自动登录的新设备 / 任何版本首登后）→ 输码
#   NEED_FIRST_LOGIN / LOGIN_PROMPT   ≥10.10 需交互式首登一次并记住密码（login_opend.sh），可能再等短信码
#   PASSWORD_PROMPT 上次输入账号后中断，OpenD 停在「请输入密码」→ 重建回到「请输入账号」（否则账号会被当密码发出）
first_login_opend() {
    if ! compose_query true 2>/dev/null; then
        echo -e "${RED}[ERROR]${NC} 容器未运行，请先执行: $0 start"
        exit 1
    fi
    if is_first_login_done; then
        echo -e "${GREEN}[FIRST-LOGIN]${NC} OpenD 已登录就绪，无需重复操作"
        return 0
    fi

    local s rc="" code
    s=$(login_status)
    case "$s" in
        NONE|UNKNOWN|"")
            echo -e "${BLUE}[FIRST-LOGIN]${NC} 等待 OpenD 启动并判定登录状态..."
            s=$(wait_login_status "WAIT READY NEED_FIRST_LOGIN LOGIN_PROMPT PASSWORD_PROMPT LOCKED" 30) ;;
    esac
    echo -e "${BLUE}[FIRST-LOGIN]${NC} 当前: $(login_info)"

    case "$s" in
        NEED_FIRST_LOGIN)
            echo -e "${YELLOW}[FIRST-LOGIN]${NC} OpenD ≥10.10 用「记住密码」自动登录，需先交互式首登一次（只做一次，之后重启自动登录）"
            echo -e "${BLUE}[FIRST-LOGIN]${NC} 以首登模式(xml)重建容器，让它停在「请输入账号」..."
            recreate_login_mode xml
            s=$(wait_login_status "LOGIN_PROMPT WAIT READY LOCKED" 60) ;;
        PASSWORD_PROMPT)
            echo -e "${YELLOW}[FIRST-LOGIN]${NC} OpenD 停在「请输入密码」(上次输入账号后中断)。此时再发账号会被当成密码提交，"
            echo -e "${BLUE}[FIRST-LOGIN]${NC} 以首登模式(xml)重建容器，让它回到「请输入账号」..."
            recreate_login_mode xml
            s=$(wait_login_status "LOGIN_PROMPT WAIT READY LOCKED" 60) ;;
    esac

    case "$s" in
        LOGIN_PROMPT)
            bash "$SCRIPT_DIR/login_opend.sh" && rc=0 || rc=$? ;;
        WAIT)
            ;;
        LOCKED)
            echo -e "${RED}[FIRST-LOGIN]${NC} 账号已锁定（密码错误次数超限），解锁时间见: $0 opend-logs"
            return 1 ;;
        *)
            echo -e "${YELLOW}[WARN]${NC} OpenD 未进入等码/首登状态（${s:-无}）。密码错误多为 FUTU_LOGIN_PWD 的 md5 不对；"
            echo "       完整日志: $0 opend-logs"
            return 1 ;;
    esac

    if [ -n "$rc" ]; then
        case "$rc" in
            0|20)
                echo -e "${BLUE}[FIRST-LOGIN]${NC} 等待 OpenD 就绪（图形验证码由 captcha-solver 自动处理）..."
                s=$(wait_login_status "READY WAIT LOCKED" 90) ;;
            10) s=WAIT ;;
            30)
                echo -e "${RED}[FIRST-LOGIN]${NC} 密码被拒 / 账号锁定 —— 请核对密码；连续输错会锁号，解锁时间见: $0 opend-logs"
                return 1 ;;
            3)
                echo -e "${RED}[FIRST-LOGIN]${NC} OpenD 不在「请输入账号」提示上，login_opend.sh 已拒发（未发任何登录请求）—— 重跑: $0 first-login"
                return 1 ;;
            *)
                echo -e "${RED}[FIRST-LOGIN]${NC} 首登未完成（rc=$rc；容器保持首登模式，未再发登录请求）—— 修正后重跑: $0 first-login"
                return 1 ;;
        esac
        case "$s" in
            READY) finish_first_login; return $? ;;
            WAIT)  ;;
            LOCKED) echo -e "${RED}[FIRST-LOGIN]${NC} 账号已锁定，解锁时间见: $0 opend-logs"; return 1 ;;
            *)     echo -e "${RED}[FIRST-LOGIN]${NC} 未见就绪（状态 ${s:-未知}）—— $0 opend-logs / $0 captcha-logs"; return 1 ;;
        esac
    fi

    echo ""
    echo -e "${YELLOW}[FIRST-LOGIN]${NC} OpenD 需要短信验证码，请查收手机短信"
    printf "请输入验证码: "
    read -r code
    if [ -z "$code" ]; then
        echo -e "${RED}[ERROR]${NC} 验证码不能为空"
        exit 1
    fi
    send_verify_code "$code"
    is_first_login_done && finish_first_login
    return 0
}

show_opend_logs() {
    echo -e "${BLUE}[LOGS]${NC} 查看 OpenD 日志 (Ctrl+C 退出)..."
    compose_exec_interactive \
        sh -c 'tail -f $(ls -t /home/ubuntu/.com.futunn.FutuOpenD/Log/GTWLog_*.log 2>/dev/null | head -1) 2>/dev/null || echo "暂无日志文件"'
}

show_captcha_logs() {
    echo -e "${BLUE}[LOGS]${NC} 查看图形验证码自动识别日志 (Ctrl+C 退出)..."
    docker-compose logs -f --tail=50 captcha-solver
}

parse_options() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            -e|--env)
                if [ -z "$2" ]; then
                    echo -e "${RED}[ERROR]${NC} --env 需要指定文件路径"
                    exit 1
                fi
                ENV_FILE="$2"
                shift 2
                ;;
            help|--help|-h)
                show_help
                exit 0
                ;;
            input_phone_verify_code)
                COMMAND="input_phone_verify_code"
                shift
                VERIFY_CODE_ARG="$*"
                break
                ;;
            start|stop|restart|rebuild|logs|status|ps|exec|first-login|login-status|captcha-logs|opend-logs)
                COMMAND="$1"
                shift
                ;;
            *)
                echo -e "${RED}[ERROR]${NC} 未知选项: $1"
                show_help
                exit 1
                ;;
        esac
    done
}

parse_options "$@"
load_env "$ENV_FILE"

case "${COMMAND:-help}" in
    start)
        start_service
        ;;
    stop)
        stop_service
        ;;
    restart)
        restart_service
        ;;
    rebuild)
        rebuild_service
        ;;
    logs)
        show_logs
        ;;
    status|ps)
        show_status
        ;;
    exec)
        exec_container
        ;;
    first-login)
        first_login_opend
        ;;
    login-status)
        login_info
        ;;
    input_phone_verify_code)
        code=$(echo "$VERIFY_CODE_ARG" | sed 's/.*-code=\([^ ]*\).*/\1/')
        send_verify_code "$code"
        ;;
    captcha-logs)
        show_captcha_logs
        ;;
    opend-logs)
        show_opend_logs
        ;;
    help)
        show_help
        ;;
    *)
        echo -e "${RED}[ERROR]${NC} 未知命令: $COMMAND"
        show_help
        exit 1
        ;;
esac
