# homelab-stack

在本地维护 Compose 文件、服务配置和环境变量，通过 SSH 和 rsync 部署到一台 Linux 主机。每层是独立的 Compose 项目，共享一个 Docker 桥接网络。请求从 Nginx 进入 New API，New API 通过服务名连接 MySQL 和 Redis。

| 目录 | 用途 | 默认访问方式 |
| --- | --- | --- |
| `00-network/` | 创建公共网络，默认名为 `homelab_net` | 一次性容器 `network-init` 执行成功后退出，`Exited (0)` 属于正常状态 |
| `01-gateway/` | Nginx 反向代理、Portainer CE | 远端回环地址上的 HTTP 8080 和 HTTPS 9443 |
| `02-middleware/` | MySQL 8.4、Redis 7（启用 AOF）、PostgreSQL 18 | Docker 宿主机回环地址的 `3306`、`6379`、`5432` |
| `03-apps/` | New API | Nginx 转发至 `new-api:3000` |

## 首次部署

1. **准备 SSH 和运行环境。** 本地需要 Bash、OpenSSH 客户端、rsync 和 GNU Make，Windows 可用 WSL。远端需要 rsync、Docker Engine 和支持多份 `--env-file`、`up --wait-timeout` 的 Compose v2 或更新版本。SSH 用户需要能写入部署目录并操作 Docker。先用主机别名检查连接。

   ```bash
   ssh homelab 'docker compose version && docker info >/dev/null && rsync --version'
   ```

2. **准备环境变量。** 本次初始化的工作区已经有四份本地配置和随机密码。新克隆的仓库可从模板复制，已有配置请保留。

   ```bash
   cp -n .env.global.example .env.global
   for stack in 01-gateway 02-middleware 03-apps; do
     cp -n "$stack/.env.example" "$stack/.env"
   done
   ```

   - 在 `.env.global` 确认 `NETWORK_SUBNET` 与局域网、VPN 及现有 Docker 网段互不重叠。时区默认 `Asia/Shanghai`。
   - 在 `02-middleware/.env` 填写 `MYSQL_ROOT_PASSWORD`、`REDIS_PASSWORD` 和 `POSTGRES_PASSWORD`。每个值可独立运行一次 `openssl rand -hex 32` 生成。已有部署补充 `POSTGRES_PASSWORD` 即可。
   - 在 `03-apps/.env` 填写计划使用的库名、用户名和应用专用密码。复制中间件的 `REDIS_PASSWORD`，并独立生成 `SESSION_SECRET`。随机十六进制密码可直接用于数据库连接串和 Redis URL。

3. **启动网络、网关和所需的中间件。** 在仓库根目录执行以下命令。New API 使用 MySQL 和 Redis，部署会等待这两个服务通过健康检查。

   ```bash
   make init
   make deploy s=gateway
   make deploy s=middleware service="mysql redis"
   ```

4. **创建业务库和账号。** MySQL 首次启动只初始化系统库和管理员账号。首次部署 New API 前，在远端容器内以 root 登录 MySQL。密码输入提示中使用 `02-middleware/.env` 的 `MYSQL_ROOT_PASSWORD`。已有匹配的业务库和账号时，可以跳过创建。

   ```bash
   ssh -t homelab 'cd ~/stacks/02-middleware && docker compose --env-file ../.env.global --env-file .env exec mysql mysql -u root -p'
   ```

   以下 SQL 使用默认库名和用户名。按 `03-apps/.env` 调整，并把密码占位符替换为应用专用的 `MYSQL_PASSWORD`。

   ```sql
   CREATE DATABASE IF NOT EXISTS `new_api` CHARACTER SET utf8mb4;
   CREATE USER IF NOT EXISTS 'new_api'@'%' IDENTIFIED BY '替换为应用的 MYSQL_PASSWORD';
   GRANT ALL PRIVILEGES ON `new_api`.* TO 'new_api'@'%';
   ```

   `CREATE USER IF NOT EXISTS` 会保留已有账号的密码。随后回到本地终端部署应用。

   ```bash
   make deploy s=apps
   ```

   业务库和账号就绪后，可用 `make deploy-all` 按编号重新部署所有层。

5. **访问服务。** 在本机另开一个终端，保持 SSH 转发运行。

   ```bash
   ssh -N -L 8080:127.0.0.1:8080 -L 9443:127.0.0.1:9443 homelab
   ```

   打开 [New API](http://localhost:8080) 完成初始化，再打开 [Portainer](https://localhost:9443) 创建管理员账号。Portainer 首次使用自签名证书，并通过远端 Docker socket 管理容器。若将 `01-gateway/.env` 中的 `GATEWAY_BIND_IP` 改为远端主机的局域网地址并重新部署 gateway，Nginx 和 Portainer 的端口都会发布到该地址。

## 日常操作

| 命令 | 行为 |
| --- | --- |
| `make deploy s=middleware` | 同步配置，校验并启动服务，Compose 按变更重建容器 |
| `make deploy s=middleware service=postgresql` | 只启动 PostgreSQL，已运行的其他中间件继续运行 |
| `make pull s=apps` | 同步配置，拉取配置标签对应的镜像并执行 `up -d` |
| `make restart s=gateway` | 同步配置并重启现有容器，适合重新读取 `nginx.conf` 等挂载文件 |
| `make ps s=apps` | 查看远端项目的容器状态 |
| `make logs s=apps` | 显示最近 100 行并跟踪日志，按 Ctrl+C 退出 |
| `make down s=apps` | 移除该层容器，命名卷及其数据保留在远端 |

每个操作都支持编号目录和唯一简称。没有 Make 时可直接运行 `./deploy.sh 02-middleware pull`。修改容器环境变量、端口或镜像后用 `deploy`；仅修改挂载文件内容时用 `restart` 让进程重新读取。单实例服务重建期间可能短暂中断。

`make deploy` 的 `service` 参数可以指定一个或多个 Compose 服务名，多个名称用空格分隔，例如 `service="mysql redis"`。也可以直接运行 `./deploy.sh middleware up mysql redis`。省略 `service` 会启动这一层的全部服务。即使只选择部分服务，Compose 仍会解析整份文件，因此该层的必填变量都需要配置。

## 连接中间件

| 服务 | Docker 宿主机默认地址 | 容器间连接地址 |
| --- | --- | --- |
| MySQL | `127.0.0.1:3306` | `mysql:3306` |
| Redis | `127.0.0.1:6379` | `redis:6379` |
| PostgreSQL | `127.0.0.1:5432` | `postgresql:5432` |

可在 `02-middleware/.env` 中用 `MYSQL_PORT`、`REDIS_PORT` 和 `POSTGRES_PORT` 修改宿主机端口。留空时使用上表默认值。同一 Docker 网络中的连接地址保持上表所列的服务名和容器端口。若需要允许局域网直连，可将 `MIDDLEWARE_BIND_IP` 改为 Docker 宿主机的局域网 IP，再重新部署对应服务。

通过 SSH 从本机连接远端中间件时，可执行以下命令，再用客户端连接本机对应端口。MySQL 使用已授权的业务账号。

```bash
ssh -N -L 3306:127.0.0.1:3306 -L 6379:127.0.0.1:6379 -L 5432:127.0.0.1:5432 homelab
```

## 为应用创建 PostgreSQL 数据库

PostgreSQL 首次启动会创建默认的 `postgres` 数据库和管理员账号。需要业务库时，在远端容器内打开 `psql`。

```bash
ssh -t homelab 'cd ~/stacks/02-middleware && docker compose --env-file ../.env.global --env-file .env exec -u postgres postgresql psql -d postgres'
```

在 `psql` 中为应用创建独立的登录角色和数据库。将示例中的 `app_user` 和 `app_db` 换成实际名称，按 `\password` 的提示输入应用密码。

```sql
CREATE ROLE app_user LOGIN;
\password app_user
CREATE DATABASE app_db OWNER app_user;
```

应用容器通过 `postgresql:5432` 连接自己的数据库。

## 文件同步与数据

- `deploy.sh` 默认连接 SSH 别名 `homelab`，编排文件放在远端登录用户的 `~/stacks`。可按次覆盖，例如 `REMOTE_HOST=lab REMOTE_BASE_DIR=/srv/stacks make deploy s=apps`。路径支持绝对路径或相对家目录的路径，目录名使用字母、数字、下划线、点和短横线。
- `up`、`pull`、`restart` 同步全局变量、目标层的私有变量、Compose 文件和配置文件。Compose 先加载 `.env.global`，再加载层内的 `.env`，后者可覆盖同名全局值。远端真实环境文件权限设为 `600`。`ps`、`logs`、`down` 使用已部署的配置。
- **远端每个 Stack 的编排目录专供 rsync 使用。** 同步使用 `--delete` 清理本地已删除的文件。备份请放在编排目录之外。
- `.gitignore` 忽略真实环境文件，模板可提交。保留一份安全的环境文件备份；已有 MySQL 或 PostgreSQL 数据目录的密码变更需要先在数据库中改密，再更新相关环境文件。
- 回退配置时可用 `git restore --source=<提交号> -- <文件路径>`，检查差异后重新部署对应层。需要精确回退镜像时，在配置中固定镜像版本或 digest，并单独备份数据库。

### Docker 命名卷

Compose 在远端创建命名卷，并以默认项目名作为前缀。可以在远端运行 `docker volume ls` 查看。

| 服务 | 默认卷名 | 容器路径 |
| --- | --- | --- |
| Portainer | `homelab-gateway_portainer-data` | `/data` |
| MySQL | `homelab-middleware_mysql-data` | `/var/lib/mysql` |
| Redis | `homelab-middleware_redis-data` | `/data` |
| PostgreSQL | `homelab-middleware_postgresql-data` | `/var/lib/postgresql` |
| New API | `homelab-apps_new-api-data` | `/data` |

重建容器或执行 `make down` 会保留这些卷。执行 `docker compose down -v` 会删除该项目的命名卷及数据。Nginx 和 Redis 的配置文件继续从编排目录只读挂载，Portainer 继续挂载 Docker socket。

**从宿主机目录迁移时**，新卷需要单独恢复数据，旧 `DATA_ROOT` 目录里的数据会留在原处。重新部署前先备份已有数据，并安排停机恢复。MySQL 和 PostgreSQL 可分别用 `mysqldump` 和 `pg_dump` 导出，Redis、Portainer 和 New API 可停写后备份各自的数据目录。确认数据恢复成功后再让应用接入。

## 扩展服务

Kafka、Doris 可加入 `02-middleware`，自研应用或监控可加入 `03-apps`。服务加入 `homelab_net` 后，以唯一服务名作为内部主机名。新增独立层时，创建 `NN-名称/docker-compose.yml`，引用与现有层相同的外部网络；需要私有变量时一并创建 `.env.example` 和本地 `.env`。新层会自动纳入 `make deploy-all`。
