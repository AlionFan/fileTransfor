# Coolify / Traefik 部署示例

`compose.joybeat.yaml` 使用现有的 `coolify` Docker 网络和 Traefik 的 HTTPS 入口。部署前在仓库根目录复制 `.env.example` 为 `.env`，设置 `RELAY_PASSWORD`，并在 Compose 文件中把两个路由的示例域名改成自己的域名。核对 Traefik 的入口名称、证书解析器和外部网络名称。

从仓库根目录执行：

```bash
docker compose --project-directory . -f deploy/compose.joybeat.yaml up -d --build
curl http://127.0.0.1:8008/health
```

服务绑定在本机的 8008 端口，外部客户端通过 Traefik 的 HTTPS 地址访问。Docker 数据卷保存上传文件和 SQLite。需要提供 Android 安装包时，将签名后的 APK 放到 `server/downloads/FileRelay-android.apk`，再重新构建服务端镜像。
