#!/system/bin/sh
# DP 投屏助手 & 平板桌面 - 开机自启服务 (late_start service)

MODDIR="${0%/*}"
. "$MODDIR/scripts/common.sh"

# 等待系统完全启动
i=0
while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$i" -lt 90 ]; do
  sleep 2
  i=$((i + 1))
done
sleep 2

log "service: boot_completed (waited ${i}x2s), initializing..."

# 确保 ro.build.characteristics 开机保持原生值
rp=$(find_resetprop)
if [ -n "$rp" ]; then
  orig_char=$(pad_get_orig_char)
  "$rp" -n ro.build.characteristics "$orig_char" >/dev/null 2>&1
fi

# 异常重启安全恢复: 若上次在投屏/息屏状态中意外重启且当前未插投屏线，立即还原投屏相关设置
if ! is_dp_connected; then
  if [ -f "$STATE_DIR/saved_screen.env" ] || [ -f "$STATE_DIR/saved_display.env" ] || [ -f "$STATE_DIR/saved_timeout.env" ] || [ -f "$STATE_DIR/black_active" ]; then
    log "service: recovering stale cast state after unexpected reboot"
    restore_cast_only 1
  fi
fi

# 启动守护进程 (会自动根据 PAD_LAUNCHER_MODE 决定是否以平板模式拉起桌面)
sh "$MODDIR/scripts/ctl.sh" start >/dev/null 2>&1
log "service: daemon & hotkey started"
