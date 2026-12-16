# FutuOpenD Docker

富途 OpenD 服务的 Docker 容器化部署方案。

## 快速开始

按以下步骤顺序执行，即可完成首次部署。

### 步骤 1：复制配置文件

```bash
cp .env.example .env
```

### 步骤 2：生成密码 MD5

```bash
# 交互式（不回显明文）
python3 generate_futu_pwd_md5.py

# 或直接传参
python3 generate_futu_pwd_md5.py 你的密码
```

将输出的 32 位 MD5 填入 `.env` 的 `FUTU_LOGIN_PWD`。

### 步骤 3：填写账号

编辑 `.env`，填入以下必填项：

```ini
FUTU_LOGIN_ACCOUNT=你的富途账号
FUTU_LOGIN_PWD=上一步生成的MD5
```

### 步骤 4：生成 RSA 私钥

> 如需账户/交易功能，**必须启用 RSA 加密**（`.env.example` 默认已开启）。
> 仅看行情可跳过此步，并将 `RSA_ENCRYPT_ENABLE` 改为 `false`。

```bash
openssl genrsa 1024 | openssl pkcs8 -topk8 -nocrypt -out .futu_private_key.pem
```

生成后无需修改 `.env`——默认 `RSA_ENCRYPT_ENABLE=true` 且 `FUTU_PRIVATE_KEY` 已指向此文件。

API 客户端侧也需使用同一份私钥：

```python
# Python SDK 示例
futu.SysConfig.enable_proto_encrypt(".futu_private_key.pem")
```

### 步骤 5：构建镜像并启动容器

```bash
chmod +x deploy_opend.sh
./deploy_opend.sh rebuild
```

镜像里烤进的 OpenD 版本由 `.env` 的 `FUTU_OPEND_VERSION` 决定，**不设则用 Dockerfile 的默认钉版**（当前 10.12.7208）。首次构建会自动下载 OpenD（约几分钟）。网络不稳定时可提前把官方包 `Futu_OpenD_<版本>_Ubuntu18.04.tar.gz` 放到项目根目录，构建时自动使用本地文件。

### 步骤 6：首次登录

OpenD 的登录方式随版本不同，`./deploy_opend.sh first-login` 会按镜像内的版本自动适配：

| OpenD 版本 | 自动登录方式 | 首次要做的事 |
|-----------|-------------|-------------|
| ≤10.5 | 读取配置里的账号 + 密码 MD5（`FUTU_LOGIN_PWD`） | 新设备需短信验证码：`./deploy_opend.sh first-login` 输一次码 |
| ≥10.10 | 「记住密码」登录（配置里的帐密已不再生效） | `./deploy_opend.sh first-login` 引导输一次密码并记住（可能再要短信验证码），之后重启自动登录 |

```bash
# 交互式：≥10.10 先提示输入富途密码（不回显），之后如需短信码再提示输入
./deploy_opend.sh first-login

# 或直接发送短信验证码
./deploy_opend.sh input_phone_verify_code -code=123456

# 随时查看：OpenD 版本 / 登录模式 / 登录状态
./deploy_opend.sh login-status      # ver=10.12.7208 mode=remember tmpl=new status=READY
```

登录通过后，设备标识 / 记住的密码持久化到 Docker volume `opend-data`，后续重建容器无需再操作。

### 步骤 7：验证部署（可选）

```bash
python3 verify_opend.py
```

### 完成

服务已运行。之后只需：

```bash
./deploy_opend.sh start   # 启动
./deploy_opend.sh stop    # 停止
```

---

## OpenD 版本与登录方式

| 版本 | 机制 |
|------|------|
| **≤10.5** | 配置文件 `login_account` / `login_pwd_md5` 帐密自动登录。新设备需短信验证码一次（设备标识落在 volume，之后不再要）。此版本传 `-login_by_remember` 会强制走「记住密码」并无视配置帐密，所以**不能**用 remember 模式。 |
| **≥10.10** | 配置文件凭据**不再生效**，只能 `-login_by_remember` 用记住的密码登录；而记住密码必须先交互式登录一次并选 Y。未首登时 OpenD 本地即以退出码 14 退出（GTW 日志 `找不到记住密码信息`），**不向服务器发登录请求、不消耗登录机会**，容器保持运行等待 `first-login`。 |

- **版本**：`.env` 的 `FUTU_OPEND_VERSION=10.12.7208`（可选，不设 = Dockerfile 默认钉版）。镜像带标签 `futu.opend.version`，`./deploy_opend.sh status` 会显示。
- **登录方式**：`FUTU_OPEND_LOGIN_MODE=auto`（默认）由 `start.sh` 按镜像内 OpenD 模板判版本——模板含 `login_account` 节点（≤10.5）→ `xml`，无（≥10.10）→ `remember`。一般无需显式指定；`xml` / `remember` 仅用于临时排查（如 ≥10.10 固定 xml 以便反复首登）。
- **首登流程（≥10.10）**：`first-login` 检测到 `NEED_FIRST_LOGIN` → 以 xml 模式重建容器让它停在 telnet「请输入账号」→ `login_opend.sh` 经容器内回环（`docker-compose exec … nc`，不依赖宿主机端口）发账号、密码、选 Y 记住 → 切回默认模式重建，验证「记住密码」自动登录成立。
- **安全闸**：OpenD 的 telnet 输入状态是全局的，停在「请输入密码」时再发账号会被当成密码提交给富途（连续 10 次锁号）。`login-status` 会把它判为 `PASSWORD_PROMPT`，`first-login` 先重建容器回到「请输入账号」，`login_opend.sh` 见此状态直接拒发。发出账号后若未见密码提示也立即停手，不乱发密码。
- **换版本 / 升降级**：改 `.env` 的 `FUTU_OPEND_VERSION`（或删掉用默认）→ `./deploy_opend.sh rebuild`。旧的 `FUTU_OPEND_PKG_NAME` / `FUTU_OPEND_DOWNLOAD_URL` 已废弃，`.env` 里留着会直接报错。

`login-status` 状态词：

| 状态 | 含义 |
|------|------|
| `READY` | 已登录就绪 |
| `WAIT` | 等短信验证码 → `./deploy_opend.sh first-login` |
| `NEED_FIRST_LOGIN` | ≥10.10 无记住密码信息 → `./deploy_opend.sh first-login` 首登一次 |
| `LOGIN_PROMPT` | 停在「请输入账号」（xml 模式等待交互） |
| `PASSWORD_PROMPT` | 停在「请输入密码」（账号已发、密码未发；重跑 `first-login` 会先重建） |
| `LOCKED` | 账号锁定，解锁时间见 `./deploy_opend.sh opend-logs` |
| `NONE` / `UNKNOWN` | 暂无日志 / 其它（≤10.5 多为密码或 MD5 错误） |

---

## 配置说明

`.env` 完整配置项：

| 变量 | 说明 | 默认值 |
|------|------|--------|
| `FUTU_OPEND_VERSION` | **可选**。烤进镜像的 OpenD 版本；不设 = Dockerfile 默认钉版（当前 10.12.7208） | — |
| `FUTU_LOGIN_ACCOUNT` | 富途登录账号 | （必填） |
| `FUTU_LOGIN_PWD` | 登录密码 MD5（`generate_futu_pwd_md5.py` 生成）。仅 ≤10.5 的 xml 登录用；≥10.10 首登时在提示符输入明文密码 | （必填） |
| `FUTU_OPEND_LOGIN_MODE` | 登录方式 `auto` / `xml` / `remember`，见上节 | `auto` |
| `RSA_ENCRYPT_ENABLE` | 启用 RSA 加密通信 | `true` |
| `FUTU_PRIVATE_KEY` | 私钥文件路径 | `./.futu_private_key.pem` |
| `FUTU_OPEND_PORT` | OpenD API 端口 | `11111` |
| `FUTU_TELNET_PORT` | Telnet 端口（首登 / 短信验证用） | `22222` |
| `FUTU_OPEND_IP` | OpenD 监听 IP | `0.0.0.0` |
| `FUTU_TELNET_IP` | Telnet 监听 IP | `0.0.0.0` |
| `AUTO_HOLD_QUOTE_RIGHT` | 自动抢回高级行情权限（0/1） | `.env.example` 为 `1`，未设则 `0` |
| `CAPTCHA_MAX_RETRIES` | 图形验证码单次会话最大自动识别次数 | `10` |
| `FUTU_MAX_FAST_RESTARTS` | OpenD 连续快速退出（密码错误/锁定）最大重启次数 | `3` |
| `IMAGE_NAME` / `IMAGE_TAG` | 镜像名 / 标签 | `futu-opend` / `latest` |
| `RESTART_POLICY` | Docker 重启策略 | `unless-stopped` |
| `NETWORK_NAME` | Docker 网络名称（须已存在，`deploy_opend.sh` 会创建） | `futu-network` |

---

## 命令参考

### deploy_opend.sh

```bash
./deploy_opend.sh [选项] <命令>

# 选项
-e, --env <file>    指定 .env 文件（默认: .env）
```

| 命令 | 说明 |
|------|------|
| `rebuild` | 构建镜像并启动（优先用本地包，否则下载；版本见 `FUTU_OPEND_VERSION`） |
| `start` | 启动容器 |
| `stop` | 停止容器 |
| `restart` | 重启容器 |
| `logs` | 查看容器日志 |
| `status` / `ps` | 查看容器状态 + OpenD 版本 / 登录状态 |
| `exec` | 进入容器 Shell |
| `first-login` | 首次登录（按版本自适应：≤10.5 输短信码；≥10.10 输一次密码并记住，之后自动登录） |
| `login-status` | 打印 `ver=… mode=… tmpl=… status=…` 一行 |
| `input_phone_verify_code -code=XXXXXX` | 直接发送短信验证码 |
| `captcha-logs` | 查看图形验证码自动识别日志 |
| `opend-logs` | 查看 OpenD GTW 日志 |

### login_opend.sh（宿主机，一般由 first-login 自动调用）

```bash
bash login_opend.sh [账号] [--no-remember] [--check]
```

≥10.10 的 telnet 首登对话（账号 → 密码 → Y 记住）。账号/端口取环境变量 `FUTU_LOGIN_ACCOUNT` / `FUTU_TELNET_PORT`（`deploy_opend.sh` 加载 `.env` 后已导出），单独运行时回退读仓库 `.env`。密码 `read -rsp` 不回显，只经 stdin 交给 python，输出全部脱敏。`--check` 只发账号、见到密码提示即停（不发密码），用于确认 OpenD 确实停在首登提示。

### opend_ctl.sh（容器内）

```bash
/app/opend_ctl.sh <命令>
```

| 命令 | 说明 |
|------|------|
| `status` | 查看 OpenD 进程状态 + 登录概览 |
| `login-status` | 只回登录状态词（见上表） |
| `login-info` | 回一行 `ver/mode/tmpl/status` |
| `log` | 查看最近 GTW 日志 |
| `enable-rsa` / `disable-rsa` | 启用 / 禁用 RSA 加密（需重启容器） |

---

## 文件结构

```
.
├── deploy_opend.sh          # 部署管理脚本（宿主机使用）
├── docker-compose.yml       # Docker Compose 配置
├── Dockerfile               # 镜像构建文件（OpenD 版本由 FUTU_OPEND_VERSION 决定）
├── Dockerfile.captcha       # 图形验证码识别镜像（captcha-solver 服务）
├── captcha_solver.py        # 验证码监控 + OCR + 自动提交脚本
├── start.sh                 # 容器启动入口（注入配置、按版本选登录模式、重启保护）
├── opend_ctl.sh             # OpenD 控制脚本（容器内使用）
├── login_opend.sh           # ≥10.10 交互式首登（telnet 对话，宿主机使用）
├── generate_futu_pwd_md5.py # 密码 MD5 生成工具
├── verify_opend.py          # 部署验证（容器进程 + API 连接）
├── tests/                   # start.sh 离线测试（见下）
├── .env.example             # 环境变量模板
├── .env                     # 实际配置（不提交 git）
├── .futu_private_key.pem    # RSA 私钥（不提交 git）
└── logs/                    # 日志目录
```

---

## 测试

`tests/test_start.sh` 用一个假的 FutuOpenD（`tests/stub_opend.sh`）盖在镜像里的 OpenD 上，离线验证 `start.sh` 的登录模式判定、重启保护与 `opend_ctl.sh` 的状态识别——不连富途、不需要真实账号：

```bash
bash tests/test_start.sh futu-opend:latest        # 对要用的镜像跑一遍（10.5 与 10.12 的模板不同，两种都建议跑）
```

---

## 多实例

同一台机器跑多个 OpenD 实例（不同账号 / 不同版本）时，每个实例一份独立的 `.env`：

```ini
COMPOSE_PROJECT_NAME=wt-friend          # 容器 / 卷 / 网络按项目名隔离
IMAGE_NAME=wt-friend-opend              # 镜像也按实例命名，避免互相覆盖
IMAGE_TAG=10.7.6708
FUTU_OPEND_VERSION=10.7.6708
FUTU_OPEND_PORT=11112                   # 宿主机端口错开
FUTU_TELNET_PORT=22223
NETWORK_NAME=futu-network
```

注意：多个项目目录共用 `IMAGE_NAME=futu-opend` + `IMAGE_TAG=latest` 时，任一处 `rebuild` 都会改写这个标签——其它项目下次重建容器就会悄悄换掉 OpenD 版本。共用标签意味着共用版本；要各自钉版本就各自设 `IMAGE_NAME` / `IMAGE_TAG`。

---

## 图形验证码自动识别（captcha-solver）

**背景**：登录密码输错后，富途服务端会要求图形验证码——即使随后改对密码，也必须先通过一次验证码才能登录成功。这一步原本需要人工看图输入。

`captcha-solver` sidecar 服务将其完全自动化，用户无感知：

1. 监控 OpenD GTW 日志，检测"需要图形验证码"标记
2. 等待 OpenD 下载 `PicVerifyCode.png`（迟迟未下载时主动通过 telnet 发送 `req_pic_verify_code`）
3. 使用 ddddocr OCR 识别图片（4 位大写字母 + 数字）
4. 通过 telnet 自动提交 `input_pic_verify_code -code=XXXX`
5. 识别错误时 OpenD 会自动换一张新图，继续识别提交，直到通过（上限 `CAPTCHA_MAX_RETRIES` 次）

```bash
# 查看自动识别过程日志
./deploy_opend.sh captcha-logs

# 重建（修改 CAPTCHA_MAX_RETRIES 后无需重建，重启容器即可）
./deploy_opend.sh rebuild
```

说明与限制：

- **短信验证码无法自动化**（发送到用户手机），首次登录/新设备仍需 `./deploy_opend.sh first-login` 人工输入一次；通过后设备标识持久化，后续重启不再需要
- 验证码只在密码输错后出现，一旦通过并成功登录，后续重启不会再出现
- OCR 识别有失败概率，失败自动换图重试属正常现象；超过重试上限会打印日志并停止，此时可手动处理：`./deploy_opend.sh exec` 进入容器后 `telnet 127.0.0.1 22222`
- captcha-solver 镜像包含 onnxruntime（约 200MB），只读挂载 `opend-data` 卷，不影响主服务

---

## 注意事项

1. `.env` 和 `.futu_private_key.pem` 不要提交到版本控制（已在 `.gitignore` 中排除）
2. 升级 / 降级 OpenD 版本：改 `.env` 的 `FUTU_OPEND_VERSION`（或删掉用 Dockerfile 默认），然后 `./deploy_opend.sh rebuild`；登录方式随版本自动适配（见「OpenD 版本与登录方式」）
3. `opend-data` Docker volume 持久化了设备标识与记住的密码，重建容器无需重新首登
4. 同一台机器跑多个 OpenD 实例时，须使用不同的 `COMPOSE_PROJECT_NAME`，错开 `FUTU_OPEND_PORT` / `FUTU_TELNET_PORT`，并各自设 `IMAGE_NAME` / `IMAGE_TAG`（见「多实例」）
5. 本地离线包（`Futu_OpenD_<版本>_Ubuntu18.04.tar.gz`）放项目根目录即可被构建自动识别，无需提交 git
6. `FUTU_OPEND_PORT` / `FUTU_TELNET_PORT` 会发布到宿主机 `0.0.0.0`；只给本机用的话注意防火墙（PTT 的做法是不发布端口，仅项目内网访问）
7. **密码错误有账号锁定风险**：登录密码连续输错会触发富途服务端临时锁定（当日禁止登录）。防护措施：
   - captcha-solver 检测到「验证码通过但密码被拒」会立即停止识别，不再消耗登录机会
   - start.sh 对连续快速退出（密码错误时 OpenD 约 8 秒退出）限制重启次数（`FUTU_MAX_FAST_RESTARTS`，默认 3），超限后容器保持运行等待排查
   - ≥10.10 remember 模式无记住密码信息时本地即退、不发登录请求，重启不消耗登录机会
   - `login_opend.sh` 只在 OpenD 停在「请输入账号」时发账号，停在「请输入密码」直接拒发；发出账号后未见密码提示也立即停手
   - 出现锁定时 `verify_opend.py` 会明确提示，等待解锁时间后 `./deploy_opend.sh restart` 即可
