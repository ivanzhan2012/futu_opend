#!/bin/bash
set -e

OPEND_SRC="/opt/FutuOpenD_src"
OPEND_DIR="/app/FutuOpenD"
PRIVATE_KEY_SRC="/opt/.futu_private_key.pem"
PRIVATE_KEY_DST="$OPEND_DIR/.futu_private_key.pem"
XML_FILE="$OPEND_DIR/FutuOpenD.xml"

# compose 一般都传这些；单独 docker run 时给默认值，避免 XML 里注入空 ip/port 导致 OpenD "服务器启动失败"(退出码 12)
: "${FUTU_OPEND_IP:=0.0.0.0}" "${FUTU_OPEND_PORT:=11111}" "${AUTO_HOLD_QUOTE_RIGHT:=0}"

mkdir -p "$OPEND_DIR"

echo "[init] 复制 OpenD 文件到 $OPEND_DIR ..."
cp -a "$OPEND_SRC"/. "$OPEND_DIR"/

RSA_ENCRYPT_ENABLE="${RSA_ENCRYPT_ENABLE:-false}"
if [ "$RSA_ENCRYPT_ENABLE" = "true" ] || [ "$RSA_ENCRYPT_ENABLE" = "1" ]; then
    if [ -f "$PRIVATE_KEY_SRC" ]; then
        echo "[init] 复制私钥 ..."
        cp "$PRIVATE_KEY_SRC" "$PRIVATE_KEY_DST"
        chmod 600 "$PRIVATE_KEY_DST"
        chown ubuntu:ubuntu "$PRIVATE_KEY_DST"
    else
        echo "[warn] RSA_ENCRYPT_ENABLE=true 但未找到私钥 $PRIVATE_KEY_SRC，将跳过 rsa_private_key 配置"
    fi
else
    echo "[init] RSA_ENCRYPT_ENABLE=false，跳过私钥配置"
fi

if [ ! -f "$XML_FILE" ]; then
    echo "Error: 未找到 $XML_FILE"
    exit 1
fi

# OpenD 10.10 起模板移除了 login_account/login_pwd* 节点(配置文件凭据不再生效),
# 以此判定版本 → 决定登录模式(见下方 FUTU_OPEND_LOGIN_MODE=auto)。必须在注入前判定。
TEMPLATE_HAS_LOGIN=0
if grep -q "<login_account>" "$XML_FILE"; then
    TEMPLATE_HAS_LOGIN=1
fi

echo "[init] 注入 XML 配置: account=$FUTU_LOGIN_ACCOUNT ip=$FUTU_OPEND_IP port=$FUTU_OPEND_PORT"

sed -i "s|<login_account>[^<]*</login_account>|<login_account>${FUTU_LOGIN_ACCOUNT}</login_account>|" "$XML_FILE"
sed -i "s|<ip>[^<]*</ip>|<ip>${FUTU_OPEND_IP}</ip>|" "$XML_FILE"
sed -i "s|<api_port>[^<]*</api_port>|<api_port>${FUTU_OPEND_PORT}</api_port>|" "$XML_FILE"
sed -i "s|<auto_hold_quote_right>[^<]*</auto_hold_quote_right>|<auto_hold_quote_right>${AUTO_HOLD_QUOTE_RIGHT}</auto_hold_quote_right>|" "$XML_FILE"

if [ "$RSA_ENCRYPT_ENABLE" = "true" ] || [ "$RSA_ENCRYPT_ENABLE" = "1" ]; then
    if [ -f "$PRIVATE_KEY_DST" ]; then
        echo "[init] 注入 RSA 私钥配置 ..."
        sed -i "s|<!-- <rsa_private_key>[^<]*</rsa_private_key> -->|<rsa_private_key>${PRIVATE_KEY_DST}</rsa_private_key>|" "$XML_FILE"
    fi
fi

if [ ${#FUTU_LOGIN_PWD} -eq 32 ] && echo "$FUTU_LOGIN_PWD" | grep -qE '^[a-fA-F0-9]{32}$'; then
    sed -i "s|<!-- <login_pwd_md5>[^<]*</login_pwd_md5> -->|<login_pwd_md5>${FUTU_LOGIN_PWD}</login_pwd_md5>|" "$XML_FILE"
    sed -i "s|<login_pwd>[^<]*</login_pwd>|<!-- <login_pwd>123456</login_pwd> -->|" "$XML_FILE"
else
    sed -i "s|<login_pwd>[^<]*</login_pwd>|<login_pwd>${FUTU_LOGIN_PWD}</login_pwd>|" "$XML_FILE"
    sed -i "s|<!-- <login_pwd_md5>[^<]*</login_pwd_md5> -->|<!-- <login_pwd_md5>skipped</login_pwd_md5> -->|" "$XML_FILE"
fi

# OpenD 10.10+ 默认模板移除了 login_account/login_pwd* 节点, 上述 sed 会静默落空;
# 检测到无登录节点时在 <api_port> 后手工插入 (密码密文存在时只配密文, 与富途规则一致)。
# 注意: ≥10.10 的 OpenD 启动时不会用这些节点自动登录(只会读到 LogCfg), 真正的登录
# 走下方 remember 模式; 插入仅为保留帐密信息/兼容可能读取该节点的低版本。
if [ "$TEMPLATE_HAS_LOGIN" = 0 ]; then
    if [ ${#FUTU_LOGIN_PWD} -eq 32 ] && echo "$FUTU_LOGIN_PWD" | grep -qE '^[a-fA-F0-9]{32}$'; then
        LOGIN_NODES="<login_account>${FUTU_LOGIN_ACCOUNT}</login_account>\n\t\t<login_pwd_md5>${FUTU_LOGIN_PWD}</login_pwd_md5>"
    else
        LOGIN_NODES="<login_account>${FUTU_LOGIN_ACCOUNT}</login_account>\n\t\t<login_pwd>${FUTU_LOGIN_PWD}</login_pwd>"
    fi
    sed -i "s|\(<api_port>[^<]*</api_port>\)|\1\n\t\t${LOGIN_NODES}|" "$XML_FILE"
    echo "[init] 模板无登录节点(OpenD>=10.10), 已插入登录配置(该版本不会据此自动登录)"
fi

FUTU_TELNET_IP="${FUTU_TELNET_IP:-0.0.0.0}"
FUTU_TELNET_PORT="${FUTU_TELNET_PORT:-22222}"
echo "[init] 注入 telnet 配置: ip=$FUTU_TELNET_IP port=$FUTU_TELNET_PORT"
sed -i "s|<!-- <telnet_ip>[^<]*</telnet_ip> -->|<telnet_ip>${FUTU_TELNET_IP}</telnet_ip>|" "$XML_FILE"
sed -i "s|<!-- <telnet_port>[^<]*</telnet_port> -->|<telnet_port>${FUTU_TELNET_PORT}</telnet_port>|" "$XML_FILE"

# ── 登录模式(按 OpenD 版本自适应) ──
#   auto(默认)  按模板判版本: 含登录节点(OpenD≤10.5) → xml; 无(OpenD≥10.10) → remember
#   xml         不传登录参数, 走 XML login_account/login_pwd_md5 自动登录。仅 ≤10.5 有效;
#               ≥10.10 会停在 telnet "请输入账号" 等交互输入(首登流程正是利用这一点)
#   remember    -login_account -login_by_remember: 用记住的密码自动登录, 需先首登一次选 Y
#               记住(futu_opend: login_opend.sh / PTT: make futu-login)。无记住信息即本地
#               退出码 14, 不向服务器发登录请求、不消耗登录机会。
#   ≤10.5 传 -login_by_remember 会强制"记住密码登录"并无视 XML 帐密, 无记住信息同样退出码 14,
#   故低版本不能走 remember; ≥10.10 则 XML 凭据已失效, 只能 remember。
LOGIN_MODE="${FUTU_OPEND_LOGIN_MODE:-auto}"
case "$LOGIN_MODE" in
    auto)
        if [ "$TEMPLATE_HAS_LOGIN" = 1 ]; then
            LOGIN_MODE=xml
            LOGIN_REASON="模板含登录节点 → OpenD≤10.5, XML 帐密自动登录"
        else
            LOGIN_MODE=remember
            LOGIN_REASON="模板无登录节点 → OpenD≥10.10, 记住密码自动登录(需首登一次)"
        fi
        ;;
    xml|remember)
        LOGIN_REASON="FUTU_OPEND_LOGIN_MODE 显式指定"
        ;;
    *)
        echo "[init] FUTU_OPEND_LOGIN_MODE=${LOGIN_MODE} 无效(可选 auto|xml|remember), 退出"
        exit 1
        ;;
esac
echo "[init] 登录模式: ${LOGIN_MODE} (${LOGIN_REASON})"
# 供外部(如 PTT make futu-login)读取解析结果
echo "$LOGIN_MODE" > /app/.opend_login_mode

mkdir -p /home/ubuntu/.com.futunn.FutuOpenD

chmod -R 755 "$OPEND_DIR"
chown -R ubuntu:ubuntu "$OPEND_DIR" /home/ubuntu/.com.futunn.FutuOpenD

echo "[init] 启动 FutuOpenD ..."

# 密码错误/账号锁定时 FutuOpenD 会快速退出(exit 14), 若无限重启会持续消耗
# 登录机会甚至触发账号锁定, 因此限制连续快速退出的重启次数
MAX_FAST_RESTARTS="${FUTU_MAX_FAST_RESTARTS:-3}"

term_handler() {
    kill -TERM "$opend_pid" 2>/dev/null || true
    wait "$opend_pid" 2>/dev/null || true
    exit 0
}
trap term_handler TERM INT

# 停止重试时的指引按登录模式区分(循环内复用)
case "$LOGIN_MODE" in
    remember) login_hint="remember 模式: 需先做一次首登记住密码(futu_opend: login_opend.sh / PTT: make futu-login); 已首登仍失败则检查密码/账号锁定" ;;
    *)        login_hint="检查 .env 中 FUTU_LOGIN_ACCOUNT / FUTU_LOGIN_PWD(须为密码的32位md5), 或账号锁定" ;;
esac

fast_restarts=0
while true; do
    start_ts=$(date +%s)
    # 登录模式见上方 LOGIN_MODE(auto/xml/remember)说明
    LOGIN_ARGS=(-no_monitor=1 -cfg_file="$XML_FILE")
    if [ "$LOGIN_MODE" != "xml" ]; then
        LOGIN_ARGS+=(-login_account="${FUTU_LOGIN_ACCOUNT}" -login_by_remember)
    fi
    runuser -u ubuntu -- "$OPEND_DIR/FutuOpenD" "${LOGIN_ARGS[@]}" &
    opend_pid=$!
    # 注意: start.sh 顶部有 set -e, 必须用 || 接住 wait 返回的 OpenD 非零退出码,
    # 否则脚本会直接退出, 退化为容器级无限重启(会持续消耗登录机会)
    rc=0
    wait "$opend_pid" || rc=$?
    end_ts=$(date +%s)
    runtime=$((end_ts - start_ts))

    # 账号锁定: 解析"请于今日 HH:MM 后重试", 睡到解锁后自动重试
    latest_gtw=$(ls -t /home/ubuntu/.com.futunn.FutuOpenD/Log/GTWLog_*.log 2>/dev/null | head -1 || true)
    if [ -n "$latest_gtw" ]; then
        # 无记住密码信息(remember 模式首登前必现): 本地即退、未发登录请求、不耗登录机会, 重试无意义 → 直接停
        if [ "$LOGIN_MODE" = remember ] && grep -aq "找不到记住密码信息" "$latest_gtw" 2>/dev/null; then
            echo "[start] OpenD 无记住密码信息(OpenD≥10.10 配置文件凭据已失效, 本地即退、未发登录请求): ${login_hint}"
            echo "[start] 容器将保持运行以便排查: docker compose logs futu-opend"
            exec tail -f /dev/null
        fi
        unlock_hm=$(grep -aoE "请于今日 [0-9]{2}:[0-9]{2}" "$latest_gtw" 2>/dev/null | tail -1 | grep -aoE "[0-9]{2}:[0-9]{2}" || true)
        if [ -n "$unlock_hm" ]; then
            target_ts=$(date -d "today ${unlock_hm}" +%s || true)
            now_ts=$(date +%s)
            if [ -n "$target_ts" ]; then
                wait_s=$((target_ts - now_ts + 60))
                if [ "$wait_s" -gt 0 ] && [ "$wait_s" -le 21600 ]; then
                    echo "[start] 账号已锁定, ${unlock_hm} 解锁, 睡眠 ${wait_s}s 后自动重试登录"
                    sleep "$wait_s"
                    fast_restarts=0
                    continue
                fi
            fi
        fi
    fi

    if [ "$runtime" -lt 60 ]; then
        fast_restarts=$((fast_restarts + 1))
    else
        fast_restarts=0
    fi
    if [ "$fast_restarts" -ge "$MAX_FAST_RESTARTS" ]; then
        echo "[start] FutuOpenD 连续 ${fast_restarts} 次快速退出(退出码 ${rc}), 疑似密码错误或账号锁定, 停止重试: ${login_hint}"
        echo "[start] 容器将保持运行以便排查: docker compose logs futu-opend"
        exec tail -f /dev/null
    fi
    echo "[start] FutuOpenD 退出(码 ${rc}), ${runtime}s 后重启 (快速退出计数 ${fast_restarts}/${MAX_FAST_RESTARTS})"
    sleep 5
done
