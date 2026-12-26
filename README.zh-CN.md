<div align="center">

# VocalDesk

**免费、轻量、开源的多轨录歌、人声调音与歌词封面视频工作台。**  
告别 Adobe Audition 的繁琐上手门槛——打开即录，专为爱唱歌、翻唱、配音和独立音乐创作者打造。

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-macOS%20%7C%20Windows%20%7C%20Linux-informational.svg)](https://github.com/Undefeated-man/VocalDesk/releases)
[![Release](https://img.shields.io/github/v/release/Undefeated-man/VocalDesk)](https://github.com/Undefeated-man/VocalDesk/releases/latest)
[![Stars](https://img.shields.io/github/stars/Undefeated-man/VocalDesk?style=social)](https://github.com/Undefeated-man/VocalDesk/stargazers)

[English](README.md) · **简体中文**

</div>

---

## 为什么做 VocalDesk？

平时想唱首歌、录个翻唱，打开 Adobe Audition 或专业 DAW 往往要新建工程、配总线、找效果器，折腾十分钟兴致都没了。  
**VocalDesk** 把录歌最常用的 20% 核心功能打磨到极致：**完全免费、MIT 开源、无订阅、无水印、打开即录**，macOS 原生版体积仅约 **3.7 MB**，同时提供 **Windows** 与 **Linux** 桌面安装包。

### 核心亮点

- **打开即录，零门槛上手**：启动直接进入预建好的「伴奏 + 人声 1」工程。每轨支持 `R` 武装录音、`M` 静音、`S` 独奏、推子后置音量与声像调节；主界面**空格键智能记忆**上次操作（播放/暂停 或 录音/停止连录）。
- **顺手的多轨剪辑与自动融合**：拖入 WAV / MP3 / M4A / AIFF 伴奏即可开唱；支持在播放头精准切断（`⌘B` / `Ctrl+B`）、片段拖动与节拍吸附、**重叠自动等功率 Crossfade 平滑融合（零咔哒声）**、同轨片段合并（`⌘J`）以及完整撤销/重做。
- **进阶人声调音链 + 5 大一键预设**：
  - 内置 **原声干声 / 清澈人声 / KTV 模式 / 录音棚模式 / 浴室模式** 一键切换；
  - **干湿比、空间感、预延迟、明亮度**全部支持独立细调；
  - 附带**可拖拽可视化 4 段参数 EQ 曲线**、动态压缩器与纯净噪声门。
- **内置三行滚动歌词提词器（防忘词）**：
  - 支持直接粘贴纯文本歌词，**按每句字数自动估算滚词速度**，超长句每 5 字自动向右步进滚屏；
  - 支持直接导入 **QQ 音乐 `.lrc` 时间戳歌词**随播放头精准同步，随时可用键盘 **`←` / `→`** 手动翻页。
- **一键导出混音、分轨与字幕封面视频**：
  - 支持导出 **WAV（无损）**、**M4A（256 kbps AAC 分享版）** 以及 **对齐 0:00 的全部分轨文件（Stems）**；
  - 支持直接导出 **带封面与逐屏歌词字幕的 MP4 视频**（横屏 16:9 / 竖屏 9:16 / 方形 1:1），内置**旋转仿黑胶唱片 / 流光律动 / 自定义图片 / 自动静音替换音轨的自定义视频**背景，支持**行楷飞白 / 小赖手写 / 宋体 / 楷书**字幕字体，导出前可手动微调每一屏持续时间。
- **专业录歌防呆细节**：自动硬件延迟补偿 + 毫秒微调滑块、回环延迟校准、采样级节拍器与 1/2 小节预备拍倒计时、蓝牙耳机防切 HFP 音质暴跌保护，以及可设置的未保存临时缓存自动清理。

---

## 免费下载

前往 [**GitHub Releases**](https://github.com/Undefeated-man/VocalDesk/releases/latest) 直接下载对应系统安装包：

| 平台 | 安装包 | 说明 |
| :--- | :--- | :--- |
| **macOS（Apple Silicon，macOS 15+）** | `VocalDesk-*-macos-arm64.zip` | 纯原生 Swift + SwiftUI + AVAudioEngine（约 3.7 MB） |
| **Windows（x64）** | `VocalDesk-*-win-x64-setup.exe` / `.zip` | 跨平台桌面版（Electron + Web Audio） |
| **Linux（x86_64）** | `VocalDesk-*-linux-x86_64.AppImage` | 便携 AppImage，赋权即可直接运行 |

> **macOS 首次打开提示**：公开版采用临时签名。首次打开时如遇系统拦截，右键 `VocalDesk.app` 选择「打开」，或在「系统设置 → 隐私与安全性」点击「仍要打开」即可。

---

## 从源码构建

### macOS 原生版（Swift 6 / macOS 15+）

```bash
swift test
swift run VocalDeskAuditCLI
./scripts/build-app.sh --release
./scripts/verify-clean.sh dist/VocalDesk.app
```

### Windows / Linux 跨平台版（`desktop/`）

```bash
cd desktop
pnpm install
pnpm test
pnpm run build
# 打包安装包：
pnpm run pack:win    # Windows .exe 安装包与 .zip 便携版
pnpm run pack:linux  # Linux .AppImage
```

---

## 开源协议与支持

本项目基于 [MIT 协议](LICENSE) 完全**免费开源**，欢迎个人翻唱、学习交流与二次开发。  
如果 VocalDesk 帮你省去了折腾复杂录音软件的时间，**欢迎点右上角一颗 ⭐ Star 支持一下**，让更多喜欢唱歌的朋友搜到这个免费小工具！
