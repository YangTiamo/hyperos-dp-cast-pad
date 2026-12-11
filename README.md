# DP 投屏助手 & HyperOS 平板桌面 (`dp_cast_helper`)

[![Version](https://img.shields.io/badge/version-v1.4.3-blue.svg)](https://github.com/YangTiamo/hyperos-dp-cast-pad/releases/latest)
[![Platform](https://img.shields.io/badge/Android-HyperOS%204.0%20%7C%20SukiSU%20%2F%20KernelSU%20%2F%20Magisk-green.svg)](#适用环境)
[![License](https://img.shields.io/badge/license-MIT-orange.svg)](LICENSE)

专为支持 **USB-C DisplayPort Alt Mode** 有线投屏的小米手机（实测 **小米 15 Pro · HyperOS 4.0** + **iPad 4 4:3 改装 eDP 屏 `2048×1536`**）打造的 SukiSU / KernelSU / Magisk 模块。

一根 Type-C 线插入外接屏，即可自动切换为 **HyperOS 4.0 原生平板桌面（零卡米）**、**4:3 超采样无黑边满屏显示**、**默认横屏锁定 + 强制应用横屏**、**手机/平板统一布局实时同步**、**OLED 物理息屏触控投屏**与**触摸常驻小白点**；拔掉投屏线后，所有设置与手机桌面自动无痕还原。

---

## 实机效果截屏

以下两张截屏均直接采集自实机（小米 15 Pro · HyperOS 4.0 · 连接 iPad 4 `2048×1536` 改装屏运行 `v1.4.2`）：

| 1. HyperOS 4.0 原生平板桌面（4:3 超采样满屏无黑边） | 2. SukiSU 内置 WebUI 实时控制面板 |
| :---: | :---: |
| ![HyperOS 4.0 原生平板桌面](docs/images/pad_desktop.jpg) | ![SukiSU WebUI 控制面板](docs/images/webui_panel.png) |
| **原生悬浮 Dock + 6×4 网格 + 单页分类文件夹**<br>`2400×3200 @ 440dpi` 超采样映射至 `2048×1536`，零黑边且图标比例精致 | **外接屏状态实时监控 + 一键操作面板**<br>实时查看外接屏 ID/分辨率/旋转角度、息屏切换、平板模式与全部参数热更新 |

---

## 核心功能说明

### 1. HyperOS 4.0 原生平板桌面（零卡米动态切换）
- **三种触发模式**：
  - `仅投屏时开启 (cast)`（默认）：插入 DP 投屏线自动切入原生平板桌面，拔线自动恢复原版手机桌面。
  - `手动常驻平板桌面 (always)`：未投屏时也可常驻平板桌面，重启后保持。
  - `关闭 (off)`：始终保持原生手机桌面。
- **零卡米安全机制**：不写入全局 `system.prop`，仅在重启 `com.miui.home` 的 ~2 秒窗口期内通过 `resetprop -n ro.build.characteristics tablet` 临时注入属性，桌面拉起后立即还原为原生值（如 `nosdcard`），重启手机绝不卡开机。

### 2. 平板桌面自动同步手机排列（切回手机绝不改动桌面 · `dp_layout_sync`）
- 内置静态编译的 ARM64 C 程序 `bin/dp_layout_sync`（嵌入 SQLite 3），进入平板模式（`6×4`）时自动将手机桌面（如 `5×9`）的以下内容单向同步到平板桌面：
  - 全部文件夹（含 2×2 大文件夹）及文件夹内所有应用与排列顺序
  - 底部 Dock / Hotseat 固定图标
  - 桌面散落应用与快捷方式（按阅读顺序自动流式排布，零重叠、保留各自桌面小部件）
- **切回手机零改动保护**：退出平板模式或拔掉投屏线时，**绝不对手机桌面做任何修改**——优先还原手机原生分辨率（`1440×3200`）、原生 DPI 与旋转设置并等待显示生效后，再原封不动换回手机原版桌面备份，避免手机桌面在 4:3 分辨率下重启导致图标异常放大或网格降格。

### 3. 平板默认横屏锁定 + 强制应用横屏 + 4:3 超采样缩放
- **横屏锁定 & 强制应用横屏**：进入平板模式自动关闭自动旋转并锁定横屏（支持 `90°` / `270°` 切换），结合 `wm fixed-to-user-rotation`、`force_resizable_activities=1` 与 `wm set-multi-window-config`，让不支持横屏的竖屏 App 也能直接满屏横屏打开，退出平板模式后全部还原。
- **真正有效的平板整体缩放（破解 HyperOS 平板桌面锁死缩放限制）**：
  - HyperOS 4.0 平板桌面锁死了 `icon_size_scale=1.0`，且桌面会按硬件初始密度抵消单纯的 `wm density` 改动。
  - 本模块通过联动调整 **4:3 超采样虚拟画布分辨率** 与 **应用 DPI**，提供 4 档缩放预设：
    - `large`：`1920×2560 @ 400dpi`（大图标）
    - `medium`（默认推荐）：`2400×3200 @ 440dpi`（标准平板比例，相对 `1536×2048` 图标缩小 ~36%、文件夹与悬浮 Dock 缩小 ~30%，在 `2048×1536` 屏幕上超采样更锐利）
    - `small`：`2700×3600 @ 460dpi`（小巧精致）
    - `xs`：`3000×4000 @ 480dpi`（极小桌面级视野）
  - 支持在 WebUI 单独微调 `PAD_DPI` 控制第三方应用内的文字与界面密度。

### 4. DP 投屏自动横竖屏同步 & 4:3 去黑边
- **超低功耗守护**：未插线空闲时每 `1.5s` 仅读取十余字节 sysfs 状态（近 0% CPU 占用）；接入 DP 后每 `0.4s` 自动跟随手机旋转角度同步外接屏方向（`wm user-rotation -d <ext_id>`）。
- **三种分辨率策略**：`landscape`（仅横屏切 4:3 去黑边）、`always`（投屏全程 4:3 满屏且旋转不重载应用）、`off`（不改分辨率，仅同步方向）。
- **防自动锁屏黑屏**：投屏期间自动延长系统锁屏超时（默认开启），拔线自动还原原有锁屏时长。

### 5. 手机 OLED 物理息屏投屏 & 双模式盲操 (`dp_trackpad`)
- **纯黑 OLED 息屏**：直接将手机内屏背光节点归零（OLED 物理不发光，省电防烧屏），同时保持外接屏常亮与手机触控板正常响应；内置守护循环防止系统或视频播放器重置背光，并支持**按电源键唤醒自动退出息屏**防止卡黑屏。
- **物理快捷键**：投屏期间随时同时按下 **`音量上 + 音量下`**（事件驱动 `getevent`，空闲 0% CPU）一键切换手机息屏 / 亮屏；也可通过 WebUI 按钮或 SukiSU 模块「操作」按钮切换。
- **两种息屏触控模式**：
  - **原生直触模式 (`direct`，默认)**：黑屏状态下直接触摸屏幕操作，配合触摸白点精准盲操。
  - **触控板鼠标模式 (`trackpad`，可选)**：内置静态编译的 `bin/dp_trackpad`（Linux `EVIOCGRAB` + `uinput` 虚拟鼠标引擎）：
    - 单指滑动：仅移动光标，零误触
    - 单指轻点（`<300ms`）：鼠标左键点击
    - 单指原地长按（`≥420ms`）：按住左键拖拽 / 长按（松手释放）
    - 双指滑动：垂直 / 水平滚轮滚动
    - 双指轻点：右键（Android 返回键）
    - 内置 `250ms` Watchdog，退出息屏或拔线时内核自动释放触摸屏独占锁。

### 6. 投屏期间触摸始终显示小白点
- 接入 DP 投屏后自动备份原有 `show_touches` 状态并开启系统触摸小白点（`SHOW_TOUCHES_IN_BLACK=1`），无论手机亮屏还是息屏直触均实时显示触摸点位置（仅在息屏 `trackpad` 光标模式下临时隐藏白点，退出息屏自动恢复）。
- 断开投屏或关闭开关后立即还原系统原始状态。

---

## 适用环境

| 项目 | 实测环境 | 兼容性说明 |
| :--- | :--- | :--- |
| **手机型号** | 小米 15 Pro (`haotian`) | 理论兼容支持 USB-C DP Alt Mode 的高通平台小米 / HyperOS 机型 |
| **系统版本** | HyperOS 4.0 (Android 17 / API 37) | 平板桌面功能面向 HyperOS 系统桌面 (`com.miui.home`)；纯投屏与息屏功能通用性更高 |
| **Root 框架** | SukiSU Ultra (`ksud`) | 兼容 KernelSU / SukiSU（原生支持 WebUI & Action 按钮）及 Magisk |
| **外接屏** | iPad 4 改装 eDP 屏 (`LP097QX1-SPA1`, `2048×1536`, 4:3) | 其他比例外接屏（如 16:10 / 16:9）可在 `config.prop` 自定义 `CAST_RES` 与旋转角度 |

---

## 安装与使用

### 1. 下载与刷入
1. 前往本仓库 **[Releases 页面](https://github.com/YangTiamo/hyperos-dp-cast-pad/releases/latest)** 下载最新版模块包 `dp_cast_helper_v1.4.3.zip`。
2. 打开 **SukiSU Ultra / KernelSU / Magisk** -> **模块** -> **从本地安装** -> 选择下载的 zip 包刷入。
3. 重启手机生效。

> **无损升级**：覆盖刷入新版本时，`customize.sh` 会自动保留 `/data/adb/dp_cast_helper/config.prop` 中的所有个性化配置，仅自动补齐新版本新增配置项。

### 2. 日常控制方式
- **WebUI 可视化面板（推荐）**：在 SukiSU / KernelSU 模块列表中点击本模块的 **「打开 WebUI」**，可实时查看状态、切换平板模式/缩放档位/触控模式/旋转角度，并在线查看守护进程日志。
- **硬件快捷键**：投屏连接状态下，同时按下 **`音量上 + 音量下`** 即可随时切换手机 OLED 物理息屏 / 亮屏。
- **模块「操作」按钮**：在 SukiSU / KernelSU 模块页点击 **「操作」**，一键切换息屏状态并在终端输出完整状态快照。
- **ADB / Root 命令行**：
  ```sh
  # 查看完整 JSON 状态
  su -c 'sh /data/adb/modules/dp_cast_helper/scripts/ctl.sh status_json'

  # 手动切换平板桌面 / 还原手机桌面
  su -c 'sh /data/adb/modules/dp_cast_helper/scripts/ctl.sh pad_on'
  su -c 'sh /data/adb/modules/dp_cast_helper/scripts/ctl.sh pad_off'

  # 切换手机息屏投屏
  su -c 'sh /data/adb/modules/dp_cast_helper/scripts/ctl.sh toggle_black'

  # 一键还原所有设置
  su -c 'sh /data/adb/modules/dp_cast_helper/scripts/ctl.sh restore_all'
  ```

### 3. 彻底卸载
在 Root 管理器中卸载本模块并重启，`uninstall.sh` 会自动停止守护进程、还原分辨率/DPI/旋转/触摸白点/手机桌面，并清理 `/data/adb/dp_cast_helper`。

---

## 配置参数参考

配置文件持久化保存在 `/data/adb/dp_cast_helper/config.prop`（完整注释见 [config.prop](config.prop)），修改后可在 WebUI 点击刷新或执行 `ctl.sh apply_now` 热重载：

| 配置项 | 默认值 | 说明 |
| :--- | :---: | :--- |
| `ENABLED` | `1` | 总开关（`1` 启用 / `0` 停用并自动还原） |
| `PAD_LAUNCHER_MODE` | `cast` | 平板桌面触发模式：`cast`（仅投屏）/ `always`（常驻）/ `off`（关闭） |
| `PAD_LAYOUT_SYNC` | `1` | 进入平板模式时自动把手机排列单向同步到平板（`1` 开启 / `0` 各自独立）；切回手机永不改动手机桌面 |
| `PAD_LOCK_LANDSCAPE` | `1` | 平板模式默认旋转锁定为横屏 |
| `PAD_LANDSCAPE_ROT` | `1` | 平板锁定横屏方向：`1`（90° 正向）/ `3`（270° 反向） |
| `PAD_FORCE_LANDSCAPE` | `1` | 强制竖屏应用在平板模式下默认横屏满屏打开 |
| `PAD_SCALE` | `medium` | 平板整体缩放档位：`large` / `medium` / `small` / `xs` |
| `PAD_DPI` | `440` | 平板模式应用内显示 DPI 微调（`0` 表示跟随 `PAD_SCALE` 自动匹配） |
| `AUTO_ROTATE` | `1` | 自动随手机方向切换外接屏横竖屏 |
| `PORTRAIT_ROT` / `LANDSCAPE_ROT` | `1` / `0` | 手机竖屏 / 横屏时外接屏对应的旋转角度（`0`/`1`/`2`/`3` 分别对应 0°/90°/180°/270°） |
| `RES_MODE` | `landscape` | 去黑边模式：`landscape`（仅横屏 4:3）/ `always`（全程 4:3）/ `off`（不改分辨率） |
| `CAST_RES` / `CAST_DPI` | `2400x3200` / `0` | 4:3 投屏虚拟画布基准分辨率（竖屏宽×高）及投屏 DPI |
| `AUTO_BLACK` / `AUTO_BLACK_DELAY` | `0` / `3` | 插入投屏线后是否自动息屏及延迟秒数 |
| `HOTKEY_BLACK` | `1` | 同时按下 `音量上 + 音量下` 切换手机息屏 / 亮屏 |
| `BLACK_TOUCH_MODE` | `direct` | 息屏触控模式：`direct`（原生直触）/ `trackpad`（虚拟鼠标触控板） |
| `TRACKPAD_SPEED` | `110` | 触控板光标灵敏度（`40~300`） |
| `TRACKPAD_FOLLOW_ROT` | `1` | 触控板移动方向自动跟随手机横竖屏旋转 |
| `TRACKPAD_HOLD_DRAG` | `1` | 触控板原地长按 `0.42s` 进入按住左键拖拽模式 |
| `TRACKPAD_SCROLL_INVERT` | `0` | 反转触控板双指滚轮方向（`0` 自然滚动 / `1` 反向滚动） |
| `SHOW_TOUCHES_IN_BLACK` | `1` | 投屏期间触摸始终显示小白点（亮屏/息屏均生效，拔线自动关闭） |
| `KEEP_AWAKE_CAST` | `1` | 投屏期间自动延长锁屏超时，防止休眠断投屏 |
| `WAKE_ON_POWER_RESUME` | `1` | 息屏投屏时按电源键休眠后再唤醒自动恢复亮屏，防卡黑屏 |

---

## 项目结构

```text
dp_cast_helper/
├── META-INF/com/google/android/   # 模块刷入引导脚本
├── bin/
│   ├── dp_layout_sync             # ARM64 静态编译：手机 <-> 平板桌面数据库双向同步引擎
│   └── dp_trackpad                # ARM64 静态编译：息屏虚拟鼠标触控板引擎 (EVIOCGRAB + uinput)
├── src/
│   ├── dp_layout_sync.c           # dp_layout_sync 源码
│   └── dp_trackpad.c              # dp_trackpad 源码
├── scripts/
│   ├── common.sh                  # 核心库：DRM/DP 检测、分辨率/DPI、背光息屏、平板桌面与安全恢复
│   ├── daemon.sh                  # 低功耗主守护进程
│   ├── hotkey.sh                  # 硬件音量组合键事件监听守护
│   └── ctl.sh                     # WebUI / CLI 统一控制接口
├── webroot/
│   └── index.html                 # SukiSU / KernelSU 离线单文件深色 WebUI 控制面板
├── docs/images/                   # 实机示例截屏
├── module.prop                    # 模块元数据
├── config.prop                    # 默认配置文件模板
├── customize.sh                   # 安装与无损升级脚本
├── service.sh                     # 开机自启与异常断电安全恢复服务
├── action.sh                      # SukiSU / KernelSU 模块操作按钮脚本
├── uninstall.sh                   # 卸载自动还原与清理脚本
├── package.py                     # 跨平台模块打包脚本 (生成可刷入 zip)
└── LICENSE                        # MIT 开源协议
```

---

## 从源码编译与打包

### 1. 编译 ARM64 静态二进制（在 ARM64 Linux 或交叉编译环境下）

```bash
# 编译息屏触控板引擎 dp_trackpad
aarch64-linux-gnu-gcc -O2 -static -s -o bin/dp_trackpad src/dp_trackpad.c -lm

# 编译桌面布局同步引擎 dp_layout_sync (需下载官方 sqlite-amalgamation 的 sqlite3.c 与 sqlite3.h)
aarch64-linux-gnu-gcc -O2 -static -s \
  -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_THREADSAFE=0 \
  -o bin/dp_layout_sync src/dp_layout_sync.c sqlite3.c
```

### 2. 一键打包可刷入模块 Zip

```bash
python3 package.py
# 输出至 dist/dp_cast_helper_v1.4.3.zip 并打印 SHA256 校验值
```

---

## 安全与防变砖设计

1. **零 Bootloop 保障**：全程不修改 `/system` 分区，不写入 `system.prop` 的 `ro.build.characteristics=tablet`，任何异常重启后系统均以原生手机属性启动。
2. **异常重启自动自愈**：若在息屏或投屏状态下意外断电/重启，`service.sh` 会在下次开机检测未插线但残留状态文件时自动还原背光、分辨率、DPI、锁屏超时与触摸白点。
3. **屏幕防卡黑屏保护**：息屏模式自动记录原始背光与自动亮度开关，按下电源键息屏再亮屏或拔掉投屏线后立即恢复亮度。
4. **桌面双备份防丢图标**：每次切换平板/手机模式前先 `SIGSTOP` 暂停 `com.miui.home` 再原子替换并备份 SQLite 数据库，彻底避免 HyperOS 桌面快速重启导致的数据库覆盖损坏。

---

## 更新日志

- **v1.4.3**：修复拔线/切回手机模式时手机桌面在 4:3 分辨率尚未还原前启动导致图标异常放大与网格降格 (`5×9` → `5×4/5×5`) 的问题；切回手机模式改为彻底只读原样还原（绝不改动手机桌面），并增加手机桌面备份防污染保护。
- **v1.4.2**：投屏期间触摸常驻小白点（亮屏/息屏直触均生效，拔线或关闭开关自动还原），同步更新 WebUI 开关。
- **v1.4.1**：破解 HyperOS 4.0 平板桌面锁定缩放限制，上线 4 档 4:3 超采样缩放 (`PAD_SCALE`) + 独立应用 `PAD_DPI` 微调，真正缩小平板桌面图标、文件夹与悬浮 Dock。
- **v1.4.0**：新增平板模式默认横屏锁定 (`PAD_LOCK_LANDSCAPE`) 与强制竖屏应用横屏满屏打开 (`PAD_FORCE_LANDSCAPE`)。
- **v1.3.0**：新增静态 ARM64 `dp_layout_sync` 引擎，支持手机与平板共用一套桌面排列并双向实时同步。
- **v1.2.0**：集成 HyperOS 4.0 原生平板桌面（零卡米方案）、双布局隔离备份与 WebUI 快捷切换。
- **v1.1.0**：新增手机 OLED 物理息屏投屏、音量组合键快捷键与 `dp_trackpad` 虚拟鼠标触控板模式。
- **v1.0.0**：首个版本，支持 DP 外接屏自动横竖屏方向同步与 4:3 分辨率去黑边。

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源，欢迎提交 Issue 与 Pull Request。
