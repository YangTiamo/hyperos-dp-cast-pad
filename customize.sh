#!/system/bin/sh
# DP 投屏助手 & 平板桌面 - 模块安装脚本

DATA_DIR="/data/adb/dp_cast_helper"

ui_print "========================================"
ui_print "  DP 投屏助手 & 平板桌面 v1.4.3"
ui_print "========================================"
ui_print "- HyperOS 4.0 原生平板桌面 (横屏锁定/应用横屏/DPI缩放/统一布局)"
ui_print "- 自动随手机切换外接屏横竖屏 + 4:3 点对点去黑边"
ui_print "- 手机 OLED 物理息屏投屏 + 息屏直触/触控板模式"
ui_print "- 快捷键: 同时按 [音量上 + 音量下] 切换息屏"

mkdir -p "$DATA_DIR/state" "$DATA_DIR/launcher_backups/phone" "$DATA_DIR/launcher_backups/pad"

if [ ! -f "$DATA_DIR/config.prop" ]; then
  cp -f "$MODPATH/config.prop" "$DATA_DIR/config.prop"
  ui_print "- 已写入默认配置: $DATA_DIR/config.prop"
else
  # 升级保留已有全部设置，仅补齐新版本新增配置项
  for pair in \
    "PAD_LAUNCHER_MODE=cast" \
    "PAD_LAYOUT_SYNC=1" \
    "PAD_LOCK_LANDSCAPE=1" \
    "PAD_LANDSCAPE_ROT=1" \
    "PAD_FORCE_LANDSCAPE=1" \
    "PAD_SCALE=medium" \
    "PAD_DPI=440" \
    "BLACK_TOUCH_MODE=direct" \
    "TRACKPAD_SPEED=110" \
    "TRACKPAD_FOLLOW_ROT=1" \
    "TRACKPAD_HOLD_DRAG=1" \
    "TRACKPAD_SCROLL_INVERT=0"
  do
    k="${pair%%=*}"
    if ! grep -q "^${k}=" "$DATA_DIR/config.prop" 2>/dev/null; then
      printf '\n%s\n' "$pair" >> "$DATA_DIR/config.prop"
    fi
  done
  ui_print "- 检测到已有配置，已保留原设置并补齐平板桌面选项"
fi

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/action.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755
set_perm_recursive "$MODPATH/scripts" 0 0 0755 0755
set_perm_recursive "$MODPATH/bin" 0 0 0755 0755

ui_print "- 安装完成！可在 SukiSU WebUI 调整全部设置"
