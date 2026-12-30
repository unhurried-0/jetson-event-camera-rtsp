#!/usr/bin/env bash
# 一键启动 EVK 相机（A2 Nodelet 零拷贝 + A1 15ms 滑动时间窗极速渲染 + 默认低噪 Bias）+ C++ 低延迟 RTSP 图传
# 按 Ctrl+C 自动清理全部进程。
set -o pipefail

BIND_ADDRESS="192.168.144.108"
PORT="8554"
WIDTH="0"
HEIGHT="0"
FPS="30"
BITRATE="6000000"
MAX_QP="0"
PROFILE="4"
DISPLAY_TYPE="fast_time_slice"
ACCUM_MS="15.0"
MAX_RENDER_BYTES="1200000"
BIAS_MODE="low"
CUSTOM_BIAS_FILE=""
TRAIL_FILTER="false"
TRAIL_TYPE="trail"
TRAIL_THRESHOLD="5000"
VIEW=0
RECONFIG=0

usage() {
  echo "用法: $0 [选项]"
  echo "  图传选项: --bind-address IP | --port 8554 | --width 0 | --height 0 | --fps 30 | --bitrate 6000000 | --max-qp 0 | --profile 4|0"
  echo "  渲染选项: --display-type fast_time_slice|time_slice|sharp | --accum-ms 15.0 | --max-render-bytes 1200000(0=不截断)"
  echo "  芯片降噪: 默认已加载 imx646_low_noise.bias | --raw-bias (切回芯片全0原始偏置) | --bias-file PATH | --trail-filter | --trail-type trail|stc_cut_trail|stc_keep_trail | --trail-threshold 5000"
  echo "  本地调试: --view (打开 rqt_image_view) | --reconfigure (打开 rqt_reconfigure 实时调渲染与 Bias)"
  echo ""
  echo "示例 (默认原生 720p@30fps + 15ms 滑动窗 + 低噪 Bias):"
  echo "  $0 --view --reconfigure"
  echo "示例 (需要采集全 0 原始 Bias 数据集时):"
  echo "  $0 --raw-bias --view"
}

while (( $# )); do
  case "$1" in
    -h|--help)                 usage; exit 0 ;;
    --bind-address)            BIND_ADDRESS="$2"; shift 2 ;;
    --port)                    PORT="$2"; shift 2 ;;
    --width)                   WIDTH="$2"; shift 2 ;;
    --height)                  HEIGHT="$2"; shift 2 ;;
    --fps)                     FPS="$2"; shift 2 ;;
    --bitrate)                 BITRATE="$2"; shift 2 ;;
    --max-qp)                  MAX_QP="$2"; shift 2 ;;
    --profile)                 PROFILE="$2"; shift 2 ;;
    --display-type)            DISPLAY_TYPE="$2"; shift 2 ;;
    --accum-ms)                ACCUM_MS="$2"; shift 2 ;;
    --max-render-bytes)        MAX_RENDER_BYTES="$2"; shift 2 ;;
    --bias-file)               BIAS_MODE="custom"; CUSTOM_BIAS_FILE="$2"; shift 2 ;;
    --low-noise|--low-bias)    BIAS_MODE="low"; shift ;;
    --raw-bias|--default-bias) BIAS_MODE="raw"; shift ;;
    --trail-filter)            TRAIL_FILTER="true"; shift ;;
    --trail-type)              TRAIL_TYPE="$2"; shift 2 ;;
    --trail-threshold)         TRAIL_THRESHOLD="$2"; shift 2 ;;
    --view)                    VIEW=1; shift ;;
    --reconfigure)             RECONFIG=1; shift ;;
    *) echo "未知参数: $1" >&2; usage >&2; exit 2 ;;
  esac
done

source "$HOME/my_work_space/EVK5/env.sh"

DRIVER_PKG_DIR="$(rospack find metavision_driver)"
case "$BIAS_MODE" in
  low)    BIAS_FILE="${DRIVER_PKG_DIR}/config/imx646_low_noise.bias" ;;
  raw)    BIAS_FILE="${DRIVER_PKG_DIR}/config/imx646_default.bias" ;;
  custom) BIAS_FILE="$CUSTOM_BIAS_FILE" ;;
esac

PIDS=()
cleanup() {
  trap - EXIT INT TERM
  echo ""
  echo "[EVK] 正在停止全部节点..."
  for (( i=${#PIDS[@]}-1; i>=0; i-- )); do
    kill -INT -- -"${PIDS[$i]}" 2>/dev/null || true
  done
  sleep 2
  for (( i=${#PIDS[@]}-1; i>=0; i-- )); do
    kill -KILL -- -"${PIDS[$i]}" 2>/dev/null || true
  done
  echo "[EVK] 清理完成。"
}
trap cleanup EXIT INT TERM

detect_display() {
  local disp="${DISPLAY:-}"
  if [[ -z "$disp" ]]; then
    disp=$(who | awk -v u="$USER" '$1==u && $2 ~ /^:[0-9]+$/ {print $2; exit}')
    [[ -z "$disp" && -S /tmp/.X11-unix/X1 ]] && disp=":1"
    [[ -z "$disp" && -S /tmp/.X11-unix/X0 ]] && disp=":0"
  fi
  echo "$disp"
}

detect_xauth() {
  local xauth="${XAUTHORITY:-}"
  if [[ -z "$xauth" ]]; then
    if [[ -f "/run/user/$(id -u)/gdm/Xauthority" ]]; then
      xauth="/run/user/$(id -u)/gdm/Xauthority"
    elif [[ -f "$HOME/.Xauthority" ]]; then
      xauth="$HOME/.Xauthority"
    fi
  fi
  echo "$xauth"
}

open_local_gui() {
  local disp xauth
  disp=$(detect_display)
  xauth=$(detect_xauth)
  if [[ -z "$disp" ]]; then
    echo "警告：未检测到本地图形显示器，跳过 GUI 窗口。" >&2
    return
  fi
  if (( VIEW )); then
    echo "打开本地预览窗口 (DISPLAY=${disp}): /renderer/image_raw"
    DISPLAY="$disp" XAUTHORITY="$xauth" setsid rosrun rqt_image_view rqt_image_view /renderer/image_raw >/dev/null 2>&1 &
    PIDS+=("$!")
  fi
  if (( RECONFIG )); then
    echo "打开本地动态调参窗口 (DISPLAY=${disp}): rqt_reconfigure"
    DISPLAY="$disp" XAUTHORITY="$xauth" setsid rosrun rqt_reconfigure rqt_reconfigure >/dev/null 2>&1 &
    PIDS+=("$!")
  fi
}

if ! timeout 2 rostopic list >/dev/null 2>&1; then
  echo "[EVK] 启动 roscore..."
  setsid roscore >/tmp/evk_test_roscore.log 2>&1 &
  PIDS+=("$!")
  for _ in $(seq 1 20); do
    timeout 2 rostopic list >/dev/null 2>&1 && break
    sleep 0.5
  done
fi

if (( VIEW || RECONFIG )); then
  open_local_gui
fi

echo "[EVK] 启动 A1+A2 Nodelet (${DISPLAY_TYPE}, fps=${FPS}, accum=${ACCUM_MS}ms, max_render=${MAX_RENDER_BYTES}B, bias=$(basename "$BIAS_FILE"), trail=${TRAIL_FILTER}) -> rtsp://${BIND_ADDRESS}:${PORT}/stream=0"
roslaunch rtsp_publisher evk_nodelet_rtsp.launch \
  bind_address:="$BIND_ADDRESS" \
  port:="$PORT" \
  width:="$WIDTH" \
  height:="$HEIGHT" \
  fps:="$FPS" \
  bitrate:="$BITRATE" \
  max_qp:="$MAX_QP" \
  profile:="$PROFILE" \
  display_type:="$DISPLAY_TYPE" \
  accumulation_time_ms:="$ACCUM_MS" \
  max_render_bytes:="$MAX_RENDER_BYTES" \
  bias_file:="$BIAS_FILE" \
  trail_filter:="$TRAIL_FILTER" \
  trail_filter_type:="$TRAIL_TYPE" \
  trail_filter_threshold:="$TRAIL_THRESHOLD"
