// ECH 直连服务：启停 Rust 本地代理，并把 Dio / 图片 / WebView 流量导进去。
//
// 方法来源：CFluxDo（GPL-3.0）的本地优选 + ECH 直连，见
// fluxdo_doh/CHANGES-V2EX.md。本文件为 flutter_v2ex 新写的胶水层，
// 随成品一同受 GPL-3.0 约束。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter_v2ex/utils/storage.dart';
import 'package:system_proxy/system_proxy.dart';

import 'ech_proxy_ffi.dart';

/// 是否 v2ex 两系域名（主站、cdn、头像 i.v2ex.co 等）。
bool isV2exHost(String host) {
  final h = host.trim().toLowerCase();
  return h == 'v2ex.com' ||
      h.endsWith('.v2ex.com') ||
      h == 'v2ex.co' ||
      h.endsWith('.v2ex.co');
}

class EchProxyService {
  EchProxyService._();
  static final EchProxyService instance = EchProxyService._();

  final EchProxyFfi _ffi = EchProxyFfi.instance;
  Timer? _persistTimer;
  String? _systemProxy; // "host:port"，非 v2ex 流量沿用原系统代理行为
  bool _webViewProxySet = false;

  bool get enabled => GStorage().getEchDirect();
  bool get isRunning => _ffi.isRunning;
  int get port => _ffi.port;
  String? get lastError => _ffi.lastInitError;

  /// App 启动时调用（GetStorage 初始化之后）。失败不抛错：
  /// 代理起不来就退回直连，App 照常打开（国内大概率打不开 V2EX，
  /// 但设置里能看到状态、可以关掉开关走系统代理/VPN）。
  Future<void> init() async {
    try {
      final proxy = await SystemProxy.getProxySettings();
      if (proxy != null && proxy['host'] != null && proxy['port'] != null) {
        _systemProxy = '${proxy['host']}:${proxy['port']}';
      }
    } catch (_) {
      // 读不到系统代理就当没有
    }
    // 无论开关如何都装 HttpOverrides：findProxy 按当前状态动态判断，
    // 开关切换后新连接立即生效，不必重启 App
    HttpOverrides.global = _EchHttpOverrides(this);
    if (enabled) {
      await start();
    }
  }

  Future<bool> start() async {
    if (_ffi.isRunning) return true;
    // browser-tls 指纹模板落盘位置（应用支持目录下，卸载即清，
    // 与 CFluxDo 一致）；拿不到就传 null，Rust 侧用内存模板
    String? fingerprintCachePath;
    try {
      final dir = await getApplicationSupportDirectory();
      fingerprintCachePath = '${dir.path}/net/fingerprint_template.json';
    } catch (_) {
      fingerprintCachePath = null;
    }
    final port = _ffi.start(
      selectStateJson: GStorage().getEchSelectState(),
      fingerprintCachePath: fingerprintCachePath,
    );
    if (port <= 0) {
      debugPrint('[ECH] 代理启动失败: ${_ffi.lastInitError}');
      return false;
    }
    debugPrint('[ECH] 本地代理已启动 127.0.0.1:$port');
    await _applyWebViewProxy(port);
    // 定期把优选状态（赢家 + ECH 钥匙）落盘，冷启动回灌免重新竞速
    _persistTimer?.cancel();
    _persistTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      _persistSelectState();
    });
    return true;
  }

  Future<void> stop() async {
    _persistTimer?.cancel();
    _persistSelectState();
    await _clearWebViewProxy();
    _ffi.stop();
  }

  Future<void> setEnabled(bool value) async {
    GStorage().setEchDirect(value);
    if (value) {
      await start();
    } else {
      await stop();
    }
  }

  /// 手动重新优选（设置页「重新优选节点」）。
  bool rerace() => _ffi.rerace();

  /// 优选状态摘要，供设置页展示。解析失败返回 null。
  Map<String, dynamic>? selectStatus() {
    final raw = _ffi.selectStatusJson();
    if (raw == null) return null;
    try {
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// 诊断摘要（多行文本），供设置页展示、用户截图反馈。
  /// 数据来自 Rust doh_proxy_select_status：阶段、赢家、最近竞速时间、
  /// 失败原因、ECH 钥匙数、地址族、公共 DoH 候选统计。
  String diagnosticSummary() {
    if (!isRunning) return '代理未运行${lastError != null ? '：$lastError' : ''}';
    final s = selectStatus();
    if (s == null) return '代理运行中，但读不到优选状态（原生库可能不支持）';
    if (s['ok'] != true) {
      return '优选器未启动：${s['error'] ?? '未知'}（竞速不会发生，直连必挂）';
    }
    const phaseNames = {
      'idle': '空闲',
      'verifying': '校验赢家中',
      'racing': '竞速中',
      'ready': '就绪（已有赢家）',
      'failed': '失败（无赢家）',
    };
    final lines = <String>[];
    final phase = '${s['phase'] ?? '?'}';
    lines.add('阶段：${phaseNames[phase] ?? phase}${s['busy'] == true ? '（忙碌中）' : ''}');
    final winner = s['winner'];
    if (winner is Map) {
      final ip = '${winner['ip'] ?? '?'}';
      final family = ip.contains(':') ? 'IPv6' : 'IPv4';
      lines.add(
          '赢家节点：$ip（$family，${winner['latency_ms'] ?? '?'}ms，来源 ${winner['source'] ?? '?'}）');
    } else {
      lines.add('赢家节点：无');
    }
    final lastRace = s['last_race_at'];
    if (lastRace is num && lastRace > 0) {
      final dt = DateTime.fromMillisecondsSinceEpoch(lastRace.toInt() * 1000);
      lines.add('最近竞速：${dt.hour.toString().padLeft(2, '0')}:'
          '${dt.minute.toString().padLeft(2, '0')}:'
          '${dt.second.toString().padLeft(2, '0')}');
    } else {
      lines.add('最近竞速：从未');
    }
    if (s['last_error'] != null) lines.add('最近错误：${s['last_error']}');
    lines.add('连续失败：${s['fail_streak'] ?? 0} 次 · '
        'ECH 钥匙：${s['ech_key_count'] ?? s['keys'] ?? 0} 把');
    // 上一轮竞速细分：候选 0 / 钥匙 0 是收集层问题，
    // 候选多但通过 0 看失败细分（超时 / TCP / ECH 被拒等）
    if (s['last_race_candidates'] != null) {
      lines.add('上轮竞速：候选 ${s['last_race_candidates']} · '
          '已探 ${s['last_race_probed'] ?? 0} · '
          '通过 ${s['last_race_passed'] ?? 0}');
    }
    if (s['last_race_failure'] != null) {
      lines.add('失败细分：${s['last_race_failure']}');
    }
    final fam = s['family'];
    if (fam is Map) {
      lines.add('地址族：偏好 ${fam['pref'] ?? '?'}，本机 '
          'v4=${fam['local_v4']} v6=${fam['local_v6']}，亲和 ${fam['affinity'] ?? '未定'}');
    }
    final doh = s['public_doh'];
    if (doh is List && doh.isNotEmpty) {
      var accepted = 0, rejected = 0, negative = 0;
      for (final e in doh) {
        if (e is Map) {
          accepted += (e['accepted'] as num?)?.toInt() ?? 0;
          rejected += (e['rejected'] as num?)?.toInt() ?? 0;
          negative += (e['negative'] as num?)?.toInt() ?? 0;
        }
      }
      lines.add('公共DoH候选：采用 $accepted · 投毒拦截 $rejected · 无记录 $negative');
    }
    return lines.join('\n');
  }

  void _persistSelectState() {
    final state = _ffi.takeSelectStateJson();
    if (state != null && state.isNotEmpty) {
      GStorage().setEchSelectState(state);
    }
  }

  Future<void> _applyWebViewProxy(int port) async {
    if (!Platform.isAndroid) return;
    try {
      await ProxyController.instance().setProxyOverride(
        settings: ProxySettings(
          proxyRules: [ProxyRule(url: 'http://127.0.0.1:$port')],
        ),
      );
      _webViewProxySet = true;
      debugPrint('[ECH] WebView 代理已设置 -> 127.0.0.1:$port');
    } catch (e) {
      debugPrint('[ECH] WebView 代理设置失败: $e');
    }
  }

  Future<void> _clearWebViewProxy() async {
    if (!Platform.isAndroid || !_webViewProxySet) return;
    try {
      await ProxyController.instance().clearProxyOverride();
      _webViewProxySet = false;
    } catch (e) {
      debugPrint('[ECH] WebView 代理清除失败: $e');
    }
  }

  /// WebView 证书挑战处理：代理运行中且主机是 v2ex 两系域名时，
  /// 放行代理 MITM 签发的叶子证书；其余情况不干预（返回 null 走默认）。
  /// 注意 ProxyController 是全局的，WebView 里打开的外部站点也会经
  /// 本地代理隧道（DoH 解析 + 明文 SNI），但证书不做 MITM 放行。
  Future<ServerTrustAuthResponse?> handleServerTrustAuthRequest(
    URLAuthenticationChallenge challenge,
  ) async {
    if (isRunning && isV2exHost(challenge.protectionSpace.host)) {
      return ServerTrustAuthResponse(
        action: ServerTrustAuthResponseAction.PROCEED,
      );
    }
    return null;
  }

  String findProxy(Uri uri) {
    if (isRunning && isV2exHost(uri.host)) {
      return 'PROXY 127.0.0.1:$port';
    }
    if (_systemProxy != null) {
      return 'PROXY $_systemProxy';
    }
    return 'DIRECT';
  }

  /// 信任代理内嵌 CA 的 SecurityContext（Dio / 图片走 HttpClient 时用）。
  /// 拿不到 CA 时返回 null，退回系统信任库——此时 MITM 叶子证书会被拒，
  /// 表现为 v2ex 请求 TLS 失败，设置页状态里能看到代理在跑但请求不通。
  SecurityContext? buildSecurityContext() {
    if (!isRunning) return null;
    final pem = _ffi.getEmbeddedCaPem();
    if (pem == null || pem.isEmpty) return null;
    try {
      final context = SecurityContext(withTrustedRoots: true);
      context.setTrustedCertificatesBytes(utf8.encode(pem));
      return context;
    } catch (e) {
      debugPrint('[ECH] 导入代理 CA 失败: $e');
      return null;
    }
  }
}

class _EchHttpOverrides extends HttpOverrides {
  _EchHttpOverrides(this._service);
  final EchProxyService _service;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    // 调用方显式传了 context 时尊重调用方；否则在代理运行时
    // 用信任代理 CA 的 context（同时保留系统根证书，非 v2ex 流量不受影响）
    final client = super.createHttpClient(
      context ?? _service.buildSecurityContext(),
    );
    client.findProxy = _service.findProxy;
    return client;
  }
}
