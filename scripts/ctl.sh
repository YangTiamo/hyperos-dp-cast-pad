#!/system/bin/sh
# DP 投屏助手 - 控制后端 (供 WebUI / action.sh / 命令行调用)

MODDIR="${0%/*}/.."
MODDIR="$(cd "$MODDIR" && pwd)"
. "$MODDIR/scripts/common.sh"

json_escape() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

daemon_running() {
  local pf="$1"
  [ -f "$pf" ] || return 1
  local p
  p=$(cat "$pf" 2>/dev/null)
  [ -n "$p" ] && kill -0 "$p" 2>/dev/null
}

start_services() {
  if ! daemon_running "$STATE_DIR/daemon.pid"; then
    nohup sh "$MODDIR/scripts/daemon.sh" >/dev/null 2>&1 &
  fi
  if ! daemon_running "$STATE_DIR/hotkey.pid"; then
    nohup sh "$MODDIR/scripts/hotkey.sh" >/dev/null 2>&1 &
  fi
}

stop_services() {
  trackpad_stop
  local p
  if [ -f "$STATE_DIR/daemon.pid" ]; then
    p=$(cat "$STATE_DIR/daemon.pid" 2>/dev/null)
    [ -n "$p" ] && kill "$p" 2>/dev/null
    rm -f "$STATE_DIR/daemon.pid"
  fi
  if [ -f "$STATE_DIR/hotkey.children" ]; then
    while read -r cp; do
      [ -n "$cp" ] && kill "$cp" 2>/dev/null
    done < "$STATE_DIR/hotkey.children"
    rm -f "$STATE_DIR/hotkey.children"
  fi
  if [ -f "$STATE_DIR/hotkey.pid" ]; then
    p=$(cat "$STATE_DIR/hotkey.pid" 2>/dev/null)
    [ -n "$p" ] && kill "$p" 2>/dev/null
    rm -f "$STATE_DIR/hotkey.pid"
  fi
}

cmd_status_json() {
  load_config
  local dp_conn=0 ext_id="" ext_mode="" phone_rot="" ext_rot="" black=0
  local d_run=0 d_pid="" h_run=0 h_pid="" t_run=0 t_pid="" cur_bl="" cur_sz="" cur_dpi=""
  local pad_active=0 pad_pid="" phone_bak=0 pad_bak=0

  if is_dp_connected; then
    dp_conn=1
    ext_id=$(get_ext_display_id)
    ext_mode=$(get_ext_display_mode)
  fi
  phone_rot=$(get_phone_rotation)
  [ -f "$STATE_DIR/ext_rot" ] && ext_rot=$(cat "$STATE_DIR/ext_rot" 2>/dev/null)
  is_screen_off_active && black=1

  if pad_is_floating_dock_present; then
    pad_active=1
  fi
  pad_pid=$(pidof com.miui.home 2>/dev/null | awk '{print $1}')
  ls "$HOME_BACKUP_DIR/phone/databases"/launcher*.db >/dev/null 2>&1 && phone_bak=1
  ls "$HOME_BACKUP_DIR/pad/databases"/launcher_rotatable*.db >/dev/null 2>&1 && pad_bak=1

  if daemon_running "$STATE_DIR/daemon.pid"; then
    d_run=1
    d_pid=$(cat "$STATE_DIR/daemon.pid" 2>/dev/null)
  fi
  if daemon_running "$STATE_DIR/hotkey.pid"; then
    h_run=1
    h_pid=$(cat "$STATE_DIR/hotkey.pid" 2>/dev/null)
  fi
  if trackpad_is_running; then
    t_run=1
    t_pid=$(cat "$STATE_DIR/trackpad.pid" 2>/dev/null)
  fi

  cur_bl=$(cat "$BL_FILE" 2>/dev/null | tr -d '\r')
  local wm_sz wm_dn
  wm_sz=$(wm size -d 0 2>/dev/null | tr -d '\r')
  cur_sz=$(printf '%s\n' "$wm_sz" | awk -F': ' '/Override size:/{print $2; exit}')
  [ -z "$cur_sz" ] && cur_sz=$(printf '%s\n' "$wm_sz" | awk -F': ' '/Physical size:/{print $2; exit}')
  wm_dn=$(wm density -d 0 2>/dev/null | tr -d '\r')
  cur_dpi=$(printf '%s\n' "$wm_dn" | awk -F': ' '/Override density:/{print $2; exit}')
  [ -z "$cur_dpi" ] && cur_dpi=$(printf '%s\n' "$wm_dn" | awk -F': ' '/Physical density:/{print $2; exit}')

  cat <<EOF
{
  "dp_connected": $dp_conn,
  "ext_id": "$(json_escape "$ext_id")",
  "ext_mode": "$(json_escape "$ext_mode")",
  "phone_rot": "$(json_escape "$phone_rot")",
  "ext_rot": "$(json_escape "$ext_rot")",
  "black_active": $black,
  "cur_bl": "$(json_escape "$cur_bl")",
  "cur_size": "$(json_escape "$cur_sz")",
  "cur_dpi": "$(json_escape "$cur_dpi")",
  "daemon_running": $d_run,
  "daemon_pid": "$(json_escape "$d_pid")",
  "hotkey_running": $h_run,
  "hotkey_pid": "$(json_escape "$h_pid")",
  "trackpad_running": $t_run,
  "trackpad_pid": "$(json_escape "$t_pid")",
  "pad_active": $pad_active,
  "home_pid": "$(json_escape "$pad_pid")",
  "phone_backup_ok": $phone_bak,
  "pad_backup_ok": $pad_bak,
  "config": {
    "ENABLED": "$(json_escape "$ENABLED")",
    "PAD_LAUNCHER_MODE": "$(json_escape "$PAD_LAUNCHER_MODE")",
    "PAD_LAYOUT_SYNC": "$(json_escape "$PAD_LAYOUT_SYNC")",
    "PAD_LOCK_LANDSCAPE": "$(json_escape "$PAD_LOCK_LANDSCAPE")",
    "PAD_LANDSCAPE_ROT": "$(json_escape "$PAD_LANDSCAPE_ROT")",
    "PAD_FORCE_LANDSCAPE": "$(json_escape "$PAD_FORCE_LANDSCAPE")",
    "PAD_SCALE": "$(json_escape "$PAD_SCALE")",
    "PAD_DPI": "$(json_escape "$PAD_DPI")",
    "AUTO_ROTATE": "$(json_escape "$AUTO_ROTATE")",
    "PORTRAIT_ROT": "$(json_escape "$PORTRAIT_ROT")",
    "LANDSCAPE_ROT": "$(json_escape "$LANDSCAPE_ROT")",
    "RES_MODE": "$(json_escape "$RES_MODE")",
    "CAST_RES": "$(json_escape "$CAST_RES")",
    "CAST_DPI": "$(json_escape "$CAST_DPI")",
    "AUTO_BLACK": "$(json_escape "$AUTO_BLACK")",
    "AUTO_BLACK_DELAY": "$(json_escape "$AUTO_BLACK_DELAY")",
    "HOTKEY_BLACK": "$(json_escape "$HOTKEY_BLACK")",
    "BLACK_TOUCH_MODE": "$(json_escape "$BLACK_TOUCH_MODE")",
    "TRACKPAD_SPEED": "$(json_escape "$TRACKPAD_SPEED")",
    "TRACKPAD_FOLLOW_ROT": "$(json_escape "$TRACKPAD_FOLLOW_ROT")",
    "TRACKPAD_HOLD_DRAG": "$(json_escape "$TRACKPAD_HOLD_DRAG")",
    "TRACKPAD_SCROLL_INVERT": "$(json_escape "$TRACKPAD_SCROLL_INVERT")",
    "SHOW_TOUCHES_IN_BLACK": "$(json_escape "$SHOW_TOUCHES_IN_BLACK")",
    "KEEP_AWAKE_CAST": "$(json_escape "$KEEP_AWAKE_CAST")",
    "WAKE_ON_POWER_RESUME": "$(json_escape "$WAKE_ON_POWER_RESUME")"
  }
}
EOF
}

case "$1" in
  status_json)
    cmd_status_json
    ;;
  toggle_black)
    if is_screen_off_active; then
      screen_off_exit 0
      echo "OFF"
    else
      if screen_off_enter 0; then
        echo "ON"
      else
        echo "ERR_NO_DP"
        exit 1
      fi
    fi
    ;;
  black_on)
    if screen_off_enter 0; then
      echo "ON"
    else
      echo "ERR_NO_DP"
      exit 1
    fi
    ;;
  black_off)
    screen_off_exit 0
    echo "OFF"
    ;;
  set_cfg)
    key="$2"
    val="$3"
    case "$key" in
      ENABLED|PAD_LAUNCHER_MODE|PAD_LAYOUT_SYNC|PAD_LOCK_LANDSCAPE|PAD_LANDSCAPE_ROT|PAD_FORCE_LANDSCAPE|PAD_SCALE|PAD_DPI|PAD_ICON_SCALE|AUTO_ROTATE|PORTRAIT_ROT|LANDSCAPE_ROT|RES_MODE|CAST_RES|CAST_DPI|AUTO_BLACK|AUTO_BLACK_DELAY|HOTKEY_BLACK|BLACK_TOUCH_MODE|TRACKPAD_SPEED|TRACKPAD_FOLLOW_ROT|TRACKPAD_HOLD_DRAG|TRACKPAD_SCROLL_INVERT|SHOW_TOUCHES_IN_BLACK|KEEP_AWAKE_CAST|WAKE_ON_POWER_RESUME)
        cfg_set "$key" "$val"
        if [ "$key" = "PAD_SCALE" ]; then
          case "$val" in
            large)  cfg_set CAST_RES 1920x2560; cfg_set PAD_DPI 400 ;;
            medium) cfg_set CAST_RES 2400x3200; cfg_set PAD_DPI 440 ;;
            small)  cfg_set CAST_RES 2700x3600; cfg_set PAD_DPI 460 ;;
            xs)     cfg_set CAST_RES 3000x4000; cfg_set PAD_DPI 480 ;;
          esac
          if [ -f "$STATE_DIR/pad_mode_active" ]; then
            (
              sleep 0.5
              load_config
              is_dp_connected && res_apply "$CAST_RES" "$CAST_DPI"
              pad_display_apply
              pad_reload_launcher
            ) >/dev/null 2>&1 &
          fi
        elif [ "$key" = "PAD_DPI" ] || [ "$key" = "CAST_RES" ] || [ "$key" = "CAST_DPI" ]; then
          if [ -f "$STATE_DIR/pad_mode_active" ]; then
            (
              sleep 0.4
              load_config
              is_dp_connected && res_apply "$CAST_RES" "$CAST_DPI"
              pad_display_apply
              pad_reload_launcher
            ) >/dev/null 2>&1 &
          fi
        fi
        if [ "$key" = "SHOW_TOUCHES_IN_BLACK" ] && is_dp_connected; then
          load_config
          if [ "$val" = "1" ]; then
            if ! is_screen_off_active || [ "$BLACK_TOUCH_MODE" != "trackpad" ]; then
              touches_cast_on
            fi
          else
            touches_cast_restore
          fi
        fi
        echo "OK"
        ;;
      *)
        echo "ERR_INVALID_KEY"
        exit 1
        ;;
    esac
    ;;
  pad_on)
    cfg_set PAD_LAUNCHER_MODE always
    pad_launcher_enter
    echo "ON"
    ;;
  pad_off)
    cfg_set PAD_LAUNCHER_MODE off
    pad_launcher_exit
    echo "OFF"
    ;;
  apply_now)
    touch "$STATE_DIR/reload.flag"
    echo "OK"
    ;;
  restore_all)
    cfg_set PAD_LAUNCHER_MODE off
    restore_all 0
    echo "OK"
    ;;
  start)
    start_services
    echo "OK"
    ;;
  stop)
    stop_services
    echo "OK"
    ;;
  restart)
    stop_services
    sleep 0.3 2>/dev/null || sleep 1
    start_services
    echo "OK"
    ;;
  log_tail)
    n="${2:-60}"
    if [ -f "$LOG_FILE" ]; then
      tail -n "$n" "$LOG_FILE"
    else
      echo "(暂无日志)"
    fi
    ;;
  clear_log)
    : > "$LOG_FILE"
    echo "OK"
    ;;
  *)
    echo "Usage: ctl.sh {status_json|toggle_black|black_on|black_off|set_cfg K V|apply_now|restore_all|start|stop|restart|log_tail [N]|clear_log}"
    exit 1
    ;;
esac
