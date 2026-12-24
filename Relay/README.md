# Jarvis Island 自托管中继

中继在 Mac 和 iPhone 都可以主动访问的 HTTPS 入口转交密文。手表只和配对的 iPhone 通信。Mac 不需要公网监听。手机只能向 Mac 已授予的目标提出请求，服务端没有登录桌面或执行命令的接口。

[手机使用说明](../docs/mobile.md) · [实测范围](../docs/mobile-acceptance.md) · [数据表](schema.sql) · [Nginx 入口](deploy/edge.conf.in)

## 可选的共用端口示例

```text
                          ┌─ HTTP ALPN → TLS 1.3 → 127.0.0.1:14443
外网 TCP 443 → Nginx stream ┤                  → 共享 Nginx 127.0.0.1:8080
                          │                  → jarvis-island-http:8080
                          │                  → 独立库 + Redis 限流
                          └─ 其他 TLS → 127.0.0.1:443 → Jarvis Connect
```

上图所示配置仅用于与 Jarvis Connect 共用 443 的自托管示例。单独部署 Island 时，只需提供 HTTPS 入口并转发下列 API，保留 ALPN、证书验证与路径限制，跳过 Connect 的透传和切换脚本。入口只读握手中的 ALPN。HTTP/1.1 与 h2 由 Island 终止 TLS，外部只允许 `/apps/jarvis-island/v1/` 下的七个接口。Connect 客户端使用原生 TLS，不协商 HTTP，原连接与证书原样透传。修改 Connect 的握手协议前先在临时入口验证两条路径。实现见 [Nginx 的 ssl_preread 模块](https://nginx.org/en/docs/stream/ngx_stream_ssl_preread_module.html)。

| 位置 | 用途 |
| --- | --- |
| `/opt/island/current` | 指向当前经过验证的后端版本。Compose 项目仅包含 Island 服务 |
| `/opt/island/edge` | 单独的 Nginx 入口，复用已有镜像摘要，仅读取项目证书。基础 Nginx 仍在回环地址 |
| `/etc/nginx/locations/jarvis-island.conf` | 只路由本项目的路径 |
| `ISLAND_SECRETS` | 复用已有 MySQL、Redis 分配结果。这里的文件不得进仓库、镜像或日志 |
| `jarvisisland` 与 `jarvis-island:` | MySQL 独立库和运行账户，Redis 独立 ACL 与键前缀。运行账户无须建表权限 |

运行容器使用只读文件系统、非特权身份、256 MiB 和 0.5 CPU 上限。入口容器使用单独的 80 MiB 上限。入口对单个来源限制连接数。当前代理链使应用层限流共享一个上游地址，适合个人验证。扩大试用前应按可信来源和受认证设备分别控制配额，复测多用户并发。

## 准备自己的服务

仓库和 Mac 安装包均不包含现成的主机、推送密钥或连接资料。部署由自己的管理员完成。下文假定有受限的 Docker 环境和具备访问权限的 SSH 别名，仅用于示例。

- 配置 `ISLAND_WEB_NETWORK`、`ISLAND_DATA_NETWORK` 为各自已建的 Docker 网络，设置 `ISLAND_SECRETS` 为仓库外的绝对目录。只授权管理员和运行容器读取。无需向公网开放 MySQL、Redis 或后端端口。
- 把数据库的 `MYSQL_HOST`、`MYSQL_PORT`、`MYSQL_DATABASE`、`MYSQL_USER`、`MYSQL_PASSWORD` 存入该目录的 `mysql.env`。数据库名与用户均为 `jarvisisland`，仅授权本项目的数据表。
- 在 `redis.env` 设置 `REDIS_HOST`、`REDIS_PORT`、`REDIS_PASSWORD`、`REDIS_DB=0`、`REDIS_USERNAME=jarvis-island`、`REDIS_PREFIX=jarvis-island:`。在 Redis 侧限制该用户只能访问对应前缀。
- 客户端预设 HTTPS 端口 443。使用 [证书生成脚本](deploy/identity.sh) 前先审查参数，使用自己的 IPv4 和独立的空目录。禁止将任何运行资料放入镜像或 Git。

## 构建和发布前检查

1. 在 `Relay` 目录使用 `go.mod` 指定的 Go 版本执行下方测试。构建机可为 macOS，下方目标为Linux amd64 示例主机。
2. 把二进制、[Dockerfile](deploy/Dockerfile)、受信任的系统 CA 包 `ca-certificates.crt` 放入独立构建目录。不要把项目根目录或任何私钥作为 Docker 构建上下文。使用不可复用的发布标签，将对应镜像名写入版本目录的 `APP_IMAGE`。
3. 先备份本项目库，再用临时迁移账号在 `jarvisisland` 执行 [schema.sql](schema.sql)。若已有表，先核对结构。不要对共享数据库、Redis 或其他项目执行初始化。
4. 将 [compose.yaml](deploy/compose.yaml) 放到新版本目录，仅对该项目运行 `docker compose config --quiet` 和 `docker compose up -d --wait jarvis-island-http`。健康检查同时覆盖数据库和 Redis。常规升级无需重复切换公网入口。
5. 仅当路由变更时更新独立的 [location](deploy/jarvis-island.conf)，验证共享 Nginx 配置后平滑重载。先完成本机健康检查和一次性跨网验证，再记录当前版本、上个版本和校验和。

```sh
go mod verify
go vet ./...
go test -race ./...
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o island-relay .
```

## 本机配对与注销

下面命令在仓库根目录执行。管理操作依赖你配置的 SSH 别名（例如 `island-host`），仅在服务器容器内执行。将该别名的 HostName 设为自身公网 IPv4，入口地址从该别名获取，证书信任锚通过 SSH 读取。普通手机和手表无需 SSH。每台 Mac 使用单独资料，不能分发预配好的个人包。

```sh
umask 077
export JARVIS_RELAY_SSH=island-host
export JARVIS_RELAY_ROOT=/opt/island
profile="$HOME/Library/Application Support/jiavis-island/Mobile/Relay.json"
python3 -B Relay/profile.py enroll "$profile"
```

已有资料时会拒绝覆盖。Mac 目录权限要求 0700，文件以 0600 创建。手机通过一次性二维码获得临时邀请、服务端信任锚和端到端密钥。服务端使用单独的设备凭据完成认证。二维码只应扫描自己控制的 Mac。

- 平时换手机，在设置点「断开并撤销」，再生成新邀请。服务端会清除原手机令牌、提醒登记、密文快照和待办。
- 永久注销一台 Mac 时，先确认选中的资料文件属于该设备，停止其连接，再执行 `python3 -B Relay/profile.py revoke "$profile"`。注销成功才删除本机对应文件，旧设备不能继续配对。
- 再次生成邀请会替换旧邀请和旧的手机连接。二维码有效期 120 秒，快照可见期 50 秒，操作可取期 60 秒，回执可取期 120 秒。正常运行时每 30 秒清理过期数据，快照超过 90 秒、操作超过 150 秒后进入清理范围。备份另有保留周期。
- 服务端保存凭据摘要、时序与必要的路由元数据。任务和指令使用 CryptoKit AES-GCM 封装，操作和回执绑定各自的类型与标识。开启 APNs 后，服务端需要持有 Apple 设备令牌。它不持有会话解密密钥。

## 验收和回退

在 Mac 仓库根目录执行。测试使用合成会话与一次性授权，结束后撤销。不要打开 shell 跟踪，也不要输出 Compose 展开配置。

```sh
python3 -B Relay/verify.py
```

验证 Island 证书、匿名拒绝、角色隔离、一次性邀请、条件读取、重复指令去重、回执和撤销。共用 443 且已配置 Connect 时可以附加 `--connect` 核对原证书。SSH 目标需明确设置，校验使用专门的测试连接，不操作现有用户会话。

- 只回退后端时，先核对上一版本的结构兼容性，在其版本目录启动原 Compose 服务，完成健康检查再切回目录链接。没有旧镜像时，必要时只停止 Island 后端。不要删除数据卷或覆盖共享库。
- [入口切换脚本](deploy/switch-edge.sh) 的 `activate` 仅限初次迁移。它依赖已存在的 Connect 直连配置、预演入口、旧配置备份和空闲连接。新入口预演在回环端口 19443，由 `python3 -B Relay/verify.py --staging` 验证。已经切换后只运行 `verify`。
- 只有需要把公网 443 完整交还 Connect 时，才在确认维护窗口和无活跃连接后于服务器 `edge` 目录运行 `sudo -n bash switch-edge.sh rollback`。这会停止 Island 公网入口，移除本次添加的 Connect 回环覆盖并重启 Connect。随后核对直连 TLS 和共享服务。
- 记录自己的证书到期时间，预留轮换与恢复时间。先在新目录生成新身份，线下验证信任锚与证书链，保留旧身份用于回退，再切换入口并为设备更新资料。不要修改系统全局信任或关闭 TLS 校验。

## 可选的 Apple 推送

默认个人开发构建与示例容器均未启用。完成以下准备后，先限定到测试设备验收，避免混用环境。

1. 在有推送能力的开发团队为手机标识 `app.jiavis.island.mobile` 配置 Push Notifications。Xcode 构建设置 `MOBILE_PUSH=YES`，开发用 `APNS_ENVIRONMENT=development`，生产用 `production`，检查实际签名中的 `aps-environment`。本地个人安装脚本固定关闭这一能力。
2. 将 Apple 授权密钥安全存放在服务器项目密钥目录。只给容器实际运行 UID 65532 必要的读取权限。单独 `apns.env` 提供 `APNS_TEAM`、`APNS_KEY_ID` 和 `APNS_ENV`，环境值为 `sandbox` 或 `production`。参考[可选 Compose 覆盖](deploy/compose.apns.example.yaml)。用 `docker compose -f compose.yaml -f compose.apns.example.yaml config --quiet` 核对，确保原有 MySQL 和 Redis 环境仍生效。
3. 只重新部署后端，确认设备已授权并登记，实测 iPhone 锁屏、解锁、手表佩戴与离线、点击后刷新以及关闭通知后的撤销。服务端只发通用提醒，实际操作需要重新取回有效卡片。过期设备返回 410 时清理对应登记。
4. Apple 负责决定通知显示在哪台设备。当前实现没有对实时活动进行远程逐秒推送。详见 [Apple APNs 请求说明](https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns) 和 [手表通知转发](https://developer.apple.com/documentation/watchos-apps/taking-advantage-of-notification-forwarding)。
