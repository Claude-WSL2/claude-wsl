# 本机开发端口转发

在工作区启动开发服务后，运行 `.\Claude-WSL forward 5173`，在 Windows 打开 `http://localhost:5173`。关闭命令窗口停止监听。两端使用同一个十进制端口（1024–65535，无前导零，排除工作区代理 3128）。

- [命令入口](../../outputs/Forward-Port.cjs) 保留 `forward(port, connect)`，返回监听成功后的 Node Server。 [Windows 实现](windows/Forward-Port.cjs) 仅监听 127.0.0.1，每个连接启动一个隐藏的 wsl.exe，标准输入输出传递字节，客户端断开即终止对应进程。
- [Linux 桥接](linux/claude-port-bridge) 由 core 部署到 `/usr/local/sbin/claude-port-bridge`（root:root 755）。root 进入 claude-work 后由 setpriv 降至 claude，socat 仅连接命名空间内的 IPv4 回环。模块只维护进程和连接，无持久写入，不修改防火墙和代理。
- 仓库根运行 `node --test modules/forward/tests/forward.cjs`，Windows 需 Git for Windows。测试使用临时回环端口、模拟进程和替换执行目标的 Bash 副本。
- 来源或安装异常先跑 `python -B work/tests/test-guest-sources.py`（比较当前提交归档）。涉及命名空间、权限或实际客户端时，再检查 CI 的 guest-e2e 和一次性 Windows 安装测试。
