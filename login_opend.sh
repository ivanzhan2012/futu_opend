#!/usr/bin/env bash
# OpenD ≥10.10 交互式首登 —— "记住密码登录"(remember 模式)的前提，只需做一次。
#
# 背景: OpenD 10.10 起不再用配置文件里的帐密自动登录，只能"记住密码登录"，而记住密码必须先
#       交互式登录一次并选 Y。未首登时 remember 模式的 OpenD 本地即以退出码 14 退出
#       (GTW 日志 "找不到记住密码信息")，不向服务器发登录请求、不消耗登录机会。
#
# 本脚本做 telnet 对话: 账号 → 密码 → Y(记住密码)。
#   - 通道默认是 `docker-compose exec -T futu-opend nc 127.0.0.1 <telnet端口>`（容器内回环），因此不依赖
#     宿主机发布端口、也不受 FUTU_TELNET_IP 影响；OPEND_TRANSPORT=tcp 时改走宿主机 OPEND_HOST:TELNET_PORT
#   - 账号/端口取环境变量 FUTU_LOGIN_ACCOUNT / FUTU_TELNET_PORT（deploy_opend.sh 加载 .env 后已导出），
#     单独运行时回退读仓库 .env；账号也可用第一个参数覆盖
#   - 密码 read -rsp 不回显，只经 stdin 交给 python（不进 argv / shell 历史 / 日志），输出全部脱敏
#   - 发出账号后若未见"密码"提示立即停手，不乱发密码（密码连续输错 10 次会锁号）
#
# 用法: bash login_opend.sh [账号] [--no-remember] [--check]
#   --check        只发账号、见到密码提示即停，不发密码 —— 用于确认 OpenD 确实停在首登提示且通道可用
# 前提: OpenD 正停在 telnet "请输入账号"(≥10.10 以 xml 模式启动即如此)。
#       一般不用手动跑，./deploy_opend.sh first-login 检测到需要首登时会自动切模式并调用本脚本。
# 退出码: 0 已提交登录(可能还需短信码)  10 需短信验证码  20 需图形验证码(captcha-solver 自动过)
#         30 密码被拒 / 账号锁定      2 协议异常(未发密码)  1 连接失败 / 参数错误
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

env_value() { grep -E "^$1=" "$SCRIPT_DIR/.env" 2>/dev/null | head -1 | cut -d= -f2- | tr -d '"'"'"' '; }
ACCOUNT="" NO_REMEMBER=0 DRY_RUN=0
for arg in "$@"; do
    case "$arg" in
        --no-remember) NO_REMEMBER=1 ;;
        --check) DRY_RUN=1 ;;
        -*) echo "未知选项: $arg（可用: --no-remember --check）"; exit 1 ;;
        *)  if [ -n "$ACCOUNT" ]; then echo "多余参数: $arg"; exit 1; fi; ACCOUNT="$arg" ;;
    esac
done
[ -n "$ACCOUNT" ] || ACCOUNT="${FUTU_LOGIN_ACCOUNT:-$(env_value FUTU_LOGIN_ACCOUNT)}"
TELNET_PORT="${FUTU_TELNET_PORT:-$(env_value FUTU_TELNET_PORT)}"
TELNET_PORT="${TELNET_PORT:-22222}"
TRANSPORT="${OPEND_TRANSPORT:-exec}"
if [ -z "$ACCOUNT" ]; then
    echo "用法: bash login_opend.sh <富途账号>   (或在 .env 配置 FUTU_LOGIN_ACCOUNT)"
    exit 1
fi
command -v python3 >/dev/null || { echo "需要 python3"; exit 1; }
if [ "$TRANSPORT" = exec ]; then
    TARGET="容器 ${COMPOSE_PROJECT_NAME:-futu_opend}/futu-opend 内 127.0.0.1:${TELNET_PORT}（经 docker-compose exec nc）"
else
    TARGET="${OPEND_HOST:-127.0.0.1}:${TELNET_PORT}（tcp）"
fi

# 安全闸: OpenD 的 telnet 输入状态是全局的，且新连接的 banner 不会重打当前提示(实测)。若它已停在
# 「请输入密码」(上次输入账号后中断)，此时再发账号会被当成密码提交给富途 —— 一次错误密码的登录请求
# (连续 10 次锁号)。只能查 GTW 日志判定，见到就拒发。
if command -v docker-compose >/dev/null 2>&1; then
    OPEND_STATE=$(docker-compose exec -T futu-opend /app/opend_ctl.sh login-status </dev/null 2>/dev/null | tr -d '\r\n ' || true)
    case "$OPEND_STATE" in
        LOGIN_PROMPT) ;;
        PASSWORD_PROMPT)
            echo "✗ OpenD 正停在「请输入密码」(上次输入账号后中断)，此时再发账号会被当成密码发出 —— 已中止，未发任何登录请求。"
            echo "  请重建容器让它回到「请输入账号」: ./deploy_opend.sh first-login"
            exit 3 ;;
        "")
            [ "$TRANSPORT" = tcp ] && echo "(提示: 查不到 OpenD 当前提示状态，请确认它停在「请输入账号」)" ;;
        *)
            echo "(提示: OpenD 当前状态 ${OPEND_STATE}，并非停在「请输入账号」—— 请先 ./deploy_opend.sh first-login)" ;;
    esac
fi
unset OPEND_STATE

if [ "$DRY_RUN" = 1 ]; then
    echo "富途 OpenD 首登通道检查（账号 $ACCOUNT → $TARGET；只发账号，不发密码）"
    OPEND_PWD=""
else
    echo "富途 OpenD 交互登录（账号 $ACCOUNT → $TARGET）"
    read -rsp "请输入富途登录密码(输入不回显): " OPEND_PWD || { echo; echo "✗ 读不到密码（请在交互终端里运行）"; exit 1; }
    echo
    [ -n "$OPEND_PWD" ] || { echo "✗ 密码为空，退出"; exit 1; }
fi

# 对话逻辑交给 python（代码走 -c，stdin 留给密码）
PYCODE=$(cat <<'PYEOF'
import os, re, select, socket, subprocess, sys, time

account, transport, port, no_remember = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4] == "1"
host, cwd, service = sys.argv[5], sys.argv[6], sys.argv[7]
dry_run = sys.argv[8] == "1"
pwd = sys.stdin.readline().rstrip("\r\n")
if not pwd and not dry_run:
    print("✗ 未收到密码（stdin 为空）"); sys.exit(1)

class TcpChannel:
    def __init__(self):
        self.s = socket.create_connection((host, port), timeout=10)
    def recv(self, timeout):
        self.s.settimeout(timeout)
        return self.s.recv(4096)
    def sendall(self, data): self.s.sendall(data)
    def close(self): self.s.close()

class ExecChannel:
    """docker-compose exec -T <service> nc 127.0.0.1 <port>：用它的 stdin/stdout 当 telnet 通道。"""
    def __init__(self):
        self.p = subprocess.Popen(["docker-compose", "exec", "-T", service, "nc", "127.0.0.1", str(port)],
                                  cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        os.set_blocking(self.p.stdout.fileno(), False)
    def recv(self, timeout):
        ready, _, _ = select.select([self.p.stdout], [], [], timeout)
        if not ready: raise socket.timeout()
        return os.read(self.p.stdout.fileno(), 4096)
    def sendall(self, data):
        self.p.stdin.write(data); self.p.stdin.flush()
    def close(self):
        try:
            self.p.stdin.close()
        except Exception:
            pass
        self.p.terminate()
    def exited(self):
        return self.p.poll()

def scrub(text):
    return text.replace(pwd, "***") if pwd else text

def recv_for(ch, window, stop=None):
    """最多读 window 秒；收到 stop 匹配的内容或静默 1.5s 即提前返回。"""
    out = b""
    end = time.time() + window
    while time.time() < end:
        try:
            data = ch.recv(max(0.05, min(1.5, end - time.time())))
        except socket.timeout:
            break
        except BlockingIOError:
            continue
        if not data:
            break
        out += data
        if stop and re.search(stop, out.decode("utf-8", "replace")):
            break
        end = max(end, time.time() + 1.5)
    return scrub(out.decode("utf-8", "replace"))

def show(label, text):
    print(f"[{label}] {re.sub(r'\s+', ' ', text).strip()[:300]}")

def classify(text):
    if re.search(r"图形|图片验证码|pic_verify", text): return 20
    if re.search(r"密码(错误|不正确|有误)|请于今日|锁定", text): return 30
    if re.search(r"验证码|短信", text): return 10
    if re.search(r"登录成功|正在登录|登录中|已登录", text): return 0
    return None

try:
    ch = ExecChannel() if transport == "exec" else TcpChannel()
except OSError as e:
    print(f"✗ 连不上 {host}:{port}（{e}）—— 容器是否在跑、FUTU_TELNET_PORT 是否一致？")
    sys.exit(1)

show("连接", recv_for(ch, 3, stop=r"账号|account"))
if hasattr(ch, "exited") and ch.exited() is not None:
    print(f"✗ docker-compose exec 已退出（码 {ch.exited()}）—— 容器是否在跑？先 ./deploy_opend.sh start")
    sys.exit(1)
ch.sendall((account + "\r\n").encode())
r = recv_for(ch, 10, stop=r"密码|password")
show("账号已发", r)
if not re.search(r"密码|password", r):
    print("!! 未出现密码提示，停止（不乱发密码，避免消耗登录机会）。OpenD 可能不在首登状态，请看 ./deploy_opend.sh opend-logs")
    sys.exit(2)
if dry_run:
    print("✓ OpenD 正停在首登的密码提示，通道可用（--check 未发送密码）")
    ch.close()
    sys.exit(0)

ch.sendall((pwd + "\r\n").encode())
r = recv_for(ch, 10, stop=r"记住|remember|验证码|成功|失败|错误|锁定")
show("密码已发", r)
code = classify(r)
if code is None:
    if no_remember:
        code = 0
    else:
        ch.sendall(b"Y\r\n")  # 记住密码 → 之后重启自动登录
        r = recv_for(ch, 30, stop=r"验证码|成功|失败|错误|锁定|正在登录|登录中|已登录")
        show("记住密码已选Y", r)
        code = classify(r)
ch.close()

print()
if code == 0:
    print("✅ 登录流程已提交。若富途要求短信验证码，运行:")
    print("   ./deploy_opend.sh first-login                         # 交互输入验证码")
    print("   ./deploy_opend.sh input_phone_verify_code -code=<收到的6位码>")
elif code == 10:
    print("● 需要短信验证码：./deploy_opend.sh first-login")
elif code == 20:
    print("● 需要图形验证码：captcha-solver 会自动识别提交，稍后 ./deploy_opend.sh first-login 看结果")
elif code == 30:
    print("❌ 密码被拒或账号锁定 —— 请核对密码；连续输错会锁号，解锁时间见 ./deploy_opend.sh opend-logs")
else:
    print("? 未见明确成功/失败标记，请以 GTW 日志为准: ./deploy_opend.sh opend-logs")
sys.exit(code or 0)
PYEOF
)
rc=0
printf '%s\n' "$OPEND_PWD" | python3 -c "$PYCODE" "$ACCOUNT" "$TRANSPORT" "$TELNET_PORT" "$NO_REMEMBER" \
    "${OPEND_HOST:-127.0.0.1}" "$SCRIPT_DIR" "futu-opend" "$DRY_RUN" || rc=$?
unset OPEND_PWD
exit "$rc"
