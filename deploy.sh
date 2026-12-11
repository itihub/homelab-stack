#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "用法: ./deploy.sh <编号目录或简称> [up|pull|restart|down|logs|ps] [服务名 ...]"
  echo "示例: ./deploy.sh middleware up mysql redis（仅 up 支持指定服务）"
}

fail() { printf '错误: %s\n' "$*" >&2; exit 1; }

if [[ ${1:-} == --help ]]; then usage; exit 0; fi
if (( $# == 0 )); then usage >&2; exit 2; fi

# 从仓库根目录定位模块，支持完整目录名或唯一简称。
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
target=${1%/}
action=${2:-up}
case "$action" in
  up|pull|restart|down|logs|ps) ;;
  *) fail "未知操作 $action" ;;
esac

# SSH 会在远端 shell 中解析命令，只允许服务名使用 Compose 支持的字符。
(( $# <= 2 )) || [[ $action == up ]] || fail "只有 up 支持指定服务"
service_args=''
for service in "${@:3}"; do
  [[ $service =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] || fail "服务名无效: $service"
  service_args+=" $service"
done

[[ $target =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]*$ ]] || fail "模块名无效"
if [[ ! $target =~ ^[0-9][0-9]- ]]; then
  shopt -s nullglob
  matches=([0-9][0-9]-"$target"/docker-compose.yml)
  (( ${#matches[@]} == 1 )) || fail "无法唯一定位模块 $target，请填写完整目录名"
  target=${matches[0]%/*}
fi
[[ -f $target/docker-compose.yml ]] || fail "$target 缺少 docker-compose.yml"

# 相对路径以远端用户家目录为基准。限制字符以便安全传给 SSH 和 rsync。
host=${REMOTE_HOST:-homelab}
base=${REMOTE_BASE_DIR:-stacks}
base=${base#\~/}
[[ $host =~ ^[a-zA-Z0-9][a-zA-Z0-9_.@-]*$ ]] || fail "REMOTE_HOST 需为 SSH 别名或 user@host"
[[ $base =~ ^/?[a-zA-Z0-9_-][a-zA-Z0-9_./-]*$ && /$base/ != */../* ]] || fail "REMOTE_BASE_DIR 路径无效"
remote_dir=$base/$target
compose='docker compose --env-file ../.env.global'
stack_env=''
if [[ -f $target/.env.example ]]; then
  stack_env=$target/.env
  # 后加载的模块变量可以覆盖全局变量。
  compose+=' --env-file .env'
fi

# 只有启动、更新和重启需要同步本地配置，其余操作使用远端已有文件。
case "$action" in
  up|pull|restart)
    [[ -s .env.global ]] || fail "请先从 .env.global.example 创建 .env.global"
    [[ -z $stack_env || -s $stack_env ]] || fail "请先从 $target/.env.example 创建并填写 $stack_env"
    echo "同步 $target 到 $host:$remote_dir"
    ssh "$host" "umask 077 && mkdir -p '$remote_dir'"
    rsync -az --chmod=F600 .env.global "$host:$base/.env.global"
    if [[ -n $stack_env ]]; then
      rsync -az --chmod=F600 "$stack_env" "$host:$remote_dir/.env"
    fi
    # 环境文件单独同步并限制权限。--delete 清理远端编排目录中本地已删除的文件。
    rsync -az --delete --exclude='.env' --exclude='.git/' --exclude='*.tmp' \
      "$target/" "$host:$remote_dir/"
    ;;
esac

# 校验成功后再执行对应操作。pull 先拉取镜像，再沿用 up 的启动流程。
remote_command="cd '$remote_dir' && $compose config -q"
operation=$action
ssh_opts=()
case "$action" in
  up|pull)
    if [[ $action == pull ]]; then remote_command+=" && $compose pull"; fi
    operation='up -d'
    # 整层启动时清理孤儿容器。中间件启动时等待健康检查。
    if [[ -z $service_args ]]; then operation+=' --remove-orphans'; fi
    if [[ $target == 02-middleware ]]; then operation+=' --wait --wait-timeout 180'; fi
    operation+=$service_args
    ;;
  logs)
    if [[ -t 1 ]]; then ssh_opts+=(-t); fi
    operation='logs -f --tail=100'
    ;;
esac
echo "校验 $target 并执行 $action"
ssh "${ssh_opts[@]}" "$host" "$remote_command && $compose $operation"
