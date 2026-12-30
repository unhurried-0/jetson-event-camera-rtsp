#!/usr/bin/env bash
# EVK5 事件相机与渲染器录制脚本
# 功能：交互式控制 rosbag 录制，仅录制 /event_camera/events 和 /renderer/image_raw/compressed
# 依赖：ROS 环境，rosbag，已启动的 master 及对应节点

# 注意：不使用 set -u，因为部分 ROS 环境变量可能未定义
set -o pipefail

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # 恢复默认颜色

# 全局变量
RECORDING_PID=""
RECORDING_GROUP_PID=""
BAG_FILE=""
LOG_FILE=""
OUTPUT_DIR=""
IS_RECORDING=0
ORIGINAL_STTY=""
EXIT_REQUESTED=0
EXIT_STATUS=0

# 帮助信息
show_help() {
    echo "用法: $0 [选项]"
    echo ""
    echo "选项:"
    echo "  -h, --help    显示此帮助信息"
    echo ""
    echo "说明:"
    echo "  此脚本用于录制事件相机原始事件和渲染器压缩图像。"
    echo "  需要预先启动 ROS Master 及相关节点。"
    echo "  交互按键:"
    echo "    s: 开始录制"
    echo "    q: 停止当前录制"
    echo "    c: 退出脚本"
    echo ""
    echo "环境变量:"
    echo "  EVK5_ENV_FILE: ROS 环境文件路径 (默认: \$HOME/my_work_space/EVK5/env.sh)"
    echo "  EVK5_DATA_ROOT: 数据保存根目录 (默认: \$HOME)"
}

# 解析参数
if [[ "$1" == "--help" || "$1" == "-h" ]]; then
    show_help
    exit 0
fi

# 加载 ROS 环境
ENV_FILE="${EVK5_ENV_FILE:-$HOME/my_work_space/EVK5/env.sh}"
if [[ ! -f "$ENV_FILE" ]]; then
    echo -e "${RED}错误: 找不到环境文件 $ENV_FILE${NC}"
    echo "请设置 EVK5_ENV_FILE 或确保文件存在。"
    exit 1
fi

# 加载失败时停止，保留实际错误信息。
source "$ENV_FILE" || { echo "错误：加载 EVK5 环境失败。" >&2; exit 1; }

# 检查是否连接到 ROS Master
if ! timeout 3 rostopic list >/dev/null 2>&1; then
    echo -e "${RED}错误: 无法连接到 ROS Master。${NC}"
    echo "请确保 roscore 已启动，且 ROS_MASTER_URI 设置正确。"
    exit 1
fi

# 检查必要话题是否存在
TOPIC_EVENTS="/event_camera/events"
TOPIC_IMAGE="/renderer/image_raw/compressed"

echo -e "${BLUE}正在检查 ROS 话题...${NC}"
TOPICS=$(timeout 3 rostopic list 2>/dev/null)

if ! echo "$TOPICS" | grep -Fxq "$TOPIC_EVENTS"; then
    echo -e "${RED}错误: 话题 ${TOPIC_EVENTS} 不存在。${NC}"
    echo "请确保事件相机驱动节点已启动。"
    exit 1
fi

if ! echo "$TOPICS" | grep -Fxq "$TOPIC_IMAGE"; then
    echo -e "${RED}错误: 话题 ${TOPIC_IMAGE} 不存在。${NC}"
    echo "请确保渲染器节点已启动。"
    exit 1
fi

echo -e "${GREEN}话题检查通过。${NC}"

# 检查 TTY
if [[ ! -t 0 ]]; then
    echo -e "${RED}错误: 此脚本必须在交互式终端中运行。${NC}"
    exit 1
fi

# 保存原始 stty 设置
ORIGINAL_STTY=$(stty -g)

# 停止后等待 rosbag 写完索引，不强制结束录制进程。
stop_recording() {
    [[ $IS_RECORDING -eq 1 ]] || return 0
    # 收尾期间忽略重复中断，等待 bag 索引写完。
    trap '' INT TERM HUP
    echo -e "\n${YELLOW}正在停止录制...${NC}"
    
    # 发送 SIGINT 给进程组
    kill -INT -- -"$RECORDING_GROUP_PID" 2>/dev/null
    
    # 等待进程结束
    wait "$RECORDING_PID" 2>/dev/null
    
    IS_RECORDING=0
    RECORDING_PID=""
    RECORDING_GROUP_PID=""
    
    # 检查文件是否存在且非空
    if [[ -f "$BAG_FILE" ]]; then
        SIZE=$(stat -c%s "$BAG_FILE" 2>/dev/null || echo 0)
        if [[ $SIZE -gt 0 ]]; then
            echo -e "${GREEN}录制完成: $BAG_FILE (${SIZE} bytes)${NC}"
        else
            echo -e "${RED}警告: 录制文件为空。${NC}"
        fi
    else
        echo -e "${RED}错误: 录制文件未生成。${NC}"
    fi
    install_signal_handlers
}

# 信号处理只设置退出标记，待 read 返回后再执行文件收尾。
install_signal_handlers() {
    trap 'EXIT_STATUS=130; EXIT_REQUESTED=1' INT
    trap 'EXIT_STATUS=143; EXIT_REQUESTED=1' TERM
    trap 'EXIT_STATUS=129; EXIT_REQUESTED=1' HUP
}

# 退出时先完成录制，再恢复完整的终端设置。
cleanup() {
    local original_status=$?
    trap - EXIT
    trap '' INT TERM HUP
    stop_recording
    [[ -z "$ORIGINAL_STTY" ]] || stty "$ORIGINAL_STTY" 2>/dev/null
    printf '\n'
    return "$original_status"
}
trap cleanup EXIT
install_signal_handlers

# 初始化输出目录
DATA_ROOT="${EVK5_DATA_ROOT:-$HOME}"
TIMESTAMP=$(date +"%Y%m%d_%H%M%S_%N")
OUTPUT_DIR="${DATA_ROOT}/event_data_${TIMESTAMP}"

mkdir -p "$OUTPUT_DIR"
if [[ $? -ne 0 ]]; then
    echo -e "${RED}错误: 无法创建输出目录 $OUTPUT_DIR${NC}"
    exit 1
fi

echo -e "${GREEN}数据将保存至: $OUTPUT_DIR${NC}"

# 每秒更新一次状态，录制时显示正在写入的 .active 文件大小。
LAST_STATUS_SECOND=-1
show_status() {
    [[ $SECONDS -ne $LAST_STATUS_SECOND ]] || return 0
    LAST_STATUS_SECOND=$SECONDS
    if [[ $IS_RECORDING -eq 1 ]]; then
        local active_file="$BAG_FILE"
        [[ ! -f "$BAG_FILE.active" ]] || active_file="$BAG_FILE.active"
        local size="0"
        [[ ! -f "$active_file" ]] || size=$(du -h "$active_file" | cut -f1)
        printf '\r\033[K[录制中] 时长 %ss | 大小 %s | q 停止，c 退出' "$((SECONDS-START_SECOND))" "$size"
    else
        printf '\r\033[K[空闲] s 开始录制，c 退出'
    fi
}

# 主循环
echo -e "${BLUE}录制控制器已启动。${NC}"
stty -echo -icanon min 1 time 0
show_status

while (( ! EXIT_REQUESTED )); do
    # 读取单个字符，不显示，超时 0.2 秒以便更新状态
    if read -rn1 -t 0.2 key; then
        case "$key" in
            s|S)
                if [[ $IS_RECORDING -eq 0 ]]; then
                    # 生成文件名
                    NANO_TS=$(date +"%Y%m%d_%H%M%S_%N")
                    BAG_FILE="${OUTPUT_DIR}/record_${NANO_TS}.bag"
                    LOG_FILE="${OUTPUT_DIR}/record_${NANO_TS}.log"
                    
                    echo -e "\n${BLUE}开始录制: $BAG_FILE${NC}"
                    
                    # 使用 setsid 启动 rosbag，以便可以杀死整个进程组
                    # 数组传参，避免 eval
                    setsid rosbag record -O "$BAG_FILE" "$TOPIC_EVENTS" "$TOPIC_IMAGE" > "$LOG_FILE" 2>&1 &
                    
                    # 获取子进程 PID
                    RECORDING_PID=$!
                    # 获取进程组 ID (通常与 PID 相同，因为 setsid)
                    RECORDING_GROUP_PID=$RECORDING_PID
                    
                    IS_RECORDING=1
                    START_SECOND=$SECONDS
                    LAST_STATUS_SECOND=-1
                    show_status
                else
                    echo -e "\n${YELLOW}警告: 已在录制中。${NC}"
                    show_status
                fi
                ;;
            q|Q)
                if [[ $IS_RECORDING -eq 1 ]]; then
                    stop_recording
                    LAST_STATUS_SECOND=-1
                    show_status
                else
                    echo -e "\n${YELLOW}警告: 当前未在录制。${NC}"
                    show_status
                fi
                ;;
            c|C)
                echo -e "\n${BLUE}正在退出...${NC}"
                # 退出循环，trap 会处理清理
                break
                ;;
            *)
                # 忽略其他按键。
                show_status
                ;;
        esac
    else
        # 超时，刷新状态
        show_status
    fi
    
    # 检测后台 rosbag 是否意外退出
    if [[ $IS_RECORDING -eq 1 && -n "$RECORDING_PID" ]]; then
        if ! kill -0 "$RECORDING_PID" 2>/dev/null; then
            echo -e "\n${RED}错误: 录制进程意外终止。${NC}"
            wait "$RECORDING_PID" 2>/dev/null
            echo "详细日志：$LOG_FILE"
            LAST_STATUS_SECOND=-1
            IS_RECORDING=0
            RECORDING_PID=""
            RECORDING_GROUP_PID=""
            show_status
        fi
    fi
done

# 正常退出
exit "$EXIT_STATUS"
