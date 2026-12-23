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
4. **候选生成（不改）**：大厂 Cloudflare 域名表
   （`VENDOR_DOMAINS`：visa 各地区站、openai、shopify 等）、社区
   优选域名、HTTPS 钥匙域名、公共 DoH 端点池（DNSPod / AliDNS /
   360 / Cloudflare / Google / Quad9 等 IP 字面量端点）、Cloudflare
   网段抽样与投毒检查，全部与目标站点无关，原样保留。公共 DNS
   仍然从不查询目标站本身来取候选。
5. **linux.do 专属服务（禁用，不删代码）**：
   - **atlas 节点表**（`atlas.1molchuan.top/v1/routes`）：CFluxDo
     作者维护的 linux.do 节点表。Rust 侧仅在配置传入
     `atlas_routes_url` 时才拉取，V2EX 版 Dart 层**不传此值**，
     候选只来自本地竞速（公共 DoH + 网段抽样）。`select_mode`
     仍传 `local_atlas`（模式名沿用，含义是「本地竞速，atlas
     有则参与」，无 atlas 时自动退化为纯本地）。
   - **加速查表**（`doh_routes_url` / 签名节点列表）：不传，不启用。
   - **cfhub 探针上报**（`report_url` / `share_measurements`）：
     不传 / 恒 false，不上报。
   - **额外覆盖主机**（`extra_covered_hosts`，原登记 atlas、
     cfhub6、idcflare.com）：不登记。
   - `examples/gateway_bench.rs` 的公共加速端点改为占位地址。

## 构建取舍

- 只开 `ech` 特性，不开 `browser-tls`（BoringSSL 复刻 WebView
  ClientHello 指纹）。理由：browser-tls 构建链需要 cmake + libclang
  （bindgen）+ rama/boringssl，CI 失败面大；V2EX 的 Cloudflare
  挑战强度低于 linux.do，暂不需要指纹复刻。若真机出现登录过盾
  后仍 403，再考虑开启（Dart 侧需同步传 `browser_tls: true`）。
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
