#!/bin/bash
# 假的 FutuOpenD —— 仅供 tests/test_start.sh 使用：按 STUB_MODE 模拟真二进制的几种行为，不连网。
# 以 bind mount 盖在镜像的 /opt/FutuOpenD_src/FutuOpenD 上，start.sh 的 cp -a 会把它复制到 /app/FutuOpenD/。
# 每次运行都写一份新的 GTW 日志（格式与真 OpenD 一致的关键行），供 start.sh / opend_ctl.sh 判定。
LOG_DIR=/home/ubuntu/.com.futunn.FutuOpenD/Log
mkdir -p "$LOG_DIR"
L="$LOG_DIR/GTWLog_$(date +%Y%m%d_%H%M%S)_$$.log"
echo "[stub] args: $*" | tee -a "$L"
echo "Futu OpenD版本信息: ${STUB_VERSION:-0.0.0}(stub)" >> "$L"
case "${STUB_MODE:-no_remember}" in
    no_remember)  # ≥10.10 remember 模式、无记住密码信息：本地即以退出码 14 退出
        echo "登录方式: 记住密码登录" >> "$L"
        echo "登录失败,找不到记住密码信息，请使用账号密码登录" >> "$L"
        exit 14 ;;
    prompt)       # 停在 telnet 账号提示（≥10.10 以 xml 模式启动）；行格式同真 OpenD 的 Output 行
        echo "Output ,  strDescUTF8  =  请输入账号 " >> "$L"
        exec sleep 100000 ;;
    password_prompt)  # 已输入账号、停在 telnet 密码提示（此时再发账号会被当成密码）
        echo "Output ,  strDescUTF8  =  请输入账号 " >> "$L"
        echo "InputParam ,  strParam  =  100000 " >> "$L"
        echo "Output ,  strDescUTF8  =  请输入密码 " >> "$L"
        exec sleep 100000 ;;
    ready)        # 已登录就绪
        echo "ProgramStatusType_Ready" >> "$L"
        exec sleep 100000 ;;
    fastfail)     # 无特征的快速退出
        exit 1 ;;
    *)  echo "[stub] 未知 STUB_MODE=${STUB_MODE}" >&2; exit 99 ;;
esac
