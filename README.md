# Compile FFmpeg With OpenSSL On Android

参考 [davinctor/CompileFFmpegWithOpenSSL](https://github.com/davinctor/CompileFFmpegWithOpenSSL)，
并结合 [Javernaut/ffmpeg-android-maker](https://github.com/Javernaut/ffmpeg-android-maker)、
Android NDK 官方文档及 OpenSSL `NOTES-ANDROID.md` 对编译脚本做了重构。

默认版本：FFmpeg 8.0、OpenSSL 3.5.3；支持 `arm64-v8a`、`x86_64`（可传 `all` 一次编译全部）。

## 环境要求

- Linux 或 macOS（脚本自动识别 NDK 的 `linux-x86_64` / `darwin-x86_64` / `darwin-aarch64` 工具链）
- Android NDK r27+（推荐 r28c；64 位 ABI 需 API >= 21）
- 基础工具：`curl`、`tar`、`make`、`perl`、`patch`、`pkg-config`；x86_64 完整汇编优化建议安装 `nasm`

## 使用

```bash
export NDK=/path/to/android-ndk          # 也可设 ANDROID_NDK_HOME / ANDROID_NDK_ROOT

./build_openssl.sh all                   # 先编 OpenSSL
./build_ffmpeg.sh all                    # 再编 FFmpeg
```

只编单个 ABI：

```bash
./build_openssl.sh arm64-v8a && ./build_ffmpeg.sh arm64-v8a
```

可选环境变量（均可覆盖默认值）：

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `NDK` / `ANDROID_NDK_HOME` | 自动探测 Android Studio SDK 中的最新版 NDK，否则 `~/Program/android-ndk-r28c` | NDK 根目录 |
| `ANDROID_API` | `22` | 最低 Android API 级别 |
| `JOBS` | CPU 核心数 | `make -j` 并行数 |
| `VERBOSE` | `0` | 设为 `1` 输出完整编译命令 |
| `OPENSSL_VERSION` | `3.5.3` | OpenSSL 版本 |
| `FFMPEG_VERSION` | `8.0` | FFmpeg 版本 |
| `ADDITIONAL_CONFIGURE_FLAGS` | 空 | 追加给 FFmpeg `configure` 的参数 |

## 输出目录

```
libs/openssl/{lib,include}/<ABI>/         # libcrypto.so、libssl.so、头文件及 pkgconfig
libs/ffmpeg/lib/<ABI>/*.so                # FFmpeg 标准扁平目录
libs/ffmpeg/lib/<组件>/<ABI>/*.so         # 兼容旧脚本的按组件分目录
libs/ffmpeg/include/<ABI>/                # 头文件
src/                                      # 下载的源码压缩包与解压后的源码
build/                                    # 各 ABI 独立的 out-of-tree 构建目录
```

## 主要优化点

- **跨平台工具链自动探测**：不再写死 `linux-x86_64` 和个人 NDK 路径，支持 macOS / Linux / Apple Silicon。
- **源码外构建（out-of-tree）**：每个 ABI 独立构建目录，无 `make clean` 互相破坏，可安全重复执行。
- **下载与解压解耦**：`curl -fL --retry` + 临时文件 + 解压标记，避免半截压缩包或重复打补丁。
- **Android 兼容的 `.so` 命名**：OpenSSL 用 `SHLIB_VERSION_NUMBER=` 去掉 `.3` 版本号；FFmpeg 通过幂等补丁把 `libavcodec.so.61` 改为 `libavcodec-61.so`。
- **正确的编译/链接参数**：去掉错误的 `-Wl, `、错放在 LDFLAGS 的 `-D` 宏、`-nostdlib` 和 `--disable-pthreads`；启用 pthreads、zlib、16KB 页对齐（适配 Android 15+），用 `--disable-vulkan` 替代 `-DVK_ENABLE_BETA_EXTENSIONS=0`。
- **可靠的功能检测**：为 OpenSSL 生成 `pkgconfig` 并通过 `PKG_CONFIG_LIBDIR` 隔离系统库，避免误链宿主机依赖。
