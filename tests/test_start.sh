#!/usr/bin/env bash
# start.sh 登录模式 / 重试逻辑的离线测试 —— 不连富途服务器、不需要真实账号。
#
# 做法：以待测镜像起一次性容器（--network none），把 tests/stub_opend.sh 盖在 /opt/FutuOpenD_src/FutuOpenD
# 上冒充 OpenD（STUB_MODE 决定它模拟的行为），然后断言 start.sh 打印的登录模式、传给 OpenD 的参数、
# 停止重试时的提示，以及 /app/opend_ctl.sh login-status 的判定。
#
# 用法：bash tests/test_start.sh <镜像>            # 如 bash tests/test_start.sh futu-opend:test-10.12
#      一个版本跑一遍即可（10.5 与 10.12 的模板不同，两种都建议跑）。
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/.."
IMG="${1:?用法: bash tests/test_start.sh <镜像>}"
STUB="$PWD/tests/stub_opend.sh"
STAMP="opend-start-test-$$"
pass=0 fail=0
CID=""

cleanup() { [ -n "$CID" ] && docker rm -f "$CID" >/dev/null 2>&1; CID=""; }
trap 'cleanup' EXIT

ok()   { echo "  ✓ $1"; pass=$((pass + 1)); }
bad()  { echo "  ✗ $1"; fail=$((fail + 1)); }
check() { local desc=$1; shift; if "$@"; then ok "$desc"; else bad "$desc"; fi; }

logs_contain() { docker logs "$CID" 2>&1 | grep -qE "$1"; }
logs_count()   { docker logs "$CID" 2>&1 | grep -cE "$1"; }
status_is()    { [ "$(docker exec "$CID" /app/opend_ctl.sh login-status 2>/dev/null | tr -d '\r\n ')" = "$1" ]; }
info_is()      { [ "$(docker exec "$CID" /app/opend_ctl.sh login-info 2>/dev/null | tr -d '\r')" = "$1" ]; }

# wait_for <正则> <秒>：等容器日志出现匹配
wait_for() {
    local i
    for ((i = 0; i < $2; i += 1)); do
        logs_contain "$1" && return 0
        sleep 1
    done
    return 1
}

# run_case <STUB_MODE> [ENV=VALUE ...] → 起容器并等 start.sh 跑到"启动 FutuOpenD"
run_case() {
    local stub_mode=$1; shift
    local envs=(-e STUB_MODE="$stub_mode" -e FUTU_LOGIN_ACCOUNT=100000 -e FUTU_LOGIN_PWD=00000000000000000000000000000000)
    local kv
    for kv in "$@"; do envs+=(-e "$kv"); done
    CID=$(docker run -d --network none --name "$STAMP-$RANDOM" -v "$STUB:/opt/FutuOpenD_src/FutuOpenD:ro" "${envs[@]}" "$IMG" 2>&1) || return 1
    wait_for "\[init\] 启动 FutuOpenD|FUTU_OPEND_LOGIN_MODE=.* 无效" 10
}

running() { [ "$(docker inspect -f '{{.State.Running}}' "$CID" 2>/dev/null)" = true ]; }
exited_with() { [ "$(docker inspect -f '{{.State.ExitCode}}' "$CID" 2>/dev/null)" = "$1" ]; }

echo "== 镜像 $IMG（OpenD $(docker image inspect -f '{{index .Config.Labels "futu.opend.version"}}' "$IMG")）=="

echo "[1] auto：按模板判版本（含 login_account=≤10.5 → xml；无=≥10.10 → remember）"
if run_case no_remember; then
    if docker exec "$CID" grep -q '<login_account>' /opt/FutuOpenD_src/FutuOpenD.xml 2>/dev/null; then expect=xml; else expect=remember; fi
    check "登录模式判定为 $expect" logs_contain "\[init\] 登录模式: $expect "
    if [ "$expect" = xml ]; then
        check "xml：不传 -login_by_remember" logs_contain "\[stub\] args: .*-no_monitor=1 -cfg_file=.*$"
        check "xml：参数里没有 -login_by_remember" bash -c "! docker logs $CID 2>&1 | grep -q -- '-login_by_remember'"
    else
        check "remember：传 -login_account / -login_by_remember" logs_contain "\[stub\] args: .*-login_account=100000 -login_by_remember"
        check "无记住密码信息 → 单次退出即停，提示首登" wait_for "\[start\] OpenD 无记住密码信息.*需先做一次首登记住密码" 5
        check "只启动了一次 OpenD（不重试）" [ "$(logs_count '\[stub\] args:')" = 1 ]
        check "容器保持运行便于排查" running
        check "opend_ctl login-status = NEED_FIRST_LOGIN" status_is NEED_FIRST_LOGIN
    fi
fi
cleanup

echo "[2] remember：显式指定（≥10.10 的正常模式；≤10.5 这么配会无视 XML 帐密）"
if run_case no_remember FUTU_OPEND_LOGIN_MODE=remember; then
    check "登录模式 remember（显式指定）" logs_contain "\[init\] 登录模式: remember \(FUTU_OPEND_LOGIN_MODE 显式指定\)"
    check "传 -login_account / -login_by_remember" logs_contain "\[stub\] args: .*-login_by_remember"
    check "无记住密码信息 → 停止并提示首登" wait_for "\[start\] OpenD 无记住密码信息" 5
    check "opend_ctl login-info 含 mode=remember status=NEED_FIRST_LOGIN" info_is "ver=0.0.0 mode=remember tmpl=$(docker exec "$CID" grep -q '<login_account>' /opt/FutuOpenD_src/FutuOpenD.xml && echo old || echo new) status=NEED_FIRST_LOGIN"
fi
cleanup

echo "[3] xml：显式指定（≥10.10 的首登模式，停在「请输入账号」）"
if run_case prompt FUTU_OPEND_LOGIN_MODE=xml; then
    check "登录模式 xml（显式指定）" logs_contain "\[init\] 登录模式: xml \(FUTU_OPEND_LOGIN_MODE 显式指定\)"
    check "参数里没有 -login_by_remember" bash -c "! docker logs $CID 2>&1 | grep -q -- '-login_by_remember'"
    check "opend_ctl login-status = LOGIN_PROMPT" status_is LOGIN_PROMPT
    check "容器持续运行（OpenD 在等输入）" running
fi
cleanup

echo "[4] 无效的 FUTU_OPEND_LOGIN_MODE → 启动即退出并说明可选值"
if run_case no_remember FUTU_OPEND_LOGIN_MODE=bogus; then
    check "打印无效提示" logs_contain "FUTU_OPEND_LOGIN_MODE=bogus 无效\(可选 auto\|xml\|remember\)"
    sleep 1; check "容器以退出码 1 退出" exited_with 1
    check "没有启动 OpenD" bash -c "! docker logs $CID 2>&1 | grep -q '\[stub\] args:'"
fi
cleanup

echo "[5] 快速退出的重试上限（FUTU_MAX_FAST_RESTARTS=2）"
if run_case fastfail FUTU_MAX_FAST_RESTARTS=2; then
    check "达到上限后停止重试并提示" wait_for "\[start\] FutuOpenD 连续 2 次快速退出\(退出码 1\)" 15
    check "OpenD 共启动 2 次" [ "$(logs_count '\[stub\] args:')" = 2 ]
    check "容器保持运行便于排查" running
fi
cleanup

echo "[6] 已就绪 → login-status = READY（等码优先于就绪的判定顺序见 opend_ctl.sh）"
if run_case ready FUTU_OPEND_LOGIN_MODE=xml; then
    sleep 1; check "login-status = READY" status_is READY
fi
cleanup

echo "[7] 已输入账号、停在密码提示 → login-status = PASSWORD_PROMPT（≠ LOGIN_PROMPT，防账号被当密码发出）"
if run_case password_prompt FUTU_OPEND_LOGIN_MODE=xml; then
    check "login-status = PASSWORD_PROMPT" status_is PASSWORD_PROMPT
    check "login-info 同样报 PASSWORD_PROMPT" bash -c "docker exec $CID /app/opend_ctl.sh login-info 2>/dev/null | grep -q 'status=PASSWORD_PROMPT\$'"
fi
cleanup

echo
echo "通过 $pass 项，失败 $fail 项"
[ "$fail" = 0 ]
