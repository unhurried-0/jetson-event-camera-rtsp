#!/usr/bin/env bash
# EVK5 事件相机启动脚本
# 功能：启动 ROS Master(若未运行)、Metavision 驱动及渲染器，并管理生命周期

# 注意：不启用 set -u，因为 ROS 环境脚本中常存在未定义变量，启用会导致报错
set -o pipefail

# 默认预览事件图像；--no-view 可用于没有图形桌面的录制。
VIEW_ENABLED=1
DRIVER_ARGS=()
for argument in "$@"; do
    case "$argument" in
        -h|--help)
            echo "用法：$0 [--view|--no-view] [驱动参数...]"
            echo "默认启动事件相机、renderer，并预览 /renderer/image_raw。"
            echo "--no-view：不打开预览窗口。驱动参数示例：serial:=202504030515"
            exit 0 ;;
        --no-view) VIEW_ENABLED=0 ;;
        --view) VIEW_ENABLED=1 ;;
        *) DRIVER_ARGS+=("$argument") ;;
    esac
done

# 2. 加载环境配置
ENV_FILE="${EVK5_ENV_FILE:-$HOME/my_work_space/EVK5/env.sh}"
if [[ ! -f "$ENV_FILE" ]]; then
    echo "错误: 找不到环境配置文件: $ENV_FILE" >&2
    echo "请设置 EVK5_ENV_FILE 环境变量或确保文件存在。" >&2
    exit 1
fi

# 加载已安装的 SDK 和 ROS1 环境。
source "$ENV_FILE" || { echo "错误：加载 EVK5 环境失败。" >&2; exit 1; }

declare -a LAUNCH_PIDS=()
ROSCORE_PID=""

# 退出时只清理本脚本创建的进程组。
cleanup() {
    local original_status=$?
    trap - EXIT INT TERM HUP
    echo ""
    echo "信息: 正在清理启动的进程..."
    
    # 按反序清理本脚本启动的进程组
    # 使用 kill -SIGINT 发送中断信号，允许节点优雅退出
    for (( idx=${#LAUNCH_PIDS[@]}-1 ; idx>=0 ; idx-- )); do
        pid="${LAUNCH_PIDS[$idx]}"
        if [[ -n "$pid" ]] && kill -0 -- "-$pid" 2>/dev/null; then
            # 向进程组发送 SIGINT
            kill -SIGINT -- -"$pid" 2>/dev/null
        fi
    done
    
    # 等待进程退出，最多 10 秒
    local timeout=10
    while [[ $timeout -gt 0 ]]; do
        local all_dead=true
        for pid in "${LAUNCH_PIDS[@]}"; do
            if [[ -n "$pid" ]] && kill -0 -- "-$pid" 2>/dev/null; then
                all_dead=false
                break
            fi
        done
        if [[ "$all_dead" == true ]]; then
            break
        fi
        sleep 1
        ((timeout--))
    done
    
    # 如果 10 秒后仍有进程存活，发送 SIGTERM
    for pid in "${LAUNCH_PIDS[@]}"; do
        if [[ -n "$pid" ]] && kill -0 -- "-$pid" 2>/dev/null; then
            echo "警告: 进程 $pid 未在 10 秒内退出，发送 SIGTERM..."
            kill -TERM -- -"$pid" 2>/dev/null
        fi
    done
    
    # 再等待 2 秒
    sleep 2
    
    # 如果仍有进程存活，强制 SIGKILL
    for pid in "${LAUNCH_PIDS[@]}"; do
        if [[ -n "$pid" ]] && kill -0 -- "-$pid" 2>/dev/null; then
            echo "警告: 进程 $pid 仍未退出，发送 SIGKILL..."
            kill -KILL -- -"$pid" 2>/dev/null
        fi
    done
    
    for pid in "${LAUNCH_PIDS[@]}"; do
        wait "$pid" 2>/dev/null || true
    done

    echo "信息: 清理完成。"
    return "$original_status"
}

# 正常退出和终端信号共用收尾流程。
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP


# 检查并启动 ROS Master。
if ! timeout 2 rostopic list >/dev/null 2>&1; then
    echo "信息: 未检测到运行中的 ROS Master，正在启动 roscore..."
    # 使用独立进程组，以便退出时发送统一的停止信号。
    setsid roscore &
    ROSCORE_PID=$!
    LAUNCH_PIDS+=("$ROSCORE_PID")
    
    # 等待 Master 就绪，最多 20 秒
    echo "信息: 等待 ROS Master 就绪..."
    master_deadline=$((SECONDS + 20))
    while (( SECONDS < master_deadline )); do
        if timeout 2 rostopic list >/dev/null 2>&1; then
            echo "信息: ROS Master 已就绪。"
            break
        fi
        sleep 1
    done
    
    # 如果循环结束仍未就绪，报错退出
    if ! timeout 2 rostopic list >/dev/null 2>&1; then
        echo "错误: 启动 ROS Master 超时 (20秒)。" >&2
        exit 1
    fi
else
    echo "信息: 检测到已运行的 ROS Master，复用现有实例。"
    ROSCORE_PID=""
fi

# 避免同名 ROS 节点把已运行的相机连接替换掉。
existing_nodes=$(timeout 3 rosnode list 2>/dev/null)
for node in /event_camera /renderer; do
    if grep -Fxq "$node" <<< "$existing_nodes"; then
        echo "错误：$node 已在运行，请先结束原来的启动脚本后再启动。" >&2
        exit 1
    fi
done

# 启动业务节点。
# 数组用于存储本脚本启动的进程组 PID (PGID)，以便后续清理
# 注意：setsid 启动的进程，其 PID 即为 PGID

# 启动 Metavision 驱动
# 将脚本接收到的所有额外参数 "$@" 传递给 roslaunch
echo "信息: 启动 metavision_driver..."
setsid roslaunch metavision_driver driver_node.launch "${DRIVER_ARGS[@]}" &
DRIVER_PID=$!
LAUNCH_PIDS+=("$DRIVER_PID")

# 启动 Event Camera Renderer
echo "信息: 启动 event_camera_renderer..."
setsid roslaunch event_camera_renderer renderer.launch &
RENDERER_PID=$!
LAUNCH_PIDS+=("$RENDERER_PID")

# 预览只显示事件图像，不增加录制话题。关闭窗口不会停止采集。
MONITORED_PIDS=("${LAUNCH_PIDS[@]}")
start_view() {
    if [[ -z "${DISPLAY:-}" && -z "${WAYLAND_DISPLAY:-}" ]]; then
        echo "提示：当前终端没有图形显示环境，未打开预览；可在机载电脑桌面终端运行。"
        return 0
    fi
    echo "信息：打开事件图像预览 /renderer/image_raw。"
    setsid rosrun rqt_image_view rqt_image_view /renderer/image_raw &
    LAUNCH_PIDS+=("$!")
}
if (( VIEW_ENABLED )); then
    start_view
fi

echo "信息：事件相机和 renderer 已启动，按 Ctrl+C 停止。"
while true; do
    for pid in "${MONITORED_PIDS[@]}"; do
        if ! kill -0 "$pid" 2>/dev/null; then
            wait "$pid"
            child_status=$?
            echo "错误：受管进程已退出（状态码 $child_status），正在收尾。" >&2
            exit 1
        fi
    done
    sleep 1
done
