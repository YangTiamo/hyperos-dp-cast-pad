#!/system/bin/sh
# DP 投屏助手 - 核心守护进程
# 空闲时每 1.5s 仅读 10 字节 sysfs (0% CPU 占用); 投屏时每 0.4s 同步横竖屏、4:3 去黑边与息屏守护

MODDIR="${0%/*}/.."
MODDIR="$(cd "$MODDIR" && pwd)"
. "$MODDIR/scripts/common.sh"

PID_FILE="$STATE_DIR/daemon.pid"

# 单例保护
if [ -f "$PID_FILE" ]; then
  old_pid=$(cat "$PID_FILE" 2>/dev/null)
  if [ -n "$old_pid" ] && [ "$old_pid" != "$$" ] && kill -0 "$old_pid" 2>/dev/null; then
    log "daemon: already running (pid=$old_pid), exit"
    exit 0
  fi
fi
printf '%s\n' "$$" > "$PID_FILE"

trap 'rm -f "$PID_FILE"; exit 0' TERM INT

log "daemon: started (pid=$$)"

WAS_CONNECTED=0
EXT_ID=""
LAST_PHONE_ROT=""
LAST_EXT_ROT=""
LAST_RES_WANTED=""
LAST_DPMS="On"
AUTO_BLACK_DONE=0
CAST_START_TS=0

load_config

while true; do
  # 配置热重载信号
  if [ -f "$STATE_DIR/reload.flag" ]; then
    rm -f "$STATE_DIR/reload.flag"
    load_config
    LAST_PHONE_ROT=""
    LAST_EXT_ROT=""
    LAST_RES_WANTED=""
    log "daemon: config reloaded (ENABLED=$ENABLED PAD_LAUNCHER_MODE=$PAD_LAUNCHER_MODE AUTO_ROTATE=$AUTO_ROTATE RES_MODE=$RES_MODE CAST_RES=$CAST_RES CAST_DPI=$CAST_DPI AUTO_BLACK=$AUTO_BLACK)"
    if [ "$ENABLED" != "1" ]; then
      restore_all 1
      WAS_CONNECTED=0
      EXT_ID=""
    else
      # 若当前正处于平板桌面模式，实时应用横屏锁定、应用强制横屏与平板 DPI 缩放变更
      if [ -f "$STATE_DIR/pad_mode_active" ]; then
        pad_display_apply
      fi
      if [ "$WAS_CONNECTED" = "1" ]; then
      if [ "$KEEP_AWAKE_CAST" = "1" ]; then
        timeout_keep_on
      elif ! is_screen_off_active; then
        timeout_restore
      fi
      # 投屏期间触摸白点开关动态生效 (非息屏触控板模式时常驻白点)
      if is_screen_off_active; then
        if [ "$BLACK_TOUCH_MODE" = "trackpad" ]; then
          settings put system show_touches 0 >/dev/null 2>&1
          trackpad_start
        else
          trackpad_stop
          if [ "$SHOW_TOUCHES_IN_BLACK" = "1" ]; then
            touches_cast_on
          else
            touches_cast_restore
          fi
        fi
      else
        if [ "$SHOW_TOUCHES_IN_BLACK" = "1" ]; then
          touches_cast_on
        else
          touches_cast_restore
        fi
      fi
      fi
    fi
  fi

  if [ "$ENABLED" != "1" ]; then
    sleep 2
    continue
  fi

  if is_dp_connected; then
    DP_NOW=1
  else
    DP_NOW=0
  fi

  # ---- 0a. 外接 DP 断开时，优先立即恢复手机原生分辨率/息屏/白点，再退出平板桌面 ----
  if [ "$DP_NOW" = "0" ]; then
    if [ "$WAS_CONNECTED" = "1" ]; then
      log "daemon: DP disconnected, restoring cast display states first"
      WAS_CONNECTED=0
      EXT_ID=""
      LAST_PHONE_ROT=""
      LAST_EXT_ROT=""
      LAST_RES_WANTED=""
      AUTO_BLACK_DONE=0
      restore_cast_only 1
    elif [ -f "$STATE_DIR/black_active" ] || [ -f "$STATE_DIR/saved_screen.env" ] || [ -f "$STATE_DIR/saved_timeout.env" ] || [ -f "$STATE_DIR/saved_touches.env" ] || [ -f "$STATE_DIR/res_applied" ]; then
      log "daemon: stale cast state detected while disconnected, restoring"
      restore_cast_only 1
    fi
  fi

  # ---- 0b. 小米平板桌面模式守护 (always 常驻 / cast 仅投屏 / off 关闭) ----
  WANT_PAD=0
  if [ "$PAD_LAUNCHER_MODE" = "always" ]; then
    WANT_PAD=1
  elif [ "$PAD_LAUNCHER_MODE" = "cast" ] && [ "$DP_NOW" = "1" ]; then
    WANT_PAD=1
  fi

  if [ "$WANT_PAD" = "1" ]; then
    CUR_HPID=$(pidof com.miui.home 2>/dev/null | awk '{print $1}')
    SAVED_HPID=$(cat "$STATE_DIR/pad_home_pid" 2>/dev/null)
    if [ -z "$SAVED_HPID" ] || [ -z "$CUR_HPID" ] || [ "$CUR_HPID" != "$SAVED_HPID" ]; then
      pad_launcher_enter
    fi
  else
    if [ -f "$STATE_DIR/pad_mode_active" ] || [ -f "$STATE_DIR/pad_home_pid" ]; then
      pad_launcher_exit
    fi
  fi

  if [ "$DP_NOW" = "1" ]; then
    # ---- 外接 DP 已连接 ----
    if [ "$WAS_CONNECTED" = "0" ]; then
      EXT_ID=$(get_ext_display_id)
      if [ -z "$EXT_ID" ]; then
        sleep 0.4 2>/dev/null || sleep 1
        continue
      fi
      WAS_CONNECTED=1
      AUTO_BLACK_DONE=0
      CAST_START_TS=$(date +%s)
      printf '%s\n' "$CAST_START_TS" > "$STATE_DIR/cast_since"
      LAST_PHONE_ROT=""
      LAST_EXT_ROT=""
      LAST_RES_WANTED=""
      LAST_DPMS=$(get_dsi_dpms)
      log "daemon: DP connected (ext_display_id=$EXT_ID mode=$(get_ext_display_mode))"

      if [ "$KEEP_AWAKE_CAST" = "1" ]; then
        timeout_keep_on
      fi
      if [ "$SHOW_TOUCHES_IN_BLACK" = "1" ]; then
        touches_cast_on
      fi
    else
      # 确保 EXT_ID 依然有效 (热重连可能换 ID)
      if [ -z "$EXT_ID" ]; then
        EXT_ID=$(get_ext_display_id)
      fi
    fi

    # 1. 读取手机当前旋转角度 (0/2=竖屏, 1/3=横屏)
    PHONE_ROT=$(get_phone_rotation)
    if [ -n "$PHONE_ROT" ]; then
      if [ "$PHONE_ROT" != "$LAST_PHONE_ROT" ]; then
        LAST_PHONE_ROT="$PHONE_ROT"
        printf '%s\n' "$PHONE_ROT" > "$STATE_DIR/phone_rot"

        IS_LAND=0
        if [ "$PHONE_ROT" = "1" ] || [ "$PHONE_ROT" = "3" ]; then
          IS_LAND=1
        fi

        # 1a. 自动同步外接屏旋转方向
        if [ "$AUTO_ROTATE" = "1" ] && [ -n "$EXT_ID" ]; then
          if [ "$IS_LAND" = "1" ]; then
            TARGET_EXT_ROT="$LANDSCAPE_ROT"
          else
            TARGET_EXT_ROT="$PORTRAIT_ROT"
          fi
          if [ "$TARGET_EXT_ROT" != "$LAST_EXT_ROT" ]; then
            wm user-rotation -d "$EXT_ID" lock "$TARGET_EXT_ROT" >/dev/null 2>&1
            LAST_EXT_ROT="$TARGET_EXT_ROT"
            printf '%s\n' "$TARGET_EXT_ROT" > "$STATE_DIR/ext_rot"
            log "daemon: phone_rot=$PHONE_ROT -> ext_display($EXT_ID) rot=$TARGET_EXT_ROT"
          fi
        fi

        # 1b. 自动切换 4:3 分辨率消除黑边
        WANT_RES="none"
        case "$RES_MODE" in
          always)
            WANT_RES="apply"
            ;;
          landscape)
            if [ "$IS_LAND" = "1" ]; then
              WANT_RES="apply"
            else
              WANT_RES="restore"
            fi
            ;;
          *)
            WANT_RES="restore"
            ;;
        esac

        if [ "$WANT_RES" != "$LAST_RES_WANTED" ]; then
          LAST_RES_WANTED="$WANT_RES"
          if [ "$WANT_RES" = "apply" ]; then
            res_apply "$CAST_RES" "$CAST_DPI"
          else
            res_restore
          fi
        fi
      fi
    fi

    # 2. 插线自动息屏 (可选)
    if [ "$AUTO_BLACK" = "1" ] && [ "$AUTO_BLACK_DONE" = "0" ]; then
      NOW_TS=$(date +%s)
      DELAY="$AUTO_BLACK_DELAY"
      case "$DELAY" in ''|*[!0-9]*) DELAY=3 ;; esac
      if [ $((NOW_TS - CAST_START_TS)) -ge "$DELAY" ]; then
        AUTO_BLACK_DONE=1
        if ! is_screen_off_active; then
          screen_off_enter 0
        fi
      fi
    fi

    # 3. 手机息屏状态守护 (防系统/视频App重写背光 + 电源键唤醒自动亮屏保护)
    CUR_DPMS=$(get_dsi_dpms)
    if is_screen_off_active; then
      if [ "$WAKE_ON_POWER_RESUME" = "1" ] && [ "$LAST_DPMS" != "On" ] && [ "$CUR_DPMS" = "On" ]; then
        log "daemon: DSI resumed ($LAST_DPMS -> On), auto exiting black screen"
        screen_off_exit 0
      elif [ "$CUR_DPMS" = "On" ]; then
        CUR_BL=$(cat "$BL_FILE" 2>/dev/null | tr -d '\r')
        if [ -n "$CUR_BL" ] && [ "$CUR_BL" != "0" ]; then
          printf '0\n' > "$BL_FILE" 2>/dev/null
        fi
        # 确保触控板模式开启时 dp_trackpad 在线
        if [ "$BLACK_TOUCH_MODE" = "trackpad" ] && ! trackpad_is_running; then
          trackpad_start
        fi
      fi
    fi
    LAST_DPMS="$CUR_DPMS"

    sleep 0.4 2>/dev/null || usleep 400000 2>/dev/null || sleep 1
  else
    # ---- 外接 DP 已断开 (状态恢复已在 0a 中完成，此处清理残留 saved_display.env 并休眠) ----
    if [ ! -f "$STATE_DIR/pad_mode_active" ] && [ -f "$STATE_DIR/saved_display.env" ]; then
      restore_cast_only 1
    fi

    sleep 1.5 2>/dev/null || sleep 2
  fi
done
