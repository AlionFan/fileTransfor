# FileRelay

私人文件和剪贴板中转站。macOS、Android 和网页客户端使用同一个服务器账号，共享文件列表和最新一条文本。Ubuntu 目前可通过网页使用。

## 直接使用

- 电脑打开 **https://filetransfor.joybeat.cn**，无需安装软件。
- 安卓在网页右上角点击“下载 Android”，或访问 **https://filetransfor.joybeat.cn/downloads/FileRelay-android.apk**，下载安装 APK。
- Mac 客户端可按下文的「构建 macOS」生成。
- 登录使用所连接服务器配置的账号和密码。自建服务可参照下文配置。

网页支持拖拽、批量上传、浏览器直接下载、查看来源设备与到期时间、删除服务器文件。登录后读取列表，页面可见时每 3 秒同步；离线显示连接中断并在恢复后重试。安卓支持原生文件选择，下载后 SHA-256 校验，可通过系统文件保存对话框保存至下载目录等位置，也可以分享到其他应用。

文件完整上传后开始计算 **24 小时**。到期即不可列出或下载，后台每 30 秒检查并删除磁盘文件；服务端停机期间无法清理，重启后立即检查。客户端本地副本不受服务器清理策略影响。

正式实例单文件上限 2 GiB、总配额 4 GiB。客户端采用 256 KiB 分块上传，避免单次大文件请求触发代理读取超时。上传中断会尝试取消；客户端离线或崩溃遗留的分块在闲置 1 小时后回收。当前不会跨页面刷新或应用重启自动续传。

## macOS HuB

1. 打开 FileRelay 并登录。关闭主窗口后，菜单栏里的 FileRelay 仍会运行。
2. 把 Finder 中的文件或选中的文字拖到当前屏幕顶部中央，等 HuB 弹出后拖入面板并松手。也可以把空鼠标移到顶部中央稍作停留，或从菜单栏打开 HuB。
3. 点「粘贴并发送」，或在 HuB 获得键盘焦点后按 `⌘V`，即可发送剪贴板里的文件、图片或文字。剪贴板图片保存为 PNG，和其他文件一起显示。
4. 在 HuB 中点击文件右侧的下载图标并选择保存位置。图片可直接复制到系统剪贴板，最新一条文本也有独立的复制按钮。

HuB 支持多文件上传。文件和图片保留 24 小时；发送文字会更新各端共享的最新一条文本。屏幕边缘触发无需辅助功能或输入监控权限。

## 文本剪贴板

各端共用最新一条文本，最多 100000 字符，服务器保留 24 小时，以版本号拒绝并发覆盖。

**网页：** 输入或粘贴文本后点“发送”；也可点击“读取本机剪贴板”。远端文本自动显示，点击“复制到本机剪贴板”接收。浏览器可能要求剪贴板权限；未允许时可直接粘贴或手动复制。网页关闭后停止同步，不能监控电脑其他应用的系统剪贴板。

**安卓：** 默认手动读取、发送和接收；可主动打开自动同步。Android 10 及以上限制后台读取剪贴板，因此仅在应用有焦点、位于前台时自动读取。不要将其理解为跨应用的全局后台监控。

自动同步可能包含你复制的密码等内容，请按需要开启。服务器经 HTTPS 传输，文件与文本按原始内容保存，目前没有端到端加密。

## 部署

网页静态文件位于 `server/web/`，由同一个 FastAPI 服务提供。以下命令在仓库根目录运行：

```bash
cp .env.example .env
# 设置 RELAY_PASSWORD，至少 8 字符，建议使用 12 字符以上的随机密码
docker compose up -d --build
curl http://127.0.0.1:8000/health
```

绑定 `127.0.0.1:8000`；使用 HTTPS 反向代理对外开放。可参考 `server/Caddyfile.example`，已有 Nginx 则反向代理至 8000，关闭上传缓冲并设置合适的请求体大小限制。无需 WebSocket。服务只运行**一个 worker、一个实例**，不能由多个进程共享同一数据目录。

使用 Coolify / Traefik 时，可参照 [部署示例](deploy/README.md)。

网页会话使用 HttpOnly、SameSite=Strict、HTTPS Secure Cookie，不把令牌写入 JavaScript 存储；写入请求带自定义请求头并校验来源。安卓和 macOS 把令牌存入系统安全存储。登录密码不保存在客户端。会话 30 天到期，退出登录撤销当前会话。修改服务器密码不会自动撤销原有会话；要强制退出所有设备，停止服务后清空 SQLite `sessions` 表。

Docker 数据卷保留上传文件和 SQLite。`docker compose down -v` 会删除卷中的全部数据。

## 构建 macOS

需要 macOS 12 或更高版本、Xcode 和 Flutter stable。以下命令在仓库根目录运行：

```bash
cd client
flutter pub get
flutter build macos --release
open build/macos/Build/Products/Release/file_relay.app
```

Mac 客户端默认连接 `https://filetransfor.joybeat.cn`，可以在登录页改用自建服务器。HuB 和主窗口共用同一登录会话、文件列表和分块传输逻辑。

## 构建 Android

需要 Flutter stable（本次 Flutter 3.50.0 / Dart 3.14.0）、完整 JDK（建议 21）、Android SDK 及必要组件。Android 安装包支持 Android 7.0 / API 24 及以上。

```bash
./scripts/bootstrap-client.sh
cd client
flutter build apk --release --target-platform android-arm64,android-arm,android-x64
```

发布版需要自行准备签名密钥，并在 `client/android/key.properties` 配置 `storeFile`、`storePassword`、`keyAlias`、`keyPassword`。更新同一应用须使用原签名密钥。缺少签名配置时，可使用 `flutter build apk --debug` 构建测试包。

APK 默认连接 `https://filetransfor.joybeat.cn`，也可以在登录页面修改服务器地址。正式客户端仅接受 HTTPS（localhost 本机调试例外）。

构建好的 APK 复制到 `server/downloads/FileRelay-android.apk` 后，重新构建服务端镜像，即可从网页提供下载。

## 开发和验证

```bash
python3 -m venv .venv
.venv/bin/pip install -r server/requirements-dev.txt
.venv/bin/python -m pytest -q server/tests
cd client
flutter analyze
flutter test
```

真实客户端集成测试使用独立数据目录，不指向正式数据：

```bash
RELAY_USERNAME=integration RELAY_PASSWORD=integration-test-password RELAY_DATA=/tmp/filerelay-web-test .venv/bin/uvicorn server.app:create_app --factory --host 127.0.0.1 --port 18947 --no-proxy-headers
# 另开终端，在 client 中运行
RELAY_TEST_URL=http://127.0.0.1:18947 flutter test test/relay_integration_test.dart
```

服务端测试覆盖 Cookie 会话与 CSRF、文件流式与分块传输、配额、分块顺序、未完成上传清理、到期访问和磁盘清理、剪贴板冲突及会话撤销。

参考：[浏览器剪贴板权限限制](https://developer.mozilla.org/en-US/docs/Web/API/Clipboard_API)、[Android 剪贴板限制](https://developer.android.com/about/versions/10/privacy/changes#clipboard-data)。

安卓模拟器集成测试（独立测试服务启动后）：

```bash
adb -s <设备ID> reverse tcp:18947 tcp:18947
cd client
flutter test integration_test/android_test.dart -d <设备ID>
```

测试用明文 localhost 只在 debug manifest 开放，发布 APK 保持 HTTPS 要求。测试设备应为无正式账号数据的独立模拟器。
