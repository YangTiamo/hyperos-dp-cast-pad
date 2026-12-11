#!/system/bin/sh
# DP 投屏助手 - 公共函数库

MODDIR="${MODDIR:-/data/adb/modules/dp_cast_helper}"
DATA_DIR="/data/adb/dp_cast_helper"
STATE_DIR="$DATA_DIR/state"
CFG_FILE="$DATA_DIR/config.prop"
LOG_FILE="$DATA_DIR/daemon.log"

BL_FILE="/sys/class/backlight/panel0-backlight/brightness"
DSI_DPMS_FILE="/sys/class/drm/card0-DSI-1/dpms"
HOME_DE_DIR="/data/user_de/0/com.miui.home"
HOME_BACKUP_DIR="$DATA_DIR/launcher_backups"

find_resetprop() {
  if [ -x "/data/adb/ksu/bin/resetprop" ]; then
    printf '/data/adb/ksu/bin/resetprop\n'
  elif command -v resetprop >/dev/null 2>&1; then
    command -v resetprop
  fi
}

mkdir -p "$STATE_DIR" "$HOME_BACKUP_DIR/phone" "$HOME_BACKUP_DIR/pad" 2>/dev/null

# -------- 日志 --------
log() {
  local ts
  ts="$(date '+%m-%d %H:%M:%S' 2>/dev/null)"
  printf '[%s] %s\n' "$ts" "$*" >> "$LOG_FILE" 2>/dev/null
  # 日志超过 64KB 自动截断保留后 200 行
  if [ -f "$LOG_FILE" ]; then
    local sz
    sz=$(wc -c < "$LOG_FILE" 2>/dev/null)
    case "$sz" in
      ''|*[!0-9]*) sz=0 ;;
    esac
    if [ "$sz" -gt 65536 ]; then
      tail -n 200 "$LOG_FILE" > "$LOG_FILE.tmp" 2>/dev/null && mv -f "$LOG_FILE.tmp" "$LOG_FILE" 2>/dev/null
    fi
  fi
}

# -------- 配置读取/写入 --------
load_config() {
  # 默认值
  ENABLED=1
  PAD_LAUNCHER_MODE="cast"
  PAD_LAYOUT_SYNC=1
  PAD_LOCK_LANDSCAPE=1
  PAD_LANDSCAPE_ROT=1
  PAD_FORCE_LANDSCAPE=1
  PAD_SCALE="medium"
  PAD_DPI=440
  PAD_ICON_SCALE="0.45"
  AUTO_ROTATE=1
  PORTRAIT_ROT=1
  LANDSCAPE_ROT=0
  RES_MODE="landscape"
  CAST_RES="2400x3200"
  CAST_DPI=0
  AUTO_BLACK=0
  AUTO_BLACK_DELAY=3
  HOTKEY_BLACK=1
  BLACK_TOUCH_MODE="direct"
  TRACKPAD_SPEED=110
  TRACKPAD_FOLLOW_ROT=1
  TRACKPAD_HOLD_DRAG=1
  TRACKPAD_SCROLL_INVERT=0
  SHOW_TOUCHES_IN_BLACK=1
  KEEP_AWAKE_CAST=1
  WAKE_ON_POWER_RESUME=1

  if [ ! -f "$CFG_FILE" ] && [ -f "$MODDIR/config.prop" ]; then
    cp -f "$MODDIR/config.prop" "$CFG_FILE" 2>/dev/null
  fi

  if [ -f "$CFG_FILE" ]; then
    while IFS='=' read -r k v; do
      case "$k" in
        ''|'#'*) continue ;;
      esac
      k=$(printf '%s' "$k" | tr -d ' \t\r')
      v=$(printf '%s' "$v" | sed 's/#.*//' | tr -d ' \t\r')
      case "$k" in
        ENABLED|PAD_LAUNCHER_MODE|PAD_LAYOUT_SYNC|PAD_LOCK_LANDSCAPE|PAD_LANDSCAPE_ROT|PAD_FORCE_LANDSCAPE|PAD_SCALE|PAD_DPI|PAD_ICON_SCALE|AUTO_ROTATE|PORTRAIT_ROT|LANDSCAPE_ROT|RES_MODE|CAST_RES|CAST_DPI|AUTO_BLACK|AUTO_BLACK_DELAY|HOTKEY_BLACK|BLACK_TOUCH_MODE|TRACKPAD_SPEED|TRACKPAD_FOLLOW_ROT|TRACKPAD_HOLD_DRAG|TRACKPAD_SCROLL_INVERT|SHOW_TOUCHES_IN_BLACK|KEEP_AWAKE_CAST|WAKE_ON_POWER_RESUME)
          eval "${k}=\"\$v\""
          ;;
      esac
    done < "$CFG_FILE"
  fi
}

cfg_set() {
  local key="$1"
  local val="$2"
  [ -z "$key" ] && return 1
  if [ ! -f "$CFG_FILE" ] && [ -f "$MODDIR/config.prop" ]; then
    cp -f "$MODDIR/config.prop" "$CFG_FILE" 2>/dev/null
  fi
  if grep -q "^${key}=" "$CFG_FILE" 2>/dev/null; then
    sed -i "s|^${key}=.*|${key}=${val}|" "$CFG_FILE" 2>/dev/null
  else
    printf '\n%s=%s\n' "$key" "$val" >> "$CFG_FILE" 2>/dev/null
  fi
  touch "$STATE_DIR/reload.flag" 2>/dev/null
}

# -------- 简易互斥锁 --------
op_lock() {
  local lockdir="$STATE_DIR/op.lock"
  local i=0
  while ! mkdir "$lockdir" 2>/dev/null; do
    i=$((i + 1))
    if [ "$i" -ge 30 ]; then
      # 防止死锁残留 (超过 3 秒强行清理)
      rmdir "$lockdir" 2>/dev/null
      mkdir "$lockdir" 2>/dev/null && break
      return 1
    fi
    sleep 0.1 2>/dev/null || usleep 100000 2>/dev/null || sleep 1
  done
  return 0
}

op_unlock() {
  rmdir "$STATE_DIR/op.lock" 2>/dev/null
}

# -------- 震动提示 --------
vibrate_tap() {
  local ms="${1:-30}"
  cmd vibrator_manager synced oneshot "$ms" >/dev/null 2>&1 &
}

# -------- 显示设备检测 --------
get_dp_status_file() {
  local f first=""
  for f in /sys/class/drm/card*-DP-*/status; do
    [ -r "$f" ] || continue
    [ -z "$first" ] && first="$f"
    if [ "$(cat "$f" 2>/dev/null)" = "connected" ]; then
      printf '%s\n' "$f"
      return 0
    fi
  done
  if [ -n "$first" ]; then
    printf '%s\n' "$first"
    return 0
  fi
  return 1
}

is_dp_connected() {
  local f st
  f=$(get_dp_status_file) || return 1
  st=$(cat "$f" 2>/dev/null)
  [ "$st" = "connected" ]
}

get_ext_display_id() {
  cmd display get-displays --type external -i 2>/dev/null | tr -d '\r' | grep -E '^[0-9]+$' | head -n 1
}

get_ext_display_mode() {
  local f dir
  f=$(get_dp_status_file) || return 1
  dir="${f%/status}"
  head -n 1 "$dir/modes" 2>/dev/null | tr -d '\r'
}

get_phone_rotation() {
  cmd display get-displays --type internal 2>/dev/null | grep -oE 'rotation [0-3]' | head -n 1 | awk '{print $2}'
}

get_dsi_dpms() {
  if [ -r "$DSI_DPMS_FILE" ]; then
    cat "$DSI_DPMS_FILE" 2>/dev/null | tr -d '\r'
  else
    printf 'On\n'
  fi
}

# -------- 锁屏超时延长 / 恢复 --------
timeout_keep_on() {
  local f="$STATE_DIR/saved_timeout.env"
  if [ ! -f "$f" ]; then
    local cur
    cur=$(settings get system screen_off_timeout 2>/dev/null | tr -d '\r')
    case "$cur" in
      ''|*[!0-9]*) cur=120000 ;;
    esac
    if [ "$cur" -ge 36000000 ]; then
      cur=120000
    fi
    printf 'ORIG_TIMEOUT=%s\n' "$cur" > "$f"
    log "timeout: saved ORIG_TIMEOUT=$cur"
  fi
  settings put system screen_off_timeout 86400000 >/dev/null 2>&1
}

timeout_restore() {
  local f="$STATE_DIR/saved_timeout.env"
  [ -f "$f" ] || return 0
  local ORIG_TIMEOUT=120000
  . "$f"
  case "$ORIG_TIMEOUT" in
    ''|*[!0-9]*) ORIG_TIMEOUT=120000 ;;
  esac
  settings put system screen_off_timeout "$ORIG_TIMEOUT" >/dev/null 2>&1
  rm -f "$f"
  log "timeout: restored ORIG_TIMEOUT=$ORIG_TIMEOUT"
}

# -------- 投屏触摸小白点 (连接投屏全程亮屏/息屏均生效，拔线自动还原) --------
touches_cast_on() {
  local f="$STATE_DIR/saved_touches.env"
  if [ ! -f "$f" ]; then
    local cur
    cur=$(settings get system show_touches 2>/dev/null | tr -d '\r')
    case "$cur" in
      0|1) ;;
      *) cur=0 ;;
    esac
    printf 'ORIG_SHOW_TOUCHES=%s\n' "$cur" > "$f"
    log "touches: saved ORIG_SHOW_TOUCHES=$cur"
  fi
  settings put system show_touches 1 >/dev/null 2>&1
}

touches_cast_restore() {
  local f="$STATE_DIR/saved_touches.env"
  [ -f "$f" ] || return 0
  local ORIG_SHOW_TOUCHES=0
  . "$f"
  case "$ORIG_SHOW_TOUCHES" in
    0|1) ;;
    *) ORIG_SHOW_TOUCHES=0 ;;
  esac
  settings put system show_touches "$ORIG_SHOW_TOUCHES" >/dev/null 2>&1
  rm -f "$f"
  log "touches: restored ORIG_SHOW_TOUCHES=$ORIG_SHOW_TOUCHES"
}

# -------- 分辨率 / DPI 应用与恢复 --------
res_save_original() {
  local f="$STATE_DIR/saved_display.env"
  [ -f "$f" ] && return 0

  local wm_sz wm_dn orig_sz orig_dn
  wm_sz=$(wm size -d 0 2>/dev/null | tr -d '\r')
  wm_dn=$(wm density -d 0 2>/dev/null | tr -d '\r')

  orig_sz=$(printf '%s\n' "$wm_sz" | awk -F': ' '/Override size:/{print $2; exit}')
  [ -z "$orig_sz" ] && orig_sz="reset"

  orig_dn=$(printf '%s\n' "$wm_dn" | awk -F': ' '/Override density:/{print $2; exit}')
  [ -z "$orig_dn" ] && orig_dn="reset"

  {
    printf 'ORIG_SIZE=%s\n' "$orig_sz"
    printf 'ORIG_DENSITY=%s\n' "$orig_dn"
  } > "$f"
  log "res: saved original ORIG_SIZE=$orig_sz ORIG_DENSITY=$orig_dn"
}

apply_effective_dpi_unlocked() {
  local want_dpi=""
  if [ -f "$STATE_DIR/res_applied" ] || is_dp_connected; then
    case "$CAST_DPI" in
      ''|0|*[!0-9]*) ;;
      *) want_dpi="$CAST_DPI" ;;
    esac
  fi
  if [ -z "$want_dpi" ] && [ -f "$STATE_DIR/pad_mode_active" ]; then
    if is_dp_connected; then
      case "$PAD_DPI" in
        ''|0|*[!0-9]*)
          case "$PAD_SCALE" in
            large) want_dpi=400 ;;
            small) want_dpi=460 ;;
            xs)    want_dpi=480 ;;
            *)     want_dpi=440 ;;
          esac
          ;;
        *) want_dpi="$PAD_DPI" ;;
      esac
    else
      # 未接外接屏的掌上平板模式 (1440x3200 原生屏)：换算到合适的平板 DPI，避免 440+ 在 1440 屏偏大
      case "$PAD_SCALE" in
        large) want_dpi=400 ;;
        small) want_dpi=340 ;;
        xs)    want_dpi=300 ;;
        *)     want_dpi=360 ;;
      esac
    fi
  fi

  local cur_dn
  cur_dn=$(wm density -d 0 2>/dev/null | tr -d '\r' | awk -F': ' '/Override density:/{print $2; exit}')

  if [ -n "$want_dpi" ]; then
    if [ "$cur_dn" != "$want_dpi" ]; then
      wm density "$want_dpi" -d 0 >/dev/null 2>&1
      log "dpi: applied wm density $want_dpi -d 0"
    fi
  elif [ -f "$STATE_DIR/saved_display.env" ]; then
    local ORIG_SIZE="reset" ORIG_DENSITY="reset"
    . "$STATE_DIR/saved_display.env"
    if [ "$ORIG_DENSITY" = "reset" ] || [ -z "$ORIG_DENSITY" ]; then
      [ -n "$cur_dn" ] && wm density reset -d 0 >/dev/null 2>&1
    elif [ "$cur_dn" != "$ORIG_DENSITY" ]; then
      wm density "$ORIG_DENSITY" -d 0 >/dev/null 2>&1
      log "dpi: restored ORIG_DENSITY=$ORIG_DENSITY"
    fi
  fi

  if [ ! -f "$STATE_DIR/res_applied" ] && [ ! -f "$STATE_DIR/pad_mode_active" ]; then
    rm -f "$STATE_DIR/saved_display.env"
  fi
}

res_apply() {
  local target_res="$1"
  local target_dpi="$2"
  op_lock || return 1
  load_config

  res_save_original

  local cur_override
  cur_override=$(wm size -d 0 2>/dev/null | tr -d '\r' | awk -F': ' '/Override size:/{print $2; exit}')
  if [ "$cur_override" != "$target_res" ]; then
    wm size "$target_res" -d 0 >/dev/null 2>&1
    log "res: applied wm size $target_res -d 0"
  fi

  printf '%s:%s\n' "$target_res" "$target_dpi" > "$STATE_DIR/res_applied"
  apply_effective_dpi_unlocked
  op_unlock
}

res_restore_unlocked() {
  local f="$STATE_DIR/saved_display.env"
  if [ -f "$f" ]; then
    local ORIG_SIZE="reset" ORIG_DENSITY="reset"
    . "$f"
    if [ "$ORIG_SIZE" = "reset" ] || [ -z "$ORIG_SIZE" ]; then
      wm size reset -d 0 >/dev/null 2>&1
    else
      wm size "$ORIG_SIZE" -d 0 >/dev/null 2>&1
    fi
    rm -f "$STATE_DIR/res_applied"
    apply_effective_dpi_unlocked
    log "res: restored ORIG_SIZE=$ORIG_SIZE"
  else
    rm -f "$STATE_DIR/res_applied"
    if [ ! -f "$STATE_DIR/pad_mode_active" ]; then
      local cur_ov
      cur_ov=$(wm size -d 0 2>/dev/null | tr -d '\r' | awk -F': ' '/Override size:/{print $2; exit}')
      if [ -n "$cur_ov" ]; then
        wm size reset -d 0 >/dev/null 2>&1
        log "res: fallback reset stale Override size ($cur_ov)"
      fi
    fi
  fi
}

res_restore() {
  op_lock || return 1
  load_config
  res_restore_unlocked
  op_unlock
}

# -------- 息屏触控板鼠标引擎 (dp_trackpad) --------
find_touch_dev() {
  local dev
  # 优先匹配主屏幕直触设备 (Xiaomi_Touch_Input_0 或具备 ABS_MT_POSITION_X + INPUT_PROP_DIRECT)
  for dev in /dev/input/event*; do
    [ -c "$dev" ] || continue
    local info
    info=$(getevent -pl "$dev" 2>/dev/null)
    if printf '%s\n' "$info" | grep -q 'ABS_MT_POSITION_X' && printf '%s\n' "$info" | grep -q 'INPUT_PROP_DIRECT'; then
      printf '%s\n' "$dev"
      return 0
    fi
  done
  return 1
}

trackpad_is_running() {
  local pf="$STATE_DIR/trackpad.pid"
  [ -f "$pf" ] || return 1
  local p
  p=$(cat "$pf" 2>/dev/null)
  [ -n "$p" ] && kill -0 "$p" 2>/dev/null
}

trackpad_start() {
  local bin="$MODDIR/bin/dp_trackpad"
  if [ ! -x "$bin" ]; then
    log "trackpad: binary not found ($bin)"
    return 1
  fi
  if trackpad_is_running; then
    return 0
  fi
  local tdev
  tdev=$(find_touch_dev)
  if [ -z "$tdev" ]; then
    log "trackpad: touchscreen event device not found"
    return 1
  fi
  nohup "$bin" "$tdev" "$STATE_DIR" "$CFG_FILE" >/dev/null 2>&1 &
  printf '%s\n' "$!" > "$STATE_DIR/trackpad.pid"
  log "trackpad: started on $tdev (pid=$!)"
  return 0
}

trackpad_stop() {
  local pf="$STATE_DIR/trackpad.pid"
  if [ -f "$pf" ]; then
    local p
    p=$(cat "$pf" 2>/dev/null)
    if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then
      kill "$p" 2>/dev/null
      # 等待释放 EVIOCGRAB (最多 0.5 秒)
      local w=0
      while kill -0 "$p" 2>/dev/null && [ "$w" -lt 10 ]; do
        sleep 0.05 2>/dev/null || usleep 50000 2>/dev/null || break
        w=$((w + 1))
      done
      kill -9 "$p" 2>/dev/null
    fi
    rm -f "$pf"
    log "trackpad: stopped"
  fi
  # 双重保险清理任何残余 dp_trackpad 进程
  pkill -x dp_trackpad 2>/dev/null
}

# -------- 手机息屏 (OLED 物理背光归零 + 投屏常亮 + 触控板/直触可用) --------
is_screen_off_active() {
  [ -f "$STATE_DIR/black_active" ]
}

screen_off_enter() {
  local force="${1:-0}"
  if [ "$force" != "1" ] && ! is_dp_connected; then
    log "black: refused (DP not connected)"
    return 1
  fi

  op_lock || return 1
  load_config

  local f="$STATE_DIR/saved_screen.env"
  if [ ! -f "$f" ]; then
    local cur_bl cur_mode cur_touches
    cur_bl=$(cat "$BL_FILE" 2>/dev/null | tr -d '\r')
    case "$cur_bl" in
      ''|*[!0-9]*) cur_bl=1200 ;;
    esac
    if [ "$cur_bl" -lt 200 ]; then
      cur_bl=1200
    fi

    cur_mode=$(settings get system screen_brightness_mode 2>/dev/null | tr -d '\r')
    case "$cur_mode" in
      0|1) ;;
      *) cur_mode=0 ;;
    esac

    cur_touches=$(settings get system show_touches 2>/dev/null | tr -d '\r')
    case "$cur_touches" in
      0|1) ;;
      *) cur_touches=0 ;;
    esac

    {
      printf 'ORIG_BL=%s\n' "$cur_bl"
      printf 'ORIG_BL_MODE=%s\n' "$cur_mode"
      printf 'ORIG_SHOW_TOUCHES=%s\n' "$cur_touches"
    } > "$f"
    log "black: saved ORIG_BL=$cur_bl ORIG_BL_MODE=$cur_mode ORIG_SHOW_TOUCHES=$cur_touches"
  fi

  settings put system screen_brightness_mode 0 >/dev/null 2>&1
  timeout_keep_on

  date +%s > "$STATE_DIR/black_active"

  if [ "$BLACK_TOUCH_MODE" = "trackpad" ]; then
    # 触控板鼠标模式自带硬件鼠标光标，息屏期间暂隐藏小白点
    settings put system show_touches 0 >/dev/null 2>&1
    trackpad_start
  else
    trackpad_stop
    if [ "$SHOW_TOUCHES_IN_BLACK" = "1" ]; then
      touches_cast_on
    fi
  fi

  if [ -w "$BL_FILE" ]; then
    printf '0\n' > "$BL_FILE" 2>/dev/null
  fi

  log "black: ENTERED (OLED backlight=0, mode=$BLACK_TOUCH_MODE)"
  op_unlock
  vibrate_tap 35
  return 0
}

screen_off_exit() {
  local quiet="${1:-0}"
  op_lock || return 1
  load_config

  rm -f "$STATE_DIR/black_active"
  # 优先立即停止触控板并释放触摸屏独占，确保亮屏瞬间触摸可用
  trackpad_stop

  local f="$STATE_DIR/saved_screen.env"
  if [ -f "$f" ]; then
    local ORIG_BL=1200 ORIG_BL_MODE=0 ORIG_SHOW_TOUCHES=0
    . "$f"
    case "$ORIG_BL" in
      ''|*[!0-9]*) ORIG_BL=1200 ;;
    esac
    if [ "$ORIG_BL" -lt 200 ]; then
      ORIG_BL=1200
    fi
    settings put system screen_brightness_mode "$ORIG_BL_MODE" >/dev/null 2>&1
    if is_dp_connected && [ "$SHOW_TOUCHES_IN_BLACK" = "1" ]; then
      touches_cast_on
    elif [ -f "$STATE_DIR/saved_touches.env" ]; then
      touches_cast_restore
    else
      settings put system show_touches "$ORIG_SHOW_TOUCHES" >/dev/null 2>&1
    fi
    if [ -w "$BL_FILE" ]; then
      printf '%s\n' "$ORIG_BL" > "$BL_FILE" 2>/dev/null
    fi
    rm -f "$f"
    log "black: EXITED (restored bl=$ORIG_BL mode=$ORIG_BL_MODE)"
  else
    # 兜底防止背光卡 0
    local cur_bl
    cur_bl=$(cat "$BL_FILE" 2>/dev/null | tr -d '\r')
    if [ "$cur_bl" = "0" ] && [ -w "$BL_FILE" ]; then
      printf '1200\n' > "$BL_FILE" 2>/dev/null
      log "black: fallback restored bl=1200"
    fi
  fi

  # 如果当前未投屏或未开启投屏常亮，同时恢复锁屏超时
  if ! is_dp_connected || [ "$KEEP_AWAKE_CAST" != "1" ]; then
    timeout_restore
  fi

  op_unlock
  [ "$quiet" != "1" ] && vibrate_tap 25
  return 0
}

# -------- HyperOS 4.0 原生平板桌面模式 (零卡开机风险 + 双布局无损备份) --------
pad_get_orig_char() {
  local f="$STATE_DIR/orig_characteristics"
  local orig=""
  if [ -f "$f" ]; then
    orig=$(cat "$f" 2>/dev/null | tr -d '\r\n')
  fi
  if [ -z "$orig" ] || [ "$orig" = "tablet" ]; then
    orig=$(getprop ro.build.characteristics 2>/dev/null | tr -d '\r\n')
  fi
  if [ -z "$orig" ] || [ "$orig" = "tablet" ]; then
    orig="nosdcard"
  fi
  printf '%s\n' "$orig" > "$f"
  printf '%s\n' "$orig"
}

pad_is_floating_dock_present() {
  dumpsys window windows 2>/dev/null | grep -q "Floating Dock"
}

pad_has_phone_db() {
  local f
  for f in "$HOME_DE_DIR/databases"/launcher[0-9]*x[0-9]*.db; do
    [ -f "$f" ] && return 0
  done
  return 1
}

pad_has_pad_db() {
  local f
  for f in "$HOME_DE_DIR/databases"/launcher_rotatable*.db; do
    [ -f "$f" ] && return 0
  done
  return 1
}

file_size_bytes() {
  local sz
  sz=$(wc -c < "$1" 2>/dev/null)
  case "$sz" in ''|*[!0-9]*) sz=0 ;; esac
  printf '%s\n' "$sz"
}

pad_backup_slot() {
  local slot="$1"
  local dst="$HOME_BACKUP_DIR/$slot"
  mkdir -p "$dst/databases" "$dst/shared_prefs" 2>/dev/null

  local main_db="" f
  if [ "$slot" = "phone" ]; then
    for f in "$HOME_DE_DIR/databases"/launcher[0-9]*x[0-9]*.db; do
      [ -f "$f" ] && main_db="$f" && break
    done
  elif [ "$slot" = "pad" ]; then
    for f in "$HOME_DE_DIR/databases"/launcher_rotatable*.db; do
      [ -f "$f" ] && main_db="$f" && break
    done
  fi
  [ -n "$main_db" ] || return 0

  # 防止空库 (4KB 未初始化) 或异常分辨率降格库覆盖已有有效布局备份
  local src_sz dst_sz=0 existing=""
  src_sz=$(file_size_bytes "$main_db")
  for f in "$dst/databases"/launcher*.db; do
    [ -f "$f" ] && existing="$f" && break
  done
  if [ -n "$existing" ]; then
    dst_sz=$(file_size_bytes "$existing")
  fi
  if [ "$src_sz" -lt 8192 ] && [ "$dst_sz" -ge 8192 ]; then
    log "pad: skip backing up tiny $slot db (${src_sz}B < 8KB), keeping existing backup (${dst_sz}B)"
    return 0
  fi

  if [ "$slot" = "phone" ]; then
    local cur_ov
    cur_ov=$(wm size -d 0 2>/dev/null | tr -d '\r' | awk -F': ' '/Override size:/{print $2; exit}')
    if [ -n "$cur_ov" ]; then
      log "pad: skip phone backup while Override size=$cur_ov is active"
      return 0
    fi
    local src_base src_rows=0 dst_base dst_rows=0
    src_base="${main_db##*/}"
    src_rows=$(printf '%s' "$src_base" | sed -n 's/^launcher[0-9][0-9]*x\([0-9][0-9]*\)\.db$/\1/p')
    case "$src_rows" in ''|*[!0-9]*) src_rows=0 ;; esac
    if [ -n "$existing" ]; then
      dst_base="${existing##*/}"
      dst_rows=$(printf '%s' "$dst_base" | sed -n 's/^launcher[0-9][0-9]*x\([0-9][0-9]*\)\.db$/\1/p')
      case "$dst_rows" in ''|*[!0-9]*) dst_rows=0 ;; esac
    fi
    if [ "$src_rows" -gt 0 ] && [ "$src_rows" -lt 6 ] && [ "$dst_rows" -ge 6 ]; then
      log "pad: skip degraded phone db ($src_base), keeping healthy backup ($dst_base)"
      return 0
    fi
  fi

  local copied=0
  if [ "$slot" = "phone" ]; then
    rm -f "$dst/databases"/launcher*.db* 2>/dev/null
    for f in "$HOME_DE_DIR/databases"/launcher[0-9]*x[0-9]*.db*; do
      [ -f "$f" ] || continue
      cp -af "$f" "$dst/databases/" 2>/dev/null
      copied=1
    done
  elif [ "$slot" = "pad" ]; then
    rm -f "$dst/databases"/launcher_rotatable*.db* 2>/dev/null
    for f in "$HOME_DE_DIR/databases"/launcher_rotatable*.db*; do
      [ -f "$f" ] || continue
      cp -af "$f" "$dst/databases/" 2>/dev/null
      copied=1
    done
  fi

  if [ "$copied" = "1" ]; then
    if [ -f "$HOME_DE_DIR/shared_prefs/launcher_sharedpreference.xml" ]; then
      local copy_pref=1
      if [ "$slot" = "phone" ]; then
        local pref_f="$HOME_DE_DIR/shared_prefs/launcher_sharedpreference.xml"
        if grep -qE 'name="desktop_cell_count_in_db">(6x4|4x6)<' "$pref_f" 2>/dev/null; then
          copy_pref=0
        elif grep -qE 'name="pref_key_cell_y" value="[1-5]"' "$pref_f" 2>/dev/null; then
          copy_pref=0
        fi
        if [ "$copy_pref" = "0" ]; then
          log "pad: skip polluted phone shared_prefs backup (keeping clean phone prefs)"
        fi
      fi
      if [ "$copy_pref" = "1" ]; then
        cp -af "$HOME_DE_DIR/shared_prefs/launcher_sharedpreference.xml" "$dst/shared_prefs/" 2>/dev/null
      fi
    fi
    log "pad: backed up $slot launcher layout (${src_sz}B)"
  fi
}

pad_restore_slot() {
  local slot="$1"
  local src="$HOME_BACKUP_DIR/$slot"
  local has_db=0 f
  for f in "$src/databases"/launcher*.db; do
    [ -f "$f" ] && has_db=1 && break
  done
  [ "$has_db" = "1" ] || return 0

  local uid_gid
  uid_gid=$(stat -c "%u:%g" "$HOME_DE_DIR/databases" 2>/dev/null)
  [ -z "$uid_gid" ] && uid_gid="10146:10146"

  rm -f "$HOME_DE_DIR/databases"/launcher*.db* 2>/dev/null
  cp -af "$src/databases"/launcher*.db* "$HOME_DE_DIR/databases/" 2>/dev/null
  chown "$uid_gid" "$HOME_DE_DIR/databases"/launcher*.db* 2>/dev/null
  chmod 0660 "$HOME_DE_DIR/databases"/launcher*.db* 2>/dev/null

  if [ -f "$src/shared_prefs/launcher_sharedpreference.xml" ]; then
    cp -af "$src/shared_prefs/launcher_sharedpreference.xml" "$HOME_DE_DIR/shared_prefs/" 2>/dev/null
    chown "$uid_gid" "$HOME_DE_DIR/shared_prefs/launcher_sharedpreference.xml" 2>/dev/null
    chmod 0600 "$HOME_DE_DIR/shared_prefs/launcher_sharedpreference.xml" 2>/dev/null
  fi

  restorecon -R "$HOME_DE_DIR/databases" "$HOME_DE_DIR/shared_prefs" >/dev/null 2>&1
  log "pad: restored $slot launcher layout (owner=$uid_gid)"
}

pad_sync_layout() {
  local src_slot="$1"
  local dst_slot="$2"
  local sync_bin="$MODDIR/bin/dp_layout_sync"
  if [ ! -x "$sync_bin" ]; then
    log "pad: dp_layout_sync not executable, skipping unified sync"
    return 0
  fi

  local uid_gid
  uid_gid=$(stat -c "%u:%g" "$HOME_DE_DIR/databases" 2>/dev/null)
  [ -z "$uid_gid" ] && uid_gid="10146:10146"

  local src_db="" dst_db="" cols=5 rows=9 f base dim
  mkdir -p "$HOME_BACKUP_DIR/$dst_slot/databases" "$HOME_BACKUP_DIR/$dst_slot/shared_prefs" 2>/dev/null

  if [ "$src_slot" = "phone" ] && [ "$dst_slot" = "pad" ]; then
    for f in "$HOME_BACKUP_DIR/phone/databases"/launcher[0-9]*x[0-9]*.db; do
      [ -f "$f" ] && src_db="$f" && break
    done
    [ -n "$src_db" ] || return 0

    dst_db="$HOME_BACKUP_DIR/pad/databases/launcher_rotatable6x4.db"
    # 若旧平板库因竖屏改名为 4x6，先合并改名为 6x4 以保留用户手动加过的平板小组件
    if [ ! -f "$dst_db" ]; then
      for f in "$HOME_BACKUP_DIR/pad/databases"/launcher_rotatable*.db; do
        [ -f "$f" ] || continue
        mv -f "$f" "$dst_db" 2>/dev/null
        [ -f "${f}-wal" ] && mv -f "${f}-wal" "${dst_db}-wal" 2>/dev/null
        [ -f "${f}-shm" ] && mv -f "${f}-shm" "${dst_db}-shm" 2>/dev/null
        break
      done
    fi
    cols=6
    rows=4
  elif [ "$src_slot" = "pad" ] && [ "$dst_slot" = "phone" ]; then
    for f in "$HOME_BACKUP_DIR/pad/databases"/launcher_rotatable*.db; do
      [ -f "$f" ] && src_db="$f" && break
    done
    [ -n "$src_db" ] || return 0

    for f in "$HOME_BACKUP_DIR/phone/databases"/launcher[0-9]*x[0-9]*.db; do
      [ -f "$f" ] && dst_db="$f" && break
    done
    [ -z "$dst_db" ] && dst_db="$HOME_BACKUP_DIR/phone/databases/launcher5x9.db"

    base="${dst_db##*/}"
    dim=$(printf '%s' "$base" | sed -n 's/^launcher\([0-9][0-9]*x[0-9][0-9]*\)\.db$/\1/p')
    if [ -n "$dim" ]; then
      cols="${dim%x*}"
      rows="${dim#*x}"
    else
      cols=5
      rows=9
    fi
  else
    return 0
  fi

  local out
  if out=$("$sync_bin" "$src_db" "$dst_db" "$cols" "$rows" 2>&1); then
    rm -f "${dst_db}-wal" "${dst_db}-shm" "${dst_db}-journal" 2>/dev/null
    if [ "$dst_slot" = "pad" ]; then
      # 清理任何残余 4x6 副本，并确保 shared_prefs 指向 6x4
      for f in "$HOME_BACKUP_DIR/pad/databases"/launcher_rotatable*.db*; do
        case "$f" in
          "$dst_db") ;;
          *) rm -f "$f" 2>/dev/null ;;
        esac
      done
      if [ -f "$HOME_BACKUP_DIR/pad/shared_prefs/launcher_sharedpreference.xml" ]; then
        sed -i 's/desktop_cell_count_in_db">4x6</desktop_cell_count_in_db">6x4</g' "$HOME_BACKUP_DIR/pad/shared_prefs/launcher_sharedpreference.xml" 2>/dev/null
      fi
    fi
    chown "$uid_gid" "$dst_db" 2>/dev/null
    chmod 0660 "$dst_db" 2>/dev/null
    log "pad: synced layout $src_slot -> $dst_slot ($out)"
  else
    log "pad: layout sync $src_slot -> $dst_slot failed: $out"
  fi
}

pad_display_apply_unlocked() {
  res_save_original

  local of="$STATE_DIR/saved_pad_orient.env"
  if [ ! -f "$of" ]; then
    local o_acc o_urot o_fix o_res
    o_acc=$(settings get system accelerometer_rotation 2>/dev/null | tr -d '\r')
    case "$o_acc" in 0|1) ;; *) o_acc=1 ;; esac
    o_urot=$(settings get system user_rotation 2>/dev/null | tr -d '\r')
    case "$o_urot" in 0|1|2|3) ;; *) o_urot=0 ;; esac
    o_fix=$(wm fixed-to-user-rotation -d 0 2>/dev/null | tr -d '\r')
    case "$o_fix" in enabled|disabled|default|enabled_if_no_auto_rotation) ;; *) o_fix="default" ;; esac
    o_res=$(settings get global force_resizable_activities 2>/dev/null | tr -d '\r')
    case "$o_res" in 0|1) ;; *) o_res=0 ;; esac
    {
      printf 'ORIG_ACCEL_ROT=%s\n' "$o_acc"
      printf 'ORIG_USER_ROT=%s\n' "$o_urot"
      printf 'ORIG_FIXED_ROT=%s\n' "$o_fix"
      printf 'ORIG_FORCE_RESIZE=%s\n' "$o_res"
    } > "$of"
    log "pad: saved orient accel=$o_acc rot=$o_urot fixed=$o_fix resize=$o_res"
  fi

  local lrot="$PAD_LANDSCAPE_ROT"
  case "$lrot" in 1|3) ;; *) lrot=1 ;; esac

  if [ "$PAD_LOCK_LANDSCAPE" = "1" ]; then
    wm user-rotation -d 0 lock "$lrot" >/dev/null 2>&1
    settings put system accelerometer_rotation 0 >/dev/null 2>&1
    settings put system user_rotation "$lrot" >/dev/null 2>&1
  else
    wm user-rotation -d 0 free >/dev/null 2>&1
    settings put system accelerometer_rotation 1 >/dev/null 2>&1
  fi

  if [ "$PAD_FORCE_LANDSCAPE" = "1" ]; then
    wm fixed-to-user-rotation -d 0 enabled >/dev/null 2>&1
    settings put global force_resizable_activities 1 >/dev/null 2>&1
    wm set-multi-window-config --supportsNonResizable 1 --respectsActivityMinWidthHeight -1 >/dev/null 2>&1
  else
    wm fixed-to-user-rotation -d 0 default >/dev/null 2>&1
    wm reset-multi-window-config >/dev/null 2>&1
  fi

  apply_effective_dpi_unlocked
  log "pad: display applied (lock_land=$PAD_LOCK_LANDSCAPE rot=$lrot force_land=$PAD_FORCE_LANDSCAPE scale=$PAD_SCALE dpi=$PAD_DPI)"
}

pad_display_apply() {
  op_lock || return 1
  load_config
  pad_display_apply_unlocked
  op_unlock
}

pad_reload_launcher() {
  local rp
  rp=$(find_resetprop)
  [ -n "$rp" ] || return 1
  op_lock || return 1
  load_config
  [ -f "$STATE_DIR/pad_mode_active" ] || { op_unlock; return 0; }

  local orig_char cur_pid
  orig_char=$(pad_get_orig_char)
  cur_pid=$(pidof com.miui.home 2>/dev/null | awk '{print $1}')

  [ -n "$cur_pid" ] && kill -STOP "$cur_pid" 2>/dev/null

  "$rp" -n ro.build.characteristics tablet >/dev/null 2>&1
  if [ -n "$cur_pid" ]; then
    kill -9 "$cur_pid" 2>/dev/null
  else
    am force-stop com.miui.home >/dev/null 2>&1
  fi
  content query --uri content://com.miui.home.launcher.category/category >/dev/null 2>&1 &

  local i=0 new_pid=""
  while [ "$i" -lt 15 ]; do
    sleep 0.3 2>/dev/null || sleep 1
    i=$((i + 1))
    new_pid=$(pidof com.miui.home 2>/dev/null | awk '{print $1}')
    if [ "$i" -ge 6 ] && [ -n "$new_pid" ] && [ "$new_pid" != "$cur_pid" ] && pad_is_floating_dock_present; then
      break
    fi
  done
  "$rp" -n ro.build.characteristics "$orig_char" >/dev/null 2>&1
  [ -n "$new_pid" ] && printf '%s\n' "$new_pid" > "$STATE_DIR/pad_home_pid"
  log "pad: reloaded launcher (scale=$PAD_SCALE dpi=$PAD_DPI pid=$new_pid)"
  op_unlock
}

pad_display_restore_unlocked() {
  local of="$STATE_DIR/saved_pad_orient.env"
  local ORIG_ACCEL_ROT=1 ORIG_USER_ROT=0 ORIG_FIXED_ROT="default" ORIG_FORCE_RESIZE=0
  if [ -f "$of" ]; then
    . "$of"
    rm -f "$of"
  fi
  wm fixed-to-user-rotation -d 0 "$ORIG_FIXED_ROT" >/dev/null 2>&1
  wm set-ignore-orientation-request -d 0 false >/dev/null 2>&1
  settings put global force_resizable_activities "$ORIG_FORCE_RESIZE" >/dev/null 2>&1
  wm reset-multi-window-config >/dev/null 2>&1
  if [ "$ORIG_ACCEL_ROT" = "1" ]; then
    wm user-rotation -d 0 free >/dev/null 2>&1
    settings put system accelerometer_rotation 1 >/dev/null 2>&1
  else
    wm user-rotation -d 0 lock "$ORIG_USER_ROT" >/dev/null 2>&1
    settings put system accelerometer_rotation 0 >/dev/null 2>&1
    settings put system user_rotation "$ORIG_USER_ROT" >/dev/null 2>&1
  fi
  apply_effective_dpi_unlocked
  log "pad: display restored (accel=$ORIG_ACCEL_ROT rot=$ORIG_USER_ROT fixed=$ORIG_FIXED_ROT)"
}

pad_launcher_enter() {
  local rp
  rp=$(find_resetprop)
  if [ -z "$rp" ]; then
    log "pad: resetprop not found, cannot enable pad launcher"
    return 1
  fi

  op_lock || return 1
  load_config

  # 若当前桌面进程已经处于平板模式 (Floating Dock 存在)，确保横屏锁定与 DPI 缩放生效并更新 PID
  local cur_pid
  cur_pid=$(pidof com.miui.home 2>/dev/null | awk '{print $1}')
  if [ -n "$cur_pid" ] && pad_is_floating_dock_present; then
    printf '%s\n' "$cur_pid" > "$STATE_DIR/pad_home_pid"
    date +%s > "$STATE_DIR/pad_mode_active"
    pad_display_apply_unlocked
    op_unlock
    return 0
  fi

  local orig_char
  orig_char=$(pad_get_orig_char)
  log "pad: entering HyperOS Pad Launcher (orig_char=$orig_char old_pid=$cur_pid)"

  # 1. 先用 SIGSTOP 冻结当前手机桌面，并在修改任何显示参数前保存原始手机布局 (零污染)
  if [ -n "$cur_pid" ]; then
    kill -STOP "$cur_pid" 2>/dev/null
  fi
  pad_backup_slot phone

  # 2. 若开启平板同步手机排列，则单向把手机布局同步到平板库 (绝不改动手机桌面)，再原子换入平板库
  if [ "$PAD_LAYOUT_SYNC" = "1" ]; then
    pad_sync_layout phone pad
  fi
  if ! pad_has_pad_db; then
    pad_restore_slot pad
  fi

  # 3. 标记平板模式并应用横屏锁定、强制横屏与平板 DPI/4:3 分辨率，使平板桌面一步到位初始化
  date +%s > "$STATE_DIR/pad_mode_active"
  if is_dp_connected && [ "$RES_MODE" != "off" ] && [ -n "$CAST_RES" ]; then
    res_save_original
    local cur_ov
    cur_ov=$(wm size -d 0 2>/dev/null | tr -d '\r' | awk -F': ' '/Override size:/{print $2; exit}')
    if [ "$cur_ov" != "$CAST_RES" ]; then
      wm size "$CAST_RES" -d 0 >/dev/null 2>&1
      log "res: applied wm size $CAST_RES -d 0 (for pad enter)"
    fi
    printf '%s:%s\n' "$CAST_RES" "$CAST_DPI" > "$STATE_DIR/res_applied"
  fi
  pad_display_apply_unlocked

  # 4. 在拉起新桌面之前先将 ro.build.characteristics 设为 tablet
  "$rp" -n ro.build.characteristics tablet >/dev/null 2>&1

  # 5. 终止旧桌面进程 (SystemUI 会在 ~80ms 内自动以新环境拉起桌面，再补发 provider 兜底)
  if [ -n "$cur_pid" ]; then
    kill -9 "$cur_pid" 2>/dev/null
  else
    am force-stop com.miui.home >/dev/null 2>&1
  fi
  content query --uri content://com.miui.home.launcher.category/category >/dev/null 2>&1 &

  # 6. 等待新桌面进程完成 Rust + Flutter 平板初始化 (至少 1.8s，最多 4.5s)
  local i=0 new_pid="" dock_ok=0
  while [ "$i" -lt 15 ]; do
    sleep 0.3 2>/dev/null || sleep 1
    i=$((i + 1))
    new_pid=$(pidof com.miui.home 2>/dev/null | awk '{print $1}')
    if [ "$i" -ge 6 ] && [ -n "$new_pid" ] && [ "$new_pid" != "$cur_pid" ] && pad_is_floating_dock_present; then
      dock_ok=1
      break
    fi
  done

  # 7. 立刻还原 ro.build.characteristics 为原生值，保证零全局副作用
  "$rp" -n ro.build.characteristics "$orig_char" >/dev/null 2>&1

  if [ -n "$new_pid" ]; then
    printf '%s\n' "$new_pid" > "$STATE_DIR/pad_home_pid"
  fi
  date +%s > "$STATE_DIR/pad_mode_active"
  log "pad: ENTERED (pid=$new_pid dock_ok=$dock_ok char_restored=$(getprop ro.build.characteristics))"

  op_unlock
  return 0
}

pad_launcher_exit() {
  local rp orig_char
  rp=$(find_resetprop)
  orig_char=$(pad_get_orig_char)

  op_lock || return 1
  load_config

  [ -n "$rp" ] && "$rp" -n ro.build.characteristics "$orig_char" >/dev/null 2>&1

  if ! pad_is_floating_dock_present && [ ! -f "$STATE_DIR/pad_mode_active" ] && ! pad_has_pad_db; then
    rm -f "$STATE_DIR/pad_home_pid" "$STATE_DIR/pad_mode_active"
    op_unlock
    return 0
  fi

  local cur_pid
  cur_pid=$(pidof com.miui.home 2>/dev/null | awk '{print $1}')
  log "pad: exiting Pad Launcher -> restoring untouched phone launcher (old_pid=$cur_pid)"

  # 1. 用 SIGSTOP 冻结当前平板桌面，防止 SystemUI 抢先拉起导致竞态
  if [ -n "$cur_pid" ]; then
    kill -STOP "$cur_pid" 2>/dev/null
  fi

  # 2. 仅备份平板布局，原封不动换回手机桌面备份 (切回手机模式绝不对手机桌面做任何修改)
  pad_backup_slot pad
  pad_restore_slot phone

  rm -f "$STATE_DIR/pad_home_pid" "$STATE_DIR/pad_mode_active"

  # 3. 关键: 必须先还原手机原生分辨率 (1440x3200)、原生 DPI 与原生旋转，等待显示生效后再重启手机桌面，
  #    防止手机桌面在 2400x3200 (4:3) 下启动导致图标异常放大及网格被降格为 5x4/5x5
  res_restore_unlocked
  pad_display_restore_unlocked
  sleep 0.6 2>/dev/null || sleep 1

  # 4. 终止旧桌面进程并在原生分辨率/DPI 下拉起原版手机桌面
  if [ -n "$cur_pid" ]; then
    kill -9 "$cur_pid" 2>/dev/null
  else
    am force-stop com.miui.home >/dev/null 2>&1
  fi
  content query --uri content://com.miui.home.launcher.category/category >/dev/null 2>&1 &
  sleep 1.2 2>/dev/null || sleep 1
  log "pad: EXITED (phone launcher restored cleanly, pid=$(pidof com.miui.home 2>/dev/null | awk '{print $1}'))"

  op_unlock
  return 0
}

# -------- 仅恢复投屏相关状态 (拔线时调用，不破坏常驻平板桌面) --------
restore_cast_only() {
  local quiet="${1:-1}"
  screen_off_exit "$quiet"
  touches_cast_restore
  timeout_restore
  res_restore
  local ext_id
  ext_id=$(get_ext_display_id)
  if [ -n "$ext_id" ]; then
    wm user-rotation -d "$ext_id" free >/dev/null 2>&1
  fi
  rm -f "$STATE_DIR/ext_rot" "$STATE_DIR/phone_rot" "$STATE_DIR/cast_since"
  log "restore_cast_only: done"
}

# -------- 全量安全恢复 (含还原手机桌面) --------
restore_all() {
  local quiet="${1:-1}"
  restore_cast_only "$quiet"
  pad_launcher_exit
  log "restore_all: done"
}
