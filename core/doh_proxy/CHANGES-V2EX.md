# fluxdo_doh 的 V2EX 改造说明

本仓库是 [1molchuan/fluxdo_doh](https://github.com/1molchuan/fluxdo_doh)
（CFluxDo 的 Rust 核心，本地 HTTP CONNECT 代理 + DoH + ECH + Cloudflare
节点竞速优选）的改造版：目标站点从 linux.do 换成 V2EX，实现国内网络
免翻墙直连。FFI 接口（`doh_proxy_*`）保持不变。

## 目标站点定义

- 主域名：`www.v2ex.com`（竞速探测的内层 SNI 与 `/cdn-cgi/trace`
  期望的 `h=` 值，见 `select.rs` 的 `PROBE_INNER_SNI`）
- 覆盖域名（走赢家节点 + ECH + MITM）：`v2ex.com`、`*.v2ex.com`、
  `v2ex.co`、`*.v2ex.co`（头像等静态资源在 `i.v2ex.co`），
  见 `edge_pin.rs` 的 `EdgePin::is_covered`
- 借钥匙域名：覆盖域名查不到自己的 ECH 配置时借 `www.v2ex.com` 的
  钥匙（`dns.rs` 的 `SHARED_ECH_KEY_HOST`）。Cloudflare 全网同一套
  ECH 钥匙、跨 zone 借用在原项目实测 Accepted；`i.v2ex.co` 借
  `www.v2ex.com` 钥匙这一点**待真机验证**

## 逐类改动

原源码 `linux.do` 硬编码约 177 处，处理方式分五类：

1. **功能常量（3 处，手工改）**
   - `select.rs` `PROBE_INNER_SNI`: `linux.do` → `www.v2ex.com`
     （竞速验证请求 `/cdn-cgi/trace` 查 `h=www.v2ex.com`）
   - `dns.rs` `SHARED_ECH_KEY_HOST`: `linux.do` → `www.v2ex.com`
   - `edge_pin.rs` `is_covered`: `linux.do / *.linux.do` →
     `v2ex.com / *.v2ex.com / v2ex.co / *.v2ex.co`
     （注意不能简单替换成 `www.v2ex.com`，否则裸域 `v2ex.com` 与
     `i.v2ex.co` 不在覆盖范围内）
2. **测试数据（约 150 处，有序替换）**：`connect.linux.do` →
   `edge.v2ex.com`、`cdk.linux.do` → `i.v2ex.co`、
   `credit.linux.do` → `fast.v2ex.com`、`cdn.linux.do` →
   `cdn.v2ex.com`、其余 `*.linux.do` → `*.v2ex.com`、
   `linux.do` → `www.v2ex.com`、`notlinux.do` → `notv2ex.com`。
   另手工修正三处大小写残留与语义：
   - `dns.rs` 路由表通配测试的表项名 `Linux.do` → `V2EX.com`
     （否则通配匹配不到 `www.v2ex.com`，测试必挂）
   - `proxy.rs` MITM 范围测试的 scope 改为真实配置
     `["v2ex.com", "v2ex.co"]`（原 scope `linux.do` 靠后缀匹配覆盖
     `cdn.linux.do`，替换成 `www.v2ex.com` 后覆盖不了 `cdn.v2ex.com`）
   - `fetch_shape.rs` 测试主机 `LINUX.DO` → `WWW.V2EX.COM`
3. **注释（约 20 处）**：域名随替换更新；涉及原项目实测结论的注释
   （如「2026-10-21 实测 linux.do ECH Accepted」）改写为注明来源
   与「V2EX 待真机验证」，不把 linux.do 的实测结论冒充 V2EX 的。
   全仓 `linux.do` 残留仅剩 3 处来源说明注释。
4. **候选生成（基本不改）**：大厂 Cloudflare 域名表
   （`VENDOR_DOMAINS`：visa 各地区站、openai、shopify 等）、社区
   优选域名、公共 DoH 端点池（DNSPod / AliDNS / 360 / Cloudflare /
   Google / Quad9 等 IP 字面量端点）、Cloudflare 网段抽样与投毒
   检查，全部与目标站点无关，原样保留。公共 DNS 仍然从不查询
   目标站本身来取**候选**；唯一例外是钥匙兜底（见下「第二轮
   修复」C），查的是 HTTPS 钥匙且有 ech 接受条件把关。
   HTTPS 钥匙域名表已更新（见下 B）。
5. **linux.do 专属服务**：
   - **atlas 节点表**（`atlas.1molchuan.top/v1/routes`）：首版
     禁用，2026-12-25 第二轮修复起**启用**（见下 D）：这是
     CFluxDo 作者的公共 atlas 服务（无令牌、通用 CF 节点池、
     附带 ECH 钥匙），V2EX 版借用其预筛候选，探测仍校验内层
     SNI=`www.v2ex.com`。`select_mode` 传 `local_atlas`。
   - **加速查表**（`doh_routes_url` / 签名节点列表）：不传，不启用。
   - **cfhub 探针上报**（`report_url` / `share_measurements`）：
     不传 / 恒 false，不上报。
   - **额外覆盖主机**（`extra_covered_hosts`）：只登记
     `atlas.1molchuan.top`（拉表请求走赢家节点 + ECH），不登记
     cfhub6 / idcflare.com。
   - `examples/gateway_bench.rs` 的公共加速端点改为占位地址。

## 第二轮修复（2026-12-25）

首版真机实测：代理在跑、开 v2rayNG 能加载，关代理一直转圈。
双审计确认根因是 ECH 钥匙链断裂 + 候选质量，逐项修复：

- **A. 主 DoH 换腾讯**（Dart config）：`doh_server` 与
  `doh_server_ech` 同传 `https://doh.pub/dns-query`，
  `doh_bootstrap_ips` / `doh_ech_bootstrap_ips` 传腾讯节点
  `1.12.12.12`、`120.53.53.53`。原主 DoH 阿里
  `dns.alidns.com` 对 `www.v2ex.com` 的 HTTPS 记录实测间歇
  污染（无 ech、异站 hint，wire 复测 3/3 污染），无 ech 应答
  还写 60s 负缓存 → 钥匙池空 → 竞速直接判 `no ech key`、
  候选根本不探 → 明文 SNI 降级被掐。腾讯 doh.pub wire 实测
  稳定返回带 ech 的正确记录。`public_doh` 种子保留腾讯 + 阿里，
  阿里种子补 v6 bootstrap `2400:3200::1`、`2400:3200:baba::1`。
- **B. 钥匙域名更新**（`select.rs` `HTTPS_KEY_DOMAINS`）：
  加入 `cloudflare-ech.com` 并排首位（实测 HTTPS 记录带 ech，
  阿里查也正确）；原三家 icook.tw / skk.moe / japan.com 实测
  当时全无 ech 记录，保留在后作第二把钥匙来源。
- **C. 钥匙兜底多端点竞速**（`select.rs` `gather`）：钥匙池
  为空且主 DoH 查 `www.v2ex.com` 也没给钥匙时，再用公共 DoH
  池 `public_query` 查目标站 HTTPS 记录，复用
  `accept_ech_answer` 投毒检查（只接受带 ech 的应答，污染
  应答无 ech 被拒），任一成功即入池。公共池「从不查目标站」
  是为候选防污染；查钥匙有 ech 接受条件把关，安全。
- **D. 启用 atlas**（Dart config）：传
  `atlas_routes_url=https://atlas.1molchuan.top/v1/routes` +
  `extra_covered_hosts=['atlas.1molchuan.top']`。借用 CFluxDo
  作者公共 atlas 的预筛节点池（≤10 个候选排在 vendor 前）；
  纯本地 vendor10+社区4+随机18 里随机大半国内不通，4s 竞速
  预算易整轮判负。依赖第三方公共服务的可用性，atlas 挂掉时
  自动退化为纯本地竞速。
- **E. browser-tls 开启**：CI 改 `--features ech,browser-tls`，
  装系统 `libclang-dev` 并设 `LIBCLANG_PATH`（不动 NDK 27 /
  `--platform 24`，保 minSdk 兼容）；Dart config 传
  `browser_tls:true` + `fingerprint_cache_path`（应用支持目录
  `net/fingerprint_template.json`，与 CFluxDo 一致），
  `webview_user_agent` 不传、用内置模板。探测竞速两边都
  rustls，browser-tls 只影响有赢家后的上游请求指纹（403
  嫌疑项）。若 CI 构建最终回退 ech-only，此处与 Dart 注释
  需同步改回（config 传了也无害，Rust 侧 cfg 掉）。
- **F. 诊断细分**：`doh_proxy_select_status` 新增
  `ech_key_count`、`last_race_candidates`、`last_race_probed`、
  `last_race_passed`、`last_race_failure`（失败类型汇总）；
  设置页「ECH 直连诊断」展示上轮竞速候选/已探/通过与失败
  细分，区分收集层问题（候选 0 / 钥匙 0）与探测层问题。

## 构建取舍

- 首版只开 `ech` 特性；2026-12-25 第二轮修复起开
  `ech,browser-tls`（BoringSSL 复刻 WebView ClientHello 指纹，
  见上 E）。构建链需要 cmake + libclang（bindgen）+
  rama/boringssl，CI 装系统 `libclang-dev` + `LIBCLANG_PATH`
  解决，不升 NDK。
- `cargo ndk --platform 24`（CFluxDo 用 28）：与 flutter_v2ex 的
  `flutter.minSdkVersion`（24）对齐。
- CA 证书：`build.rs` 在 `certs/` 缺失时用 openssl 现场生成并
  嵌入，Dart 侧经 `doh_proxy_get_embedded_ca_pem` 取 PEM 信任，
  不依赖 assets 文件。注意每次 CI 构建生成的 CA 都不同，这没问题：
  CA 只在 App 内部使用（Dio 信任 + WebView 放行），不进系统信任库。

## 已知风险 / 未验证项

- **未经真机验证**：ECH 握手对 `www.v2ex.com` 是否 Accepted、
  `i.v2ex.co` 借钥匙是否成立、竞速赢家节点对 V2EX 的可用率，
  都需要装到国内网络的真机上实测。方法本身在 linux.do 上已由
  原项目验证，V2EX 与 linux.do 同为 Cloudflare 橙云站点，
  原理上成立。
- V2EX 若对某些子域使用 Cloudflare 专用边缘（非共享池），赢家
  节点对该子域可能 403；`is_covered` 的注释里原项目已提示此
  风险，出现时把该子域移出覆盖范围或走 `extra_covered_hosts`
  反向处理（当前无此开关，需改代码）。
- 登录走 WebView + 本地代理 MITM：Google 账号登录的域名不在
  MITM 范围内，经代理隧道（DoH 解析 + 明文 SNI），国内直连
  Google 域名本身不通，**Google 登录大概率仍需代理/VPN**；
  账号密码登录在 www.v2ex.com 域内，应可直连完成。

## 许可证

上游 CFluxDo 为 GPL-3.0；fluxdo_doh 仓库未附 LICENSE 文件。
本改造版与移植了 CFluxDo Dart 代码的 flutter_v2ex 成品按
GPL-3.0 对待：自用无碍，分发需开源并保留版权声明。
