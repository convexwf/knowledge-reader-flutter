# Knowledge Reader Flutter

Android 阅读客户端，可从本地 Suite server 同步目录并下载离线阅读包。

## 本地联调

确保 Docker Desktop 已启动，并连接或启动一个 Android emulator，然后在仓库根目录运行：

```bash
./run-local.sh
```

脚本会启动 `../knowledge-suite` 中的 `knowledge-ingest-server`，等待健康检查，通过 `adb reverse` 将设备的 `127.0.0.1` 映射到宿主机服务端口，再启动 `flutter run`。它会从运行中的容器读取 token，并让本次调试构建使用本地 server；应用原先保存的 server 配置不会被改写。

如果连接了多个 Android 设备，指定目标设备：

```bash
DEVICE_ID=emulator-5554 ./run-local.sh
```

如果 Suite server 不在默认的 `../knowledge-suite`，可以指定目录；Flutter SDK 不在 `PATH` 时也可以指定可执行文件：

```bash
KNOWLEDGE_SUITE_DIR=/path/to/knowledge-suite FLUTTER_BIN=/path/to/flutter ./run-local.sh
```

脚本只启动或复用 Docker 服务，不会清空 `knowledge-store`。关闭应用不会停止服务端容器。
