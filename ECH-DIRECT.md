# ECH 直连版（国内免翻墙访问 V2EX）

本仓库是 [guozhigq/flutter_v2ex](https://github.com/guozhigq/flutter_v2ex)
的改造版，移植了 CFluxDo 的 ECH 直连方法：App 内置 Rust 本地代理，
自己在 Cloudflare 共享池里竞速挑能连上 V2EX 的节点，用 ECH 加密
握手（内层 SNI 为 www.v2ex.com）直连，不依赖任何中转服务、不需要
翻墙。原理与改造细节见 fluxdo_doh 仓库的 `CHANGES-V2EX.md`。

> 许可证：flutter_v2ex 上游为 MIT；移植的 CFluxDo 代码为 GPL-3.0，
> 本成品整体按 GPL-3.0 对待，分发需开源。

## 仓库组织

两个仓库配合构建，fluxdo_doh 作为子模块挂在本仓库 `core/doh_proxy`：

```
flutter_v2ex/                  ← 本仓库
├── core/doh_proxy/            ← fluxdo_doh 子模块（Rust 核心）
├── lib/services/ech_proxy/    ← Dart FFI + 服务层
├── android/app/src/main/jniLibs/arm64-v8a/libdoh_proxy.so  ← CI 现场编译，不入库
└── .github/workflows/build-apk.yml
```

## fork 后需要做的确切步骤

1. 把两个仓库都 fork 到自己账号下：
   - `flutter_v2ex`（本仓库）
   - `fluxdo_doh`（Rust 核心改造版）
2. 在 fork 的 flutter_v2ex 里把子模块指向自己的 fluxdo_doh fork
   （如果交付时子模块还没加，用第二条命令添加）：

   ```bash
   git clone <你的 flutter_v2ex fork>
   cd flutter_v2ex
   # 已有子模块时改地址：
   git config -f .gitmodules submodule.core/doh_proxy.url <你的 fluxdo_doh fork 地址>
   git submodule sync
   git submodule update --init --recursive
   # 没有子模块时添加：
   # git submodule add <你的 fluxdo_doh fork 地址> core/doh_proxy
   git add .gitmodules core/doh_proxy
   git commit -m "chore: point doh_proxy submodule to my fork"
   git push
   ```

3. 打开 GitHub 仓库的 Actions 页，启用 workflow（fork 默认禁用），
   手动运行 `build-apk-ech`，或 push 一次触发。
4. 构建完成后在 workflow 运行页下载 artifact
   `flutter-v2ex-ech-arm64`，里面是 `app-release.apk`。
5. 装到 arm64 安卓手机（仅支持 arm64-v8a）。签名是 CI 现场生成的
   临时 keystore，与官方版本不同，**不能覆盖安装官方版**，需先卸载
   官方版本（或改包名共存，见下）。

## App 内行为

- 设置 → 常规设置 →「ECH 直连（免翻墙）」开关，默认开。
  开启时 v2ex.com / v2ex.co 两系流量（主站、cdn、头像、图片、
  WebView 登录页）经本地代理 ECH 直连；其余流量沿用系统代理/直连。
  关闭后恢复原行为（系统代理/直连），切换即时生效、无需重启。
- 「重新优选节点」：切换网络或连不上时手动重新竞速。
- 优选状态（赢家节点 + ECH 钥匙）每 30 秒落盘，冷启动回灌，
  不必每次重新竞速；没有定时重测、没有后台任务。
- 地址族默认自动（IPv6 可用时优先）。

## 已知限制

- 仅 Android arm64； iOS / 桌面未适配（原生库未编译、FFI 层直接
  返回不支持，App 退回直连）。
- Google 账号登录的域名不在直连覆盖内，国内大概率仍需代理；
  账号密码登录应可直连。
- 未经国内真机验证：ECH 对 www.v2ex.com 的接受情况、节点可用率
  以实测为准。连不上时先点「重新优选节点」，仍不行关掉开关走
  系统代理，并把设置页的代理状态截图反馈。
- WebView 的 ProxyController 是全局的：开启直连时应用内浏览器打开
  的外部站点也会经本地代理隧道（DoH 解析，不做 MITM），证书校验
  不受影响。
