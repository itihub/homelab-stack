.DEFAULT_GOAL := help
.PHONY: help init deploy deploy-all pull restart down logs ps
export s service

help:
	@echo '部署命令'
	@echo '  make init                   初始化公共 Docker 网络'
	@echo '  make deploy-all             按目录编号部署所有层'
	@echo '  make deploy s=<模块>        部署指定模块'
	@echo '  make pull s=<模块>          拉取镜像并更新服务'
	@echo '  make restart s=<模块>       重启该模块的容器'
	@echo '  make down s=<模块>          停止并移除该模块的容器'
	@echo '  make logs s=<模块>          实时查看日志'
	@echo '  make ps s=<模块>            查看容器状态'
	@echo ''
	@echo '模块可使用目录名或简称，例如 02-middleware 或 middleware。'
	@echo '只部署 MySQL 和 Redis 的示例'
	@echo '  make deploy s=middleware service="mysql redis"'

init:
	@./deploy.sh 00-network up

deploy-all:
	@set -e; for file in [0-9][0-9]-*/docker-compose.yml; do ./deploy.sh "$${file%/*}" up; done

deploy:
	@set -f; ./deploy.sh "$$s" up $$service

pull restart down logs ps:
	@./deploy.sh "$$s" $@
