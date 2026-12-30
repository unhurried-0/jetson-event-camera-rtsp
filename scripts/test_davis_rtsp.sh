#!/usr/bin/env bash
# 一键启动 DAVIS346 彩色事件相机（默认开启自动曝光与彩色渲染）+ C++ 高清低延迟 RTSP 图传
# 按 Ctrl+C 自动清理全部进程。
set -o pipefail

BIND_ADDRESS="192.168.144.108"
PORT="8554"
WIDTH="0"
HEIGHT="0"
FPS="60"
BITRATE="6000000"
MAX_QP="28"
PROFILE="4"
AUTOEXPOSURE="true"
DESIRED_INTENSITY="75"
COLOR="true"
VIEW=0

usage() {
  echo "用法: $0 [--bind-address IP] [--port 端口] [--width 宽] [--height 高] [--fps 帧率] [--bitrate 码率] [--max-qp 18-35] [--profile 4|0] [--no-autoexposure] [--intensity 0-255] [--mono] [--view]"
  echo "说明: 默认 CBR 6Mbps + High Profile + max_qp=28 + 自动曝光 + 彩色渲染，原生 346x260@60fps 直出"
  echo "示例 (H16 默认): $0"
  echo "示例 (极清测试): $0 --bitrate 16000000 --max-qp 24"
}

while (( $# )); do
  case "$1" in
    -h|--help)         usage; exit 0 ;;
    --bind-address)    BIND_ADDRESS="$2"; shift 2 ;;
    --port)            PORT="$2"; shift 2 ;;
    --width)           WIDTH="$2"; shift 2 ;;
    --height)          HEIGHT="$2"; shift 2 ;;
    --fps)             FPS="$2"; shift 2 ;;
    --bitrate)         BITRATE="$2"; shift 2 ;;
    --max-qp)          MAX_QP="$2"; shift 2 ;;
    --profile)         PROFILE="$2"; shift 2 ;;
    --no-autoexposure) AUTOEXPOSURE="false"; shift ;;
    --intensity)       DESIRED_INTENSITY="$2"; shift 2 ;;
    --mono)            COLOR="false"; shift ;;
    --view)            VIEW=1; shift ;;
    *) echo "未知参数: $1" >&2; usage >&2; exit 2 ;;
  esac
done

source "$HOME/my_work_space/EVK5/env.sh"

PIDS=()
cleanup() {
  trap - EXIT INT TERM
  echo ""
  echo "[DAVIS346] 正在停止全部节点..."
  for (( i=${#PIDS[@]}-1; i>=0; i-- )); do
    kill -INT -- -"${PIDS[$i]}" 2>/dev/null || true
  done
  sleep 2
  for (( i=${#PIDS[@]}-1; i>=0; i-- )); do
    kill -KILL -- -"${PIDS[$i]}" 2>/dev/null || true
  done
  echo "[DAVIS346] 清理完成。"
}
trap cleanup EXIT INT TERM

if ! timeout 2 rostopic list >/dev/null 2>&1; then
  echo "[DAVIS346] 启动 roscore..."
  setsid roscore >/tmp/davis_test_roscore.log 2>&1 &
  PIDS+=("$!")
  for _ in $(seq 1 20); do
    timeout 2 rostopic list >/dev/null 2>&1 && break
    sleep 0.5
  done
fi

echo "[DAVIS346] 启动 davis_ros_driver (autoexposure=${AUTOEXPOSURE}, intensity=${DESIRED_INTENSITY}) 与 dvs_renderer (color=${COLOR})..."
setsid rosrun davis_ros_driver davis_ros_driver \
  _aps_enabled:=true \
  _autoexposure_enabled:="$AUTOEXPOSURE" \
  _autoexposure_desired_intensity:="$DESIRED_INTENSITY" \
  >/tmp/davis_test_driver.log 2>&1 &
PIDS+=("$!")

setsid rosrun dvs_renderer dvs_renderer \
  _display_method:=red-blue \
  _color:="$COLOR" \
  events:=/dvs/events image:=/dvs/image_raw camera_info:=/dvs/camera_info \
  >/tmp/davis_test_renderer.log 2>&1 &
PIDS+=("$!")

open_local_preview() {
  local topic="$1"
  local disp="${DISPLAY:-}"
  if [[ -z "$disp" ]]; then
    disp=$(who | awk -v u="$USER" '$1==u && $2 ~ /^:[0-9]+$/ {print $2; exit}')
    [[ -z "$disp" && -S /tmp/.X11-unix/X1 ]] && disp=":1"
    [[ -z "$disp" && -S /tmp/.X11-unix/X0 ]] && disp=":0"
  fi
  if [[ -z "$disp" ]]; then
    echo "警告：未检测到本地图形显示器，跳过可视化预览。" >&2
    return
  fi
  local xauth="${XAUTHORITY:-}"
  if [[ -z "$xauth" ]]; then
    if [[ -f "/run/user/$(id -u)/gdm/Xauthority" ]]; then
      xauth="/run/user/$(id -u)/gdm/Xauthority"
    elif [[ -f "$HOME/.Xauthority" ]]; then
      xauth="$HOME/.Xauthority"
    fi
  fi
  echo "打开本地显示器预览 (DISPLAY=${disp}): ${topic}"
  DISPLAY="$disp" XAUTHORITY="$xauth" setsid rosrun rqt_image_view rqt_image_view "$topic" >/dev/null 2>&1 &
  PIDS+=("$!")
}

if (( VIEW )); then
  open_local_preview /dvs_rendering
fi

echo "[DAVIS346] 等待 /dvs_rendering 出图..."
for _ in $(seq 1 20); do
  rostopic list 2>/dev/null | grep -Fxq "/dvs_rendering" && break
  sleep 0.5
done

echo "[DAVIS346] 启动 C++ RTSP 图传 -> rtsp://${BIND_ADDRESS}:${PORT}/stream=0 (按 Ctrl+C 停止)"
roslaunch rtsp_publisher davis346_rtsp.launch \
  bind_address:="$BIND_ADDRESS" \
  port:="$PORT" \
  width:="$WIDTH" \
  height:="$HEIGHT" \
  fps:="$FPS" \
  bitrate:="$BITRATE" \
  max_qp:="$MAX_QP" \
  profile:="$PROFILE"
