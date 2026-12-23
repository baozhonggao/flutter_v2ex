# jniLibs

ECH 直连原生库 `libdoh_proxy.so`（Rust 核心 fluxdo_doh 编译产物）放这里：

```
jniLibs/arm64-v8a/libdoh_proxy.so
```

仓库里不提交 .so 二进制：GitHub Actions 构建时由 cargo-ndk 现场编译
（见 .github/workflows/build-apk.yml），本地构建需先按 workflow 里的
命令手动编译并拷贝到上述路径。只支持 arm64-v8a。
