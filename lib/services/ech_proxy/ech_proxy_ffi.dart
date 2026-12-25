// ECH 直连代理的最小 FFI 绑定。
//
// 来源：移植自 CFluxDo（https://github.com/1molchuan/CFluxDo）
// lib/services/network/doh_proxy/doh_proxy_ffi.dart，仅保留启动 / 停止 /
// 端口 / 状态 / 内嵌 CA / 优选状态持久化所需部分，删去加速路由表、
// cfhub 上报、per-device CA 等 linux.do 专属功能。
// CFluxDo 以 GPL-3.0 发布，本文件及由此构建的成品同样受 GPL-3.0 约束。
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

typedef _StartWithConfigJsonNative = Int32 Function(Pointer<Utf8>);
typedef _StartWithConfigJsonDart = int Function(Pointer<Utf8>);
typedef _StopNative = Void Function();
typedef _StopDart = void Function();
typedef _IntNative = Int32 Function();
typedef _IntDart = int Function();
typedef _StringNative = Pointer<Utf8> Function();
typedef _StringDart = Pointer<Utf8> Function();
typedef _FreeStringNative = Void Function(Pointer<Utf8>);
typedef _FreeStringDart = void Function(Pointer<Utf8>);

/// Rust 核心（fluxdo_doh，V2EX 改造版）的 FFI 封装。
///
/// 核心在本机起一个 HTTP CONNECT 代理：对 v2ex.com / v2ex.co 两系域名
/// 做 MITM，向上游用 ECH 加密握手直连 Cloudflare 共享池里竞速选出的
/// 节点；其余域名走 DoH 解析 + 普通隧道。
class EchProxyFfi {
  EchProxyFfi._();
  static final EchProxyFfi instance = EchProxyFfi._();

  DynamicLibrary? _lib;
  bool _initialized = false;
  String? lastInitError;

  _StartWithConfigJsonDart? _startWithConfigJson;
  _StopDart? _stop;
  _IntDart? _isRunning;
  _IntDart? _getPort;
  _StringDart? _getEmbeddedCaPem;
  _StringDart? _takeAccelUpdate;
  _StringDart? _selectStatus;
  _IntDart? _selectRerace;
  _FreeStringDart? _freeString;

  bool get isInitialized => _initialized;

  bool initialize() {
    if (_initialized) return true;
    try {
      if (!Platform.isAndroid) {
        lastInitError = 'ECH 直连仅支持 Android（原生库只编了 arm64-v8a）';
        return false;
      }
      _lib = DynamicLibrary.open('libdoh_proxy.so');
      _startWithConfigJson =
          _lib!
              .lookup<NativeFunction<_StartWithConfigJsonNative>>(
                'doh_proxy_start_with_config_json',
              )
              .asFunction();
      _stop =
          _lib!
              .lookup<NativeFunction<_StopNative>>('doh_proxy_stop')
              .asFunction();
      _isRunning =
          _lib!
              .lookup<NativeFunction<_IntNative>>('doh_proxy_is_running')
              .asFunction();
      _getPort =
          _lib!
              .lookup<NativeFunction<_IntNative>>('doh_proxy_get_port')
              .asFunction();
      _freeString =
          _lib!
              .lookup<NativeFunction<_FreeStringNative>>(
                'doh_proxy_free_string',
              )
              .asFunction();
      // 以下为可选符号，旧版原生库可能没有
      _getEmbeddedCaPem = _lookupOptionalString(
        'doh_proxy_get_embedded_ca_pem',
      );
      _takeAccelUpdate = _lookupOptionalString(
        'doh_proxy_take_accel_update',
      );
      _selectStatus = _lookupOptionalString(
        'doh_proxy_select_status',
      );
      _selectRerace = _lookupOptionalInt(
        'doh_proxy_select_rerace',
      );
      _initialized = true;
      return true;
    } catch (e) {
      lastInitError = '加载 libdoh_proxy.so 失败: $e';
      debugPrint('[ECH FFI] $lastInitError');
      return false;
    }
  }

  // 不用泛型 helper：NativeFunction<N> 在 N 为类型参数时无法证明是
  // NativeType 的合法子类型，Dart 编译器会报错。用具体签名各写一个。
  _StringDart? _lookupOptionalString(String name) {
    try {
      return _lib!.lookup<NativeFunction<_StringNative>>(name).asFunction();
    } catch (_) {
      return null;
    }
  }

  _IntDart? _lookupOptionalInt(String name) {
    try {
      return _lib!.lookup<NativeFunction<_IntNative>>(name).asFunction();
    } catch (_) {
      return null;
    }
  }

  /// 启动代理，成功返回监听端口，失败返回 -1。
  ///
  /// 配置要点（与 CFluxDo 的差异见 fluxdo_doh/CHANGES-V2EX.md）：
  /// - select_mode=local_atlas：本地竞速优选（候选来自公共 DoH 查大厂
  ///   Cloudflare 域名 + CF 网段抽样），并传 atlas_routes_url 借用
  ///   CFluxDo 作者的公共 atlas 服务（无令牌、通用 CF 节点池、附带
  ///   ECH 钥匙）做预筛候选，排在本地 vendor 候选之前竞速；探测仍
  ///   校验内层 SNI=www.v2ex.com，atlas 候选对 V2EX 机制可用
  ///   （2026-12-25 第二轮修复：纯本地随机候选大半国内不通，
  ///   4s 竞速预算易整轮判负）；
  /// - 主 DoH 用腾讯 doh.pub（doh_server 与 doh_server_ech 同地址，
  ///   双 bootstrap 字段都传腾讯节点 IP）：阿里 dns.alidns.com 对
  ///   www.v2ex.com 的 HTTPS 记录实测间歇污染（无 ech、异站 hint），
  ///   无 ech 应答还写 60s 负缓存，钥匙池被饿死后竞速直接判
  ///   "no ech key"、候选根本不探（2026-12-25 双审计实测）；
  ///   腾讯 doh.pub wire 实测稳定返回带 ech 的正确记录；
  /// - 不传 doh_routes_url / report_url：不用加速查表、不上报 cfhub；
  /// - mitm_hosts 只含 v2ex.com / v2ex.co，其余域名走隧道；
  /// - gateway_mode=true：必须开。Rust 侧 Selector::new 在非网关模式
  ///   直接返回 None（select.rs），不开就永远不竞速、没有赢家节点，
  ///   直连请求只能拿 DoH 明文解析结果 + 明文 SNI 硬连，国内必挂
  ///   （2026-12-24 真机实测：代理在跑但一直转圈，开 VPN 才通）。
  ///   网关模式下 CONNECT 仍走 MITM（proxy.rs handle_gateway_connection），
  ///   Dio / WebView 的代理用法不变，无需改请求层 URL。
  int start({
    String? selectStateJson,
    bool preferIpv6 = false,
    bool ipv6Auto = true,
    String? fingerprintCachePath,
  }) {
    if (!_initialized && !initialize()) return -1;
    final configJson = jsonEncode({
      'bind_addr': '127.0.0.1',
      'bind_port': 0,
      'enable_doh': true,
      // 主 DoH：腾讯 doh.pub。普通解析与 ECH 钥匙查询同走一家，
      // bootstrap 传腾讯节点 IP，免系统 DNS 解析 doh.pub 本身；
      // 阿里只留作 public_doh 种子（其 www.v2ex.com HTTPS 记录
      // 实测间歇污染，见上方配置要点），Rust 侧另有内置公共 DoH 池
      // （IP 字面量端点）竞速解析大厂域名、取 ECH 钥匙
      'doh_server': 'https://doh.pub/dns-query',
      'doh_server_ech': 'https://doh.pub/dns-query',
      'doh_bootstrap_ips': ['1.12.12.12', '120.53.53.53'],
      'doh_ech_bootstrap_ips': ['1.12.12.12', '120.53.53.53'],
      'prefer_ipv6': preferIpv6,
      'ipv6_auto': ipv6Auto,
      'timeout_secs': 30,
      'gateway_mode': true,
      'mitm_connect': true,
      'h2_mitm': true,
      'mitm_hosts': ['v2ex.com', 'v2ex.co'],
      'select_mode': 'local_atlas',
      if (selectStateJson != null && selectStateJson.isNotEmpty)
        'select_state_json': selectStateJson,
      'share_measurements': false,
      // atlas：CFluxDo 作者的公共 atlas 服务（无令牌），借用其预筛
      // 的通用 Cloudflare 节点池 + 附带 ECH 钥匙；extra_covered_hosts
      // 登记 atlas 主机本身，使拉表请求也走赢家节点 + ECH
      'atlas_routes_url': 'https://atlas.1molchuan.top/v1/routes',
      'extra_covered_hosts': ['atlas.1molchuan.top'],
      'public_doh': [
        {
          'url': 'https://doh.pub/dns-query',
          'bootstrap_ips': ['1.12.12.12', '120.53.53.53'],
        },
        {
          'url': 'https://dns.alidns.com/dns-query',
          'bootstrap_ips': [
            '223.5.5.5',
            '223.6.6.6',
            '2400:3200::1',
            '2400:3200:baba::1',
          ],
        },
      ],
      'preconnect_hosts': ['edge.v2ex.com', 'www.v2ex.com'],
      // browser_tls：上游握手按 WebView 的 ClientHello 复刻
      // （BoringSSL）。需原生库编译时开启 browser-tls 特性才生效，
      // CI 已改 --features ech,browser-tls；若构建回退 ech-only，
      // Rust 侧 cfg 掉此项、传了也无害。webview_user_agent 不传，
      // 用内置模板
      'browser_tls': true,
      if (fingerprintCachePath != null && fingerprintCachePath.isNotEmpty)
        'fingerprint_cache_path': fingerprintCachePath,
    });
    final configPtr = configJson.toNativeUtf8();
    try {
      return _startWithConfigJson!(configPtr);
    } finally {
      calloc.free(configPtr);
    }
  }

  void stop() {
    if (!_initialized) return;
    _stop?.call();
  }

  bool get isRunning => _initialized && (_isRunning?.call() ?? 0) != 0;

  int get port => _initialized ? (_getPort?.call() ?? 0) : 0;

  /// 代理 MITM 用的内嵌 CA 证书 PEM，Dio 侧据此信任代理签发的叶子证书。
  String? getEmbeddedCaPem() => _callString(_getEmbeddedCaPem);

  /// 取走 Rust 侧待持久化的优选状态 JSON（赢家节点 + ECH 钥匙），
  /// 下次启动经 select_state_json 回灌，冷启动不必重新竞速。
  /// 返回的 JSON 中只取 select_state 字段，其余（路由表 / 节点列表 /
  /// 上报拒绝标记）是 linux.do 加速体系的产物，V2EX 版不使用。
  String? takeSelectStateJson() {
    final raw = _callString(_takeAccelUpdate);
    if (raw == null || raw.isEmpty) return null;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final state = map['select_state'];
      if (state is String && state.isNotEmpty) return state;
      if (state is Map) return jsonEncode(state);
    } catch (e) {
      debugPrint('[ECH FFI] 解析 accel update 失败: $e');
    }
    return null;
  }

  /// 优选状态 JSON（是否有赢家、当前节点等），供设置页展示/诊断。
  String? selectStatusJson() => _callString(_selectStatus);

  /// 手动触发重新优选（切换网络后或连不上时）。
  bool rerace() => _initialized && (_selectRerace?.call() ?? 0) != 0;

  String? _callString(_StringDart? fn) {
    if (!_initialized || fn == null) return null;
    final ptr = fn();
    if (ptr == nullptr) return null;
    try {
      return ptr.toDartString();
    } finally {
      _freeString?.call(ptr);
    }
  }
}
