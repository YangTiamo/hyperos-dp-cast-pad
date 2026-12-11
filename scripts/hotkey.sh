#!/system/bin/sh
# DP 投屏助手 - 硬件快捷键监听 (事件驱动, 0% CPU 空闲占用)
# 同时按下 [音量上 + 音量下] 切换手机 OLED 息屏 / 恢复亮屏 (仅在 DP 投屏时生效)

MODDIR="${0%/*}/.."
MODDIR="$(cd "$MODDIR" && pwd)"
. "$MODDIR/scripts/common.sh"

PID_FILE="$STATE_DIR/hotkey.pid"
CHILD_PIDS_FILE="$STATE_DIR/hotkey.children"

if [ -f "$PID_FILE" ]; then
  old_pid=$(cat "$PID_FILE" 2>/dev/null)
  if [ -n "$old_pid" ] && [ "$old_pid" != "$$" ] && kill -0 "$old_pid" 2>/dev/null; then
    exit 0
  fi
fi
printf '%s\n' "$$" > "$PID_FILE"

cleanup() {
  if [ -f "$CHILD_PIDS_FILE" ]; then
    while read -r cp; do
      [ -n "$cp" ] && kill "$cp" 2>/dev/null
    done < "$CHILD_PIDS_FILE"
    rm -f "$CHILD_PIDS_FILE"
  fi
  rm -f "$PID_FILE"
  exit 0
}
trap cleanup TERM INT EXIT

# 动态查找包含 KEY_VOLUMEUP / KEY_VOLUMEDOWN 的 input 设备
find_key_dev() {
  local target="$1"
  local dev
  for dev in /dev/input/event*; do
    [ -c "$dev" ] || continue
    if getevent -pl "$dev" 2>/dev/null | grep -q "$target"; then
      printf '%s\n' "$dev"
      return 0
    fi
  done
  return 1
}

EV_VOLUP=$(find_key_dev "KEY_VOLUMEUP")
EV_VOLDN=$(find_key_dev "KEY_VOLUMEDOWN")

if [ -z "$EV_VOLUP" ] || [ -z "$EV_VOLDN" ]; then
  log "hotkey: volume key devices not found (up=$EV_VOLUP dn=$EV_VOLDN)"
  exit 1
fi

log "hotkey: listening on VOL_UP=$EV_VOLUP VOL_DN=$EV_VOLDN (pid=$$)"

vup=0
vdn=0
last_toggle=0

rm -f "$CHILD_PIDS_FILE"

(
  trap 'if [ -f "$CHILD_PIDS_FILE" ]; then while read -r cp; do [ -n "$cp" ] && kill "$cp" 2>/dev/null; done < "$CHILD_PIDS_FILE"; fi; exit 0' TERM INT
  if [ "$EV_VOLUP" = "$EV_VOLDN" ]; then
    getevent -ql "$EV_VOLUP" 2>/dev/null &
    printf '%s\n' "$!" >> "$CHILD_PIDS_FILE"
  else
    getevent -ql "$EV_VOLUP" 2>/dev/null &
    printf '%s\n' "$!" >> "$CHILD_PIDS_FILE"
    getevent -ql "$EV_VOLDN" 2>/dev/null &
    printf '%s\n' "$!" >> "$CHILD_PIDS_FILE"
  fi
  wait
) | while read -r ev_type ev_code ev_val; do
  case "$ev_code" in
    KEY_VOLUMEUP)
      if [ "$ev_val" = "DOWN" ]; then
        vup=1
      elif [ "$ev_val" = "UP" ]; then
        vup=0
      fi
      ;;
    KEY_VOLUMEDOWN)
      if [ "$ev_val" = "DOWN" ]; then
        vdn=1
      elif [ "$ev_val" = "UP" ]; then
        vdn=0
      fi
      ;;
    *)
      continue
      ;;
  esac

  if [ "$vup" = "1" ] && [ "$vdn" = "1" ]; then
    now_ts=$(date +%s)
    if [ $((now_ts - last_toggle)) -ge 1 ]; then
      last_toggle="$now_ts"
      load_config
      if [ "$ENABLED" = "1" ] && [ "$HOTKEY_BLACK" = "1" ] && is_dp_connected; then
        log "hotkey: VOL_UP + VOL_DOWN chord detected -> toggle black screen"
        if is_screen_off_active; then
          screen_off_exit 0
        else
          screen_off_enter 0
        fi
      fi
    fi
  fi
done
