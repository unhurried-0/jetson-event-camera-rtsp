#!/usr/bin/env bash
# 一键拉取整套机载事件相机 + 硬件图传 ROS1 工作空间源码（精确锁定兼容 ROS1 Noetic 的 Commit）
# 用法: ./scripts/fetch_workspace_src.sh [目标 catkin_ws/src 目录，默认 ~/my_work_space/catkin_ws/src]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TARGET_SRC="${1:-$HOME/my_work_space/catkin_ws/src}"

mkdir -p "$TARGET_SRC"
echo "目标源码目录: $TARGET_SRC"

clone_pinned() {
  local name="$1"
  local url="$2"
  local rev="$3"
  local dest="$TARGET_SRC/$name"
  if [[ -d "$dest" ]]; then
    echo "[跳过] $name 已存在: $dest"
    return
  fi
  echo "[拉取] $name ($rev) <- $url"
  git clone "$url" "$dest"
  if [[ -n "$rev" ]]; then
    git -C "$dest" checkout "$rev"
  fi
}

# 1. 本项目自研与优化仓库
clone_pinned "rtsp_publisher" "https://github.com/unhurried-0/rtsp_publisher.git" "main"
clone_pinned "prophesee-evk5-optimized-package" "https://github.com/unhurried-0/prophesee-evk5-optimized-package.git" "main"

# 2. EVK 其余未修改上游包（精确锁定 ROS1 Noetic 兼容 Commit，切勿使用上游 vcs import！）
clone_pinned "event_camera_msgs"   "https://github.com/ros-event-camera/event_camera_msgs.git"   "65111f9"
clone_pinned "event_camera_codecs" "https://github.com/ros-event-camera/event_camera_codecs.git" "ea16bfa"
clone_pinned "event_camera_py"     "https://github.com/ros-event-camera/event_camera_py.git"     "af175d2"
clone_pinned "nodelet_rosbag"      "https://github.com/berndpfrommer/nodelet_rosbag.git"         "c4f6431"

# 3. DAVIS346 驱动及构建依赖
clone_pinned "rpg_dvs_ros"   "https://github.com/uzh-rpg/rpg_dvs_ros.git"   "b7fce27"
clone_pinned "catkin_simple" "https://github.com/catkin/catkin_simple.git"  "0e62848"

# 4. 可选自动为 DAVIS346 打上 100ms 自动曝光上限补丁
DAVIS_PATCH="$REPO_ROOT/patches/davis_autoexposure_100ms.patch"
if [[ -f "$DAVIS_PATCH" && -d "$TARGET_SRC/rpg_dvs_ros" ]]; then
  if git -C "$TARGET_SRC/rpg_dvs_ros" apply --check "$DAVIS_PATCH" 2>/dev/null; then
    echo "[补丁] 为 rpg_dvs_ros 应用自动曝光上限 100ms 优化..."
    git -C "$TARGET_SRC/rpg_dvs_ros" apply "$DAVIS_PATCH"
  else
    echo "[提示] rpg_dvs_ros 补丁已应用或无需重复应用。"
  fi
fi

echo ""
echo "全部源码拉取完成！接下来请先安装 OpenEB 4.6.2（EVK）或 libcaer（DAVIS346），再执行 catkin build。"
