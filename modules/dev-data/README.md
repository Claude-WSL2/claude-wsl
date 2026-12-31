# 开发数据库

用户态 MySQL 和 Redis 的启停脚本与客户端命令，属于 `devdata` 组件。程序来自 Ubuntu 24.04 的 `mysql-server-core-8.0`、`mysql-client-core-8.0` 和 `redis-server`，随系统更新。搬动文件前先读[迁移规则](../../MODULES.md#迁移一个模块)。

## 使用

安装时勾选“开发数据库”，或在 Windows 的程序目录运行 `powershell -ExecutionPolicy Bypass -File .\outputs\Setup.ps1 -Components devdata`。然后在 Claude-WSL 终端运行：

```sh
devservices init    # 只需一次，创建空的 MySQL 数据库
devservices start
grep 'temporary password' ~/.local/var/mysql/log/error.log
mysql -u root -p    # 用临时密码登录，先执行 ALTER USER USER() IDENTIFIED BY '新密码';
```

`devservices` 另有 `stop`、`status` 和 `autostart`，默认显示状态。部署的 `.bashrc` 不调用 `autostart`，需要时自己加上。程序连接 `127.0.0.1` 的 3306 和 6379 端口。

## 约束

- **只监听回环。** [MySQL 配置](linux/devservices-my.cnf)和启动参数都绑定 `127.0.0.1`。服务以普通用户运行，端口已占用时视为已在运行，不抢占。Ubuntu 的 `redis-server` 包另带系统服务，安装时由 `policy-rc.d` 阻止启动，WSL 里没有 systemd，之后也不会自动启动。
- **不重置数据。** 只有 `devservices init`（部署器的 `--fresh-dev-data` 也调用它）会创建空库，数据目录已存在就不动。安装、升级和核验都不初始化。
- **凭据**留在 MySQL 的私有日志，不进公共日志、夹具或仓库。

## 旧离线介质留下的数据

旧离线介质自带 MySQL、Redis 和 MinIO，程序在 `~/.local/opt`，数据在 `~/.local/var`。更新只换脚本，两处都不删除。

- **还没装 Ubuntu 的包。** 面板的“更新”不会给已有组件补装软件包，脚本继续用旧程序。运行一次上面的 `Setup.ps1` 命令才会换。
- **MySQL 能直接换。** 脚本读取数据目录里 `mysql.ibd` 记录的版本。从 8.0.30 到 Ubuntu 当前版本之间的数据直接交给 Ubuntu 的程序。第一次升级不可撤销，所以先完整复制到 `~/.local/var/mysql/data.before-ubuntu`，空间不够就不启动。确认数据无误后可自行删除副本。
- **MySQL 不能直接换。** 数据来自更新的版本（例如 8.4），或早于 8.0.30 时，Ubuntu 的程序不会碰它，脚本继续用旧程序并说明原因。旧程序已不在时停止启动，数据保持原样。要换成 Ubuntu 的版本，用旧程序启动后以 `mysqldump` 导出自己的库，停止服务，把 `data` 目录改名留存，再 `init`、`start` 并导入。
- **Redis。** 旧介质用的就是 Ubuntu 24.04 的 7.0.15，数据文件不用转换。
- **MinIO** 已停止维护，不再安装或启动。文件原样留在 `~/.local/var/minio/data`，账号仍在 `~/.local/etc/devservices.env`。MinIO 用自己的格式存放内容，要取出文件，先临时启动旧程序，再用 `~/.local/opt/minio/mc` 复制出来：

  ```sh
  . ~/.local/etc/devservices.env
  MINIO_ROOT_USER=$MINIO_ACCESS_KEY MINIO_ROOT_PASSWORD=$MINIO_SECRET_KEY \
    ~/.local/opt/minio/minio server ~/.local/var/minio/data --address 127.0.0.1:9000
  ```

## 测试

运行 `python3 -B modules/dev-data/tests/test_dev_data.py`（Linux，离线，用替身程序，不启动数据库）。改动版本判断时，再用真实的 `mysqld` 分别核对全新初始化、同系列升级和更新版本的数据。
