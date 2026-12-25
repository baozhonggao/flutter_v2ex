// Dio 网关道适配器：ECH 代理运行时，把 v2ex 两系域名的 https 请求
// 改写成明文 http 送到 127.0.0.1 本地网关（Host 头带原域名），TLS 与
// ECH 在 Rust 网关侧完成。方法照 CFluxDo 的 _GatewayAdapterWrapper
// （platform_adapter.dart）：改写只在 fetch() 期间生效，结束后恢复原始
// URL，cookie 拦截器始终按原域名存取。
//
// 为什么不用 CONNECT+MITM 道（findProxy 那条）：CFluxDo 的 Dart 请求
// 走网关道，Rust 侧 fetch_shape 会把请求头照 WebView 的 fetch 整形
// （头顺序、accept-encoding、client hints），与 browser-tls 的 TLS
// 指纹配套；MITM 道不做整形，TLS 指纹是浏览器、请求头却是 dart:io
// 默认样子，登录这类敏感 POST 更容易被 Cloudflare 判异常。
// 图片与 WebView 仍走 findProxy 的 MITM 道，不受影响。
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_v2ex/services/ech_proxy/ech_proxy_service.dart';

class GatewayAdapter implements HttpClientAdapter {
  GatewayAdapter()
      : _inner = IOHttpClientAdapter(
          createHttpClient: () {
            final client = HttpClient();
            client.findProxy = (uri) {
              // 改写后的回环请求必须直连，绝不能再进代理
              if (uri.host == '127.0.0.1' || uri.host == 'localhost') {
                return 'DIRECT';
              }
              return EchProxyService.instance.findProxy(uri);
            };
            return client;
          },
        );

  final HttpClientAdapter _inner;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final service = EchProxyService.instance;
    final uri = options.uri;
    if (!service.isRunning ||
        uri.scheme != 'https' ||
        !isV2exHost(uri.host)) {
      return _inner.fetch(options, requestStream, cancelFuture);
    }

    final savedBaseUrl = options.baseUrl;
    final savedPath = options.path;
    final savedHost = options.headers['Host'];
    options.headers['Host'] = uri.host;
    options.baseUrl = '';
    options.path = Uri(
      scheme: 'http',
      host: '127.0.0.1',
      port: service.port,
      path: uri.path,
      query: uri.query.isEmpty ? null : uri.query,
    ).toString();
    try {
      return await _inner.fetch(options, requestStream, cancelFuture);
    } finally {
      options.baseUrl = savedBaseUrl;
      options.path = savedPath;
      if (savedHost != null) {
        options.headers['Host'] = savedHost;
      } else {
        options.headers.remove('Host');
      }
    }
  }

  @override
  void close({bool force = false}) => _inner.close(force: force);
}
