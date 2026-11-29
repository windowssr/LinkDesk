# LinkDesk Relay

LinkDesk 0.3 测试版的独立转接服务。只处理配对、在线状态和客户端加密数据转发，没有视频转码、文件落盘或额外数据库。默认监听回环地址 `127.0.0.1:3290`，Compose 限制 128 MiB 内存与 0.5 CPU。

## 快速部署

在独立目录解压服务器转接包，或从源码仓库复制 `relay/`。需要 Docker Compose 和一个具有受信任证书的 HTTPS 入口。

```sh
mkdir -p data public
sudo chown 1000:1000 data
chmod 700 data
# 首次生成管理密钥；已有部署应保留原来的 .env 和 data。
umask 077
openssl rand -hex 32 | sed 's/^/LINKDESK_ADMIN_TOKEN=/' > .env
docker compose -p linkdesk up -d --build
```

将 Release 的安卓 APK 重命名为 `LinkDeskCompanion.apk`，放到 `public/`，手机即可通过 HTTPS 入口下载。服务器不需要安装 ADB。

已有 Caddy HTTPS 站点中可以加入独立路径：

```caddyfile
redir /linkdesk /linkdesk/ 308
handle_path /linkdesk/* {
    reverse_proxy 127.0.0.1:3290 {
        flush_interval -1
    }
}
```

Mac 配置地址为 `https://你的域名/linkdesk`，管理密钥为 `.env` 中的值。设备端使用独立、可撤销的凭据，手机不会得到管理密钥。不要公开 `.env`、`data/` 或设备配对码。部署时先检查端口与现有代理配置，避免覆盖其他服务。

健康检查：`GET /linkdesk/healthz`。APK 下载：`/linkdesk/downloads/LinkDeskCompanion.apk`。只想停止此项目时，在目录内执行 `docker compose -p linkdesk down`，保留数据与已有项目。

完整的连接步骤、后台运行设置和当前边界见仓库的 [远程连接说明](https://github.com/windowssr/LinkDesk/blob/main/docs/REMOTE.md)；Release 转接包中也附带 `REMOTE.md`。手机后台长连接仍待完整实机验收，本版作为公开测试版提供。
