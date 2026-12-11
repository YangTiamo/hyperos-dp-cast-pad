#!/system/bin/sh
# DP 投屏助手 - 卸载清理脚本

MODDIR="${0%/*}"
if [ -f "$MODDIR/scripts/common.sh" ]; then
  . "$MODDIR/scripts/common.sh"
  sh "$MODDIR/scripts/ctl.sh" stop >/dev/null 2>&1
  restore_all 1
fi

rm -rf /data/adb/dp_cast_helper
