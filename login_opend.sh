#!/usr/bin/env bash
# OpenD >=10.10 首次登录辅助: 密码用 read -rsp 隐藏输入, 不落 shell 历史/对话记录。
# 用途: OpenD 升级到 10.12 后配置文件凭据被移除, 需交互式输入一次账号密码;
#       选 Y 记住密码后, 之后容器重启会自动用"记住密码登录", 无需再跑本脚本。
# 用法: bash ~/futu_opend/login_opend.sh [账号]
set -u

OPEND_HOST="${OPEND_HOST:-127.0.0.1}"
TELNET_PORT="${TELNET_PORT:-22223}"
ACCOUNT="${1:-275150}"

command -v python3 >/dev/null || { echo "需要 python3"; exit 1; }

echo "富途 OpenD 交互登录（账号: $ACCOUNT）"
read -rsp "请输入富途登录密码(输入不回显): " PWD; echo
read -rsp "再输入一次确认: " PWD2; echo
[ "$PWD" = "$PWD2" ] || { echo "两次输入不一致, 退出"; exit 1; }

python3 - "$ACCOUNT" "$PWD" <<'PYEOF'
import socket, sys, time

account, pwd = sys.argv[1], sys.argv[2]

s = socket.create_connection(("127.0.0.1", 22223), timeout=10)
s.settimeout(2.0)

def send(line):
    s.sendall((line + "\r\n").encode())

def read_for(sec, label):
    out = b""
    end = time.time() + sec
    while time.time() < end:
        try:
            d = s.recv(4096)
            if not d:
                break
            out += d
            end = time.time() + 1.5
        except socket.timeout:
            break
    text = out.decode("utf-8", "replace")
    print(f"[{label}] {text.strip()[:400]}")
    return text

read_for(3, "连接")
send(account)
r = read_for(4, "账号已发")
if "密码" not in r:
    print("!! 未出现密码提示, 停止(不乱发密码, 避免消耗登录机会)")
    sys.exit(2)
send(pwd)
read_for(4, "密码已发")
send("Y")  # 记住密码 → 之后重启自动登录
r = read_for(15, "记住密码已选Y")
s.close()

print()
if "登录成功" in r or "正在登录" in r:
    print("✅ 登录流程已提交。若富途要求短信验证码, 稍后运行:")
    print("   cd ~/futu_opend && ./deploy_opend.sh input_phone_verify_code -code=<收到的6位码>")
else:
    print("⚠ 未见成功标记, 请看上面的输出; 也可能已扣 1 次密码机会(共10次)")
PYEOF
