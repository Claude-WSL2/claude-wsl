# 开发数据库

代码还在原路径。迁移时把本文移到模块目录的 `README.md`。搬动前先读[迁移规则](../../MODULES.md#迁移一个模块)。

- **范围。** [服务管理](../../work/linux/devservices)、[MySQL 配置](../../work/linux/devservices-my.cnf)和 `mysql`、`redis-cli`、`mc` 客户端命令，属于 `devdata` 组件。程序本体来自[离线介质](../../work/rebuild/README.md)，在线安装不提供。
- **不重置数据。** 只有显式传 `--fresh-dev-data` 才初始化空库和新凭据。已有数据目录和环境文件优先保留，升级和重新核验都不初始化。
- **只监听回环。** 服务以普通用户运行，端口已占用时视为已在运行，不抢占。
- **凭据**留在用户主目录的私有文件，不进日志、夹具或仓库。

没有单独的专项测试。来源和权限运行 `python -B work/rebuild/guest/deploy.py check-sources`，真实初始化按[离线重建](../../work/rebuild/README.md)在演练发行版验证，分别覆盖全新初始化和已有数据。缺少离线介质时标为未验证。
