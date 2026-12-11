#!/system/bin/sh
# DP 投屏助手 - SukiSU 操作按钮 (一键切换手机息屏投屏 + 显示状态快照)

MODDIR="${0%/*}"
. "$MODDIR/scripts/common.sh"

load_config

echo "========================================"
echo "  DP 投屏助手 (iPad4 改装屏专版)"
echo "========================================"

if is_dp_connected; then
  if is_screen_off_active; then
    screen_off_exit 0
    echo "操作结果: 已恢复手机亮屏"
  else
    screen_off_enter 0
    echo "操作结果: 已开启手机 OLED 息屏 (投屏保持常亮，手机可触摸)"
  fi
else
  echo "提示: 当前未检测到 DP 外接屏，不执行息屏操作"
fi

echo "----------------------------------------"
if is_dp_connected; then
  echo "外接屏状态 : 已连接 (ID=$(get_ext_display_id), $(get_ext_display_mode))"
else
  echo "外接屏状态 : 未连接"
fi
echo "当前手机分辨率: $(wm size -d 0 2>/dev/null | tr '\n' ' ')"
echo "当前手机 DPI  : $(wm density -d 0 2>/dev/null | tr '\n' ' ')"
echo "当前背光值   : $(cat "$BL_FILE" 2>/dev/null)"
if pad_is_floating_dock_present; then
  echo "平板桌面状态 : 已激活 (HyperOS 悬浮 Dock + 横竖屏, 模式=$PAD_LAUNCHER_MODE)"
else
  echo "平板桌面状态 : 手机原版桌面 (模式=$PAD_LAUNCHER_MODE)"
fi
echo "分辨率模式   : $RES_MODE ($CAST_RES, DPI=$CAST_DPI)"
echo "自动旋转     : $AUTO_ROTATE (竖屏=$PORTRAIT_ROT, 横屏=$LANDSCAPE_ROT)"
echo "快捷键息屏   : $HOTKEY_BLACK (同时按 音量上+音量下)"
echo "息屏触摸模式 : $BLACK_TOUCH_MODE (灵敏度=$TRACKPAD_SPEED, 随旋转=$TRACKPAD_FOLLOW_ROT)"
if trackpad_is_running; then
  echo "触控板状态   : 运行中 (滑动移光标 / 轻点点击 / 长按拖拽 / 双指滚屏&返回)"
else
  echo "触控板状态   : 未运行"
fi
echo "----------------------------------------"
echo "更多详细配置请点击模块页 [打开 WebUI]"
