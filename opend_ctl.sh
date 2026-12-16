#!/bin/bash
OPEND_CMD="/app/FutuOpenD/FutuOpenD"
OPEND_DIR="/app/FutuOpenD"
PRIVATE_KEY_SRC="/opt/.futu_private_key.pem"
PRIVATE_KEY_DST="$OPEND_DIR/.futu_private_key.pem"
XML_FILE="$OPEND_DIR/FutuOpenD.xml"
LOG_DIR="/home/ubuntu/.com.futunn.FutuOpenD/Log"

status() {
    echo "=== FutuOpenD 进程状态 ==="
    local pid
    pid=$(pgrep -x FutuOpenD 2>/dev/null || true)
    if [ -n "$pid" ]; then
        echo "FutuOpenD 运行中 (PID: $pid)"
    else
        echo "FutuOpenD 未运行"
    fi
}

log() {
    local latest
    latest=$(ls -t "$LOG_DIR"/GTWLog_*.log 2>/dev/null | head -1)
    if [ -n "$latest" ]; then
        echo "=== 最近日志: $latest ==="
        tail -30 "$latest"
    else
        echo "暂无日志文件"
    fi
}

# 最新 GTW 日志的登录状态词。判定顺序: 先看是否在等短信码，再看是否就绪（等码时可能已有旧的就绪记录）。
#   WAIT=等短信验证码(req_phone_verify_code)      READY=已登录就绪(ProgramStatusType_Ready)
#   NEED_FIRST_LOGIN=≥10.10 remember 模式无"记住密码信息"(本地即退、退出码 14，需首登一次)
#   LOGIN_PROMPT=停在"请输入账号"(≥10.10 以 xml 模式启动，等交互式首登)
#   PASSWORD_PROMPT=停在"请输入密码"(已输入账号、未输入密码；此时再发账号会被当成密码提交给富途，
#                  login_opend.sh 见此状态会拒发，须重建容器回到"请输入账号")
#   LOCKED=账号锁定(请于今日 HH:MM 后重试)        NONE=暂无日志   UNKNOWN=其它(≤10.5 多为密码/MD5 错误)
login_status() {
    local latest prompt
    latest=$(ls -t "$LOG_DIR"/GTWLog_*.log 2>/dev/null | head -1)
    if [ -z "$latest" ]; then echo NONE
    elif grep -aq req_phone_verify_code "$latest"; then echo WAIT
    elif grep -aq ProgramStatusType_Ready "$latest"; then echo READY
    elif grep -aq 找不到记住密码信息 "$latest"; then echo NEED_FIRST_LOGIN
    elif grep -aq 请于今日 "$latest"; then echo LOCKED
    else
        # 交互提示以日志里最近一条为准(OpenD 的 telnet 输入状态是全局的，新连接不会重打当前提示)
        prompt=$(grep -aoE '请输入(账号|密码)' "$latest" | tail -1)
        case "$prompt" in
            请输入账号) echo LOGIN_PROMPT ;;
            请输入密码) echo PASSWORD_PROMPT ;;
            *) echo UNKNOWN ;;
        esac
    fi
}

# 一行概览: ver=<OpenD版本> mode=<登录模式> tmpl=<old|new> status=<状态词>
#   mode 由 start.sh 解析后落在 /app/.opend_login_mode(auto/xml/remember)
#   tmpl 是镜像里 OpenD 模板是否含 login_account 节点: old=有(≤10.5) new=无(≥10.10)，与 start.sh 的 auto 判定同源
login_info() {
    local latest ver mode tmpl
    latest=$(ls -t "$LOG_DIR"/GTWLog_*.log 2>/dev/null | head -1)
    ver=$(grep -aoE 'OpenD版本信息: [0-9.]+' "$latest" 2>/dev/null | tail -1 | grep -aoE '[0-9.]+$' || true)
    mode=$(cat /app/.opend_login_mode 2>/dev/null || echo '?')
    tmpl=new; grep -q '<login_account>' /opt/FutuOpenD_src/FutuOpenD.xml 2>/dev/null && tmpl=old
    echo "ver=${ver:-?} mode=${mode} tmpl=${tmpl} status=$(login_status)"
}

enable_rsa() {
    if [ ! -f "$XML_FILE" ]; then
        echo "错误: 未找到 $XML_FILE"
        exit 1
    fi
    if [ ! -f "$PRIVATE_KEY_SRC" ]; then
        echo "错误: 私钥文件 $PRIVATE_KEY_SRC 未挂载或不存在"
        exit 1
    fi
    echo "复制私钥 ..."
    cp "$PRIVATE_KEY_SRC" "$PRIVATE_KEY_DST"
    chmod 600 "$PRIVATE_KEY_DST"
    chown ubuntu:ubuntu "$PRIVATE_KEY_DST"
    echo "注入私钥到 XML ..."
    if grep -q "<!-- <rsa_private_key>" "$XML_FILE"; then
        sed -i "s|<!-- <rsa_private_key>[^<]*</rsa_private_key> -->|<rsa_private_key>${PRIVATE_KEY_DST}</rsa_private_key>|" "$XML_FILE"
    else
        sed -i '/<!--/!s|<rsa_private_key>[^<]*</rsa_private_key>|<rsa_private_key>'"${PRIVATE_KEY_DST}"'</rsa_private_key>|' "$XML_FILE"
    fi
    echo "RSA 加密已启用，请重启容器使配置生效"
}

disable_rsa() {
    if [ ! -f "$XML_FILE" ]; then
        echo "错误: 未找到 $XML_FILE"
        exit 1
    fi
    if grep -q "<!-- <rsa_private_key>" "$XML_FILE"; then
        echo "RSA 加密已是禁用状态"
        return
    fi
    sed -i '/<!--/!s|<rsa_private_key>[^<]*</rsa_private_key>|<!-- <rsa_private_key>disabled</rsa_private_key> -->|' "$XML_FILE"
    [ -f "$PRIVATE_KEY_DST" ] && rm -f "$PRIVATE_KEY_DST"
    echo "RSA 加密已禁用，请重启容器使配置生效"
}

case "$1" in
    status)
        status
        echo "登录状态: $(login_info)"
        ;;
    login-status)
        login_status
        ;;
    login-info)
        login_info
        ;;
    log)
        log
        ;;
    enable-rsa)
        enable_rsa
        ;;
    disable-rsa)
        disable_rsa
        ;;
    *)
        echo "用法: $0 {status|login-status|login-info|log|enable-rsa|disable-rsa}"
        echo ""
        echo "  status       - 查看 FutuOpenD 进程状态 + 登录概览"
        echo "  login-status - 只回登录状态词(WAIT/READY/NEED_FIRST_LOGIN/LOGIN_PROMPT/PASSWORD_PROMPT/LOCKED/NONE/UNKNOWN)"
        echo "  login-info   - 回一行 ver/mode/tmpl/status"
        echo "  log          - 查看最近 GTW 日志"
        echo "  enable-rsa   - 启用 RSA 加密（需重启容器生效）"
        echo "  disable-rsa  - 禁用 RSA 加密（需重启容器生效）"
        exit 1
        ;;
esac
