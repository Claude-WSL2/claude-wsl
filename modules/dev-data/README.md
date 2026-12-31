# 开发数据库

用户态 MySQL、Redis 和 MinIO 的启停脚本与客户端命令，属于 `devdata` 组件。程序本体来自[离线介质](../../work/rebuild/README.md)，在线安装不提供。搬动文件前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **命令。** [devservices](linux/devservices) 接受 `start`、`stop`、`status` 和 `autostart`，默认显示状态。`mysql`、`redis-cli`、`mc` 只补库路径并转给离线介质里的客户端。部署的 `.bashrc` 不调用 `autostart`，需要时由用户自己加上。
- **只监听回环。** [MySQL 配置](linux/devservices-my.cnf)和启动参数都绑定 `127.0.0.1`。服务以普通用户运行，端口已占用时视为已在运行，不抢占。
- **不重置数据。** 只有显式传 `--fresh-dev-data` 才由部署器的 `initialize_dev_data` 初始化空库和新凭据。已有数据目录和环境文件优先保留，目录不完整时停止并保留原文件。升级和核验都不初始化。
- **凭据**留在 `~/.local/etc/devservices.env`（0600）和 MySQL 的私有日志，不进公共日志、夹具或仓库。

运行 `python3 -B modules/dev-data/tests/test_dev_data.py`（Linux，离线，用替身程序，不启动数据库）。真实初始化按[离线重建](../../work/rebuild/README.md)在演练发行版验证，分别覆盖全新初始化和已有数据。缺少离线介质时标为未验证。
