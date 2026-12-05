# Box for Root

> Android Root 环境（Magisk / KernelSU / APatch）下的透明代理工具箱：统一管理 mihomo、sing-box、xray、v2fly、hysteria 等核心，并把 TProxy / TUN / Redirect 的规则编排、订阅与资源更新、WebUI 部署收进一套脚本。

[![release](https://img.shields.io/github/v/release/Hychan2333/box_for_root?label=release)](https://github.com/Hychan2333/box_for_root/releases)
[![license](https://img.shields.io/github/license/Hychan2333/box_for_root)](./LICENSE)
[![module](https://img.shields.io/badge/module-box__for__root-blue)](./module.prop)

本项目 fork 自 [boxproxy/box](https://github.com/boxproxy/box)，是一份按个人习惯调整过的默认配置分支。

## 与上游的差异

- 默认核心由 `mihomo` 改为 `sing-box`，随时可以在 `settings.ini` 的 `bin_name` 切回
- 默认网络模式 `tun` → `tproxy`，`quic` 改为 `disable`
- 移除 TUN 的 `stack` 写入等新版 sing-box 已弃用或会报错的代码
- mihomo 规则集改用 xkww3n 的 `text` / `text-plus`
- 停止下载 sing-box 已不支持的 `geoip.db` / `geosite.db`
- sing-box 出厂配置默认直连：模板里只有一个 `direct` 出站（`route.final: "direct"`），不再预置假节点
- 新增 `subconv.sh`：Clash 订阅 / 分享链接 / sing-box 配置都能转换成可用的出站，启动时自动导入
- 模块自身的下载默认直连，不再被自己的透明代理抓走（`settings.ini` 的 `download_direct`）
- 更新源改为本仓库

## 兼容性

- Root：Magisk / KernelSU / APatch
- 内核需支持 TPROXY（`cap_tproxy4/6`），不支持时自动降级为 `redirect`
- 核心：`sing-box ≥ 1.14.6`，1.14.x 与 1.15.x 均可启动

> 启动时按 `/data/adb/box/settings.ini` 的 `bin_name` 与 `network_mode` 选择核心与模式，两者不匹配会直接启动失败。

## 关于规则集

mihomo 的 8 个 rule-provider、sing-box 的 4 个 rule_set 都取自 xkww3n/Rules 的同一批规则（mihomo 用 text / text-plus，sing-box 用 sing-ruleset 的 source JSON），仅 Fake-IP-Filter 与 private_domain 仍用 .mrs。

## 使用注意

- **装好就是直连**：`box/sing-box/config.json` 的模板里只有一个 `direct` 出站，`route.final` 也是 `direct`，所以没填订阅也能正常上网，不会出现"连不上假节点导致整台机器没网"的情况。导入订阅后会自动切成 `proxy`。
- **填订阅**：改 `/data/adb/box/settings.ini` 的 `subscription_url_singbox`。支持 Clash/mihomo 订阅、`vless://` `trojan://` `ss://` `hysteria2://` 链接列表（明文或 base64）、完整 sing-box 配置，也支持本地文件（绝对路径或 `file://`）。改完重启模块或开机即自动导入，不用敲命令。
- **下载默认直连**：`download_direct="true"` 时模块的所有下载（内核、规则、订阅、WebUI、yq）都绕开自己的代理；改成 `"false"` 才走代理。GitHub 相关地址仍受 `use_ghproxy` / `url_ghproxy` 控制。
- **升级会覆盖配置**：安装包会用新配置覆盖 `/data/adb/box/{mihomo,sing-box}/` 下的文件，`settings.ini` 走合并。升级后请确认订阅链接还在，以及 `box/sing-box/config.json` 没被旧配置盖回去。
- **别给 `config.json` 写注释**：模块内部用 `yq` 改写它，JSONC 的注释会被剥掉并重排格式，保持纯 JSON。
- **WebUI 不会自动下载**：模板里配了 `external_ui: "ui"` 和 zashboard 地址，但需要手动执行 `box.tool upxui`；`/ui/` 打开空白就是这个原因。
- **redirect 模式没有 DNS 劫持**：sing-box 没有独立 DNS 监听口，`network_mode="redirect"` 时 53 端口会指向不存在的监听，建议用 `tproxy` 或 `tun`。
- 出问题先看 `/data/adb/box/run/sing-box.log` 和 `mihomo.log`。

## 问题反馈

该分支仅为个人维护，只会时不时修一些小问题，配套软件box尚未新拉分支，所以可能会出现不确定的兼容性，应该是没啥问题的，后面自己会再改一份个人偏好的配套软件。
如果有任何问题请提issues，不过修复周期不定。

## 致谢

感谢 [CHIZI-0618/box4magisk](https://github.com/CHIZI-0618/box4magisk)、[CHIZI-0618/AndroidTProxyShell](https://github.com/CHIZI-0618/AndroidTProxyShell)、[taamarin/box_for_magisk](https://github.com/taamarin/box_for_magisk) 提供的设计思路与实现，规则数据来自 [xkww3n/Rules](https://github.com/xkww3n/Rules)。

## License

[GPL-3.0](./LICENSE)