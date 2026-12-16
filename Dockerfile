FROM ubuntu:24.04

# 避免交互式提示
ENV DEBIAN_FRONTEND=noninteractive

# 设置时区
ENV TZ=Asia/Shanghai
RUN ln -snf /usr/share/zoneinfo/$TZ /etc/localtime && echo $TZ > /etc/timezone

# 配置阿里云源（Ubuntu 24.04 使用 DEB822 格式）
RUN sed -i 's|http://archive.ubuntu.com|http://mirrors.aliyun.com|g; s|http://security.ubuntu.com|http://mirrors.aliyun.com|g' /etc/apt/sources.list.d/ubuntu.sources

# 安装运行时依赖
RUN apt-get clean && \
    rm -rf /var/lib/apt/lists/* && \
    apt-get update && \
    apt-get install -y --no-install-recommends \
    tzdata \
    ca-certificates \
    curl \
    wget \
    vim \
    net-tools \
    iputils-ping \
    netcat-openbsd \
    && rm -rf /var/lib/apt/lists/*

RUN id ubuntu &>/dev/null || useradd -m -s /bin/bash ubuntu

# 创建必要目录
RUN mkdir -p /app/logs \
             /app/FutuOpenD \
             /opt/FutuOpenD_src \
             /home/ubuntu/.com.futunn.FutuOpenD && \
    chown -R ubuntu:ubuntu /app /home/ubuntu/.com.futunn.FutuOpenD

# ── OpenD 版本：整个仓库唯一的版本开关 ──
# 默认 10.12.7208（下方 ARG 与两处 ":-" 回落值须一致）。换版本只需 .env 设 FUTU_OPEND_VERSION=x.y.z 后
# ./deploy_opend.sh rebuild（compose 用无值 build arg 透传：.env 不设或留空都用这里的默认值，不必改本文件）。
# 本地离线包按 Futu_OpenD_<版本>_Ubuntu18.04.tar.gz 放项目根目录即可免下载（.dockerignore 已放行该模式）。
ARG FUTU_OPEND_VERSION=10.12.7208

# 拉取 OpenD：优先本地离线包，没有才按版本号拼官方地址下载。版本号先校验格式（错值立刻报错）；
# 下载失败时报错会列出构建上下文里可见的离线包，并指向 PKG 模板 / .dockerignore 两处命名规则的位置
RUN --mount=type=bind,source=.,target=/build_ctx,rw=false \
    VER="${FUTU_OPEND_VERSION:-10.12.7208}" && \
    echo "$VER" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$' || { echo "[build] FUTU_OPEND_VERSION 非法: '${VER}'（应形如 10.12.7208）"; exit 1; } && \
    PKG="Futu_OpenD_${VER}_Ubuntu18.04" && \
    if [ -f "/build_ctx/${PKG}.tar.gz" ]; then \
        echo "[build] OpenD ${VER}: 使用本地离线包 ${PKG}.tar.gz" && \
        cp "/build_ctx/${PKG}.tar.gz" /tmp/opend.tar.gz; \
    else \
        echo "[build] OpenD ${VER}: 本地无离线包，从远程下载 ${PKG}.tar.gz" && \
        wget -q "https://softwaredownload.futunn.com/${PKG}.tar.gz" -O /tmp/opend.tar.gz || { \
            echo "[build] [ERROR] 下载失败: https://softwaredownload.futunn.com/${PKG}.tar.gz"; \
            echo "[build] [ERROR] 排查: 1) 版本号写错、该版本不存在  2) 富途改了包名命名规则(如 Ubuntu18.04 后缀变化)"; \
            echo "[build] [ERROR] 若命名规则变了: 需同步修改 Dockerfile 的 PKG= 模板行 和 .dockerignore 的放行规则"; \
            echo "[build] [ERROR] 构建上下文中当前可见的离线包:"; \
            ls -1 /build_ctx/*.tar.gz 2>/dev/null || echo "[build] [ERROR]   (无 - 注意 .dockerignore 只放行 Futu_OpenD_*_Ubuntu18.04.tar.gz)"; \
            exit 1; \
        }; \
    fi && \
    cd /tmp && \
    tar -xzf opend.tar.gz && \
    cp -a "${PKG}/${PKG}/." /opt/FutuOpenD_src/ && \
    rm -rf opend.tar.gz "${PKG}"

# 镜像元数据：docker inspect 直接看烤进去的 OpenD 版本（start.sh 运行时另有 .opend_login_mode）
LABEL futu.opend.version="${FUTU_OPEND_VERSION:-10.12.7208}"

# 设置工作目录
WORKDIR /app

# 复制启动脚本
COPY start.sh /app/start.sh
RUN chmod +x /app/start.sh

# 复制 opend 控制脚本
COPY opend_ctl.sh /app/opend_ctl.sh
RUN chmod +x /app/opend_ctl.sh

# 暴露端口（仅文档声明；实际映射由 docker-compose.yml 的 ports 控制）
#   11111 OpenD API（SDK 连接）   22222 Telnet 管理（短信验证码 / 首登）
EXPOSE 11111 22222

# 启动命令
CMD ["/app/start.sh"]
