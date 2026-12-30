# jetson-event-camera-rtsp — Jetson 事件相机（EVK5 & DAVIS346）低延迟硬件 RTSP 图传系统

一套面向 **NVIDIA Jetson（Ubuntu 20.04 + ROS1 Noetic）** 与 **H16 / H16 Pro 无人机图传遥控器（QGroundControl）** 的事件相机机载图传与高速数据采集完整工程方案，同时支持 **Prophesee EVK5/EVK4（IMX646）** 与 **iniVation DAVIS346** 两款事件相机。

---

## 一、系统架构与 3 仓库组织方式

为了保持职责解耦、体积轻量且不重复上传未修改的上游大库，本项目由 **3 个相互配合的公开仓库 + 精确锁定版本的上游依赖** 构成：

| 仓库 / 组件 | 链接 | 职责 |
| --- | --- | --- |
| **1. 本仓库（总项目入口）** | [unhurried-0/jetson-event-camera-rtsp](https://github.com/unhurried-0/jetson-event-camera-rtsp) | 一键启动/录制脚本、依赖版本锁定清单（`.repos` + 拉取脚本）、IMX646 & DAVIS 补丁、完整从零安装排错文档与全参数手册 |
| **2. 通用 Jetson 硬件图传包** | [unhurried-0/rtsp_publisher](https://github.com/unhurried-0/rtsp_publisher) | 纯 C++17、相机无关的 Jetson ROS1→H.264 硬件 RTSP 推流节点（NEON 打包、紧 VBV CBR、同 IP 防双发、每 2 秒分段延迟打印）+ 5 篇 C++/GStreamer/多线程教程 |
| **3. EVK5 优化 ROS1 包** | [unhurried-0/prophesee-evk5-optimized-package](https://github.com/unhurried-0/prophesee-evk5-optimized-package) | 优化后的 `event_camera_renderer`（A1 滑动时间窗极速 EVT3 解码 + A2 Nodelet 零拷贝 + `rqt_reconfigure`）与 `metavision_driver`（硬件 `trail_filter` + IMX646 低噪 `.bias`） |
| **4. DAVIS346 原版驱动** | [uzh-rpg/rpg_dvs_ros](https://github.com/uzh-rpg/rpg_dvs_ros) | 直接拉取官方仓库 + 应用本仓库 `patches/davis_autoexposure_100ms.patch`（1 行改动） |
| **5. 未修改上游依赖（锁定 Commit）** | OpenEB `4.6.2` + `patches/sensing_imx646.diff`、`pybind11 v2.6.0`、`event_camera_msgs/codecs/py`、`nodelet_rosbag`、`catkin_simple` | 通过本仓库 `./scripts/fetch_workspace_src.sh` 按精确 Commit 一键拉取，100% 避开上游 ROS2 升级破坏 ROS1 的陷阱 |

```text
[Prophesee EVK5 (IMX646)]
  DriverNodelet (低噪 Bias / 可选 trail_filter)
        │  Nodelet 同进程零拷贝 (/event_camera/events，原始事件格式 100% 兼容)
        ▼
  RendererNodelet (fast_time_slice, 15ms 滑动窗, 1.2MB 安全熔断, rqt_reconfigure)
        │  /renderer/image_raw (1280×720 bgr8 @ 30fps)
        ▼
  rtsp_publisher (C++17 + NEON BGRx -> nvvidconv NVMM -> nvv4l2h264enc CBR -> multiudpsink sync=false)
        │  UDP RTP (rtsp://192.168.144.108:8554/stream=0)
        ▼
  H16 / H16 Pro 遥控器 (QGroundControl) / VLC / ffplay
```

---

## 二、Jetson Orin NX 实测性能基准（EVK5 原生 `1280×720@30fps`）

| 测试场景 | 原始事件带宽 (`bw in`) | 输出帧率 | `render+ros` | `pack` (NEON) | `enc_rtp` (NVENC) | **机载端总延迟** | 丢帧 / 跳过 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| **静止态**（默认低噪 Bias） | `0.37 ~ 0.49 MB/s` | `30.0 / 30.0` | `3.2 ms` | `0.8 ms` | `5.8 ms` | **`9.8 ms`** | `0 / 0` |
| **中等晃动** | `42 ~ 66 MB/s` | `30.0 / 30.0` | `5.8 ~ 9.5 ms` | `1.0 ms` | `6.1 ms` | **`13.0 ~ 16.8 ms`** | `0 / 0` |
| **极限剧烈晃动** | **`175 ~ 181.66 MB/s`** | **`30.0 / 30.0`** | `13.5 ~ 14.2 ms` | `1.1 ms` | **`6.5 ~ 6.7 ms`** | **`21.2 ~ 21.9 ms`** | **`0 / 0`** |

---

## 三、从零快速重建整个工作空间

1. **克隆本总仓库**：
   ```bash
   git clone https://github.com/unhurried-0/jetson-event-camera-rtsp.git ~/jetson-event-camera-rtsp
   ```
2. **安装相机底层 SDK（按你使用的相机选择）**：
   - 使用 **EVK5 / IMX646**：按 [docs/01_EVK5_OpenEB4.6.2_与ROS1从零安装排错指南.md](./docs/01_EVK5_OpenEB4.6.2_与ROS1从零安装排错指南.md) 安装 OpenEB 4.6.2 并应用 `patches/sensing_imx646.diff`；
   - 使用 **DAVIS346**：按 [docs/02_DAVIS346_驱动安装与自动曝光优化指南.md](./docs/02_DAVIS346_驱动安装与自动曝光优化指南.md) 编译安装 `libcaer`。
3. **一键拉取全部锁定版本的 ROS1 包（含本项目的 2 个子仓库 + 6 个上游包 + 自动打 DAVIS 补丁）**：
   ```bash
   cd ~/jetson-event-camera-rtsp
   ./scripts/fetch_workspace_src.sh ~/my_work_space/catkin_ws/src
   ```
4. **编译并部署一键脚本**：
   ```bash
   source /opt/ros/noetic/setup.bash
   cd ~/my_work_space/catkin_ws
   catkin build
   cp -r ~/jetson-event-camera-rtsp/scripts ~/my_work_space/
   ```

---

## 四、高频启动命令速查

```bash
# 1. EVK5 一键图传（默认 720p@30fps、低噪 Bias、15ms 滑窗、6Mbps CBR）
~/my_work_space/scripts/test_evk_rtsp.sh

# 2. EVK5 图传 + 机载显示器实时预览 + rqt_reconfigure 实时调参（需全 0 原始 Bias 时加 --raw-bias）
~/my_work_space/scripts/test_evk_rtsp.sh --view --reconfigure

# 3. DAVIS346 一键图传（默认原生 346x260@60fps、自动曝光彩色；室内偏暗加 --intensity 110）
~/my_work_space/scripts/test_davis_rtsp.sh --view

# 4. 不用图传、只用 EVK5 相机（A1+A2 Nodelet 零拷贝模式，配合 record.sh 录 rosbag）
roslaunch event_camera_renderer evk_camera_nodelet.launch view:=true
~/my_work_space/scripts/record.sh
```

---

## 五、本仓库目录与文档导航

```text
jetson-event-camera-rtsp/
├── README.md                                        # 项目总览与快速重建入口（本文件）
├── repos/workspace.repos                            # 全部 8 个 ROS1 包的精确 Commit 锁定清单
├── patches/
│   ├── sensing_imx646.diff                          # OpenEB 4.6.2 适配 IMX646 补丁
│   └── davis_autoexposure_100ms.patch               # DAVIS346 自动曝光上限 25ms -> 100ms 补丁
├── scripts/
│   ├── fetch_workspace_src.sh                       # 一键精准拉取全部 ROS1 依赖源码（规避 vcs 陷阱）
│   ├── test_evk_rtsp.sh                             # EVK5 一键 Nodelet + 硬件 RTSP 图传
│   ├── test_davis_rtsp.sh                           # DAVIS346 一键自动曝光彩色 + RTSP 图传
│   ├── start.sh                                     # EVK5 双进程纯相机启动脚本
│   └── record.sh                                    # EVK5 交互式 rosbag 录制脚本
└── docs/
    ├── 00_使用指南与一键脚本说明.md                    # TOP 9 常用命令、全部参数字典与 H16 排错
    ├── 01_EVK5_OpenEB4.6.2_与ROS1从零安装排错指南.md  # OpenEB 4.6.2、补丁、GMock、vcs/Threads 排错
    ├── 02_DAVIS346_驱动安装与自动曝光优化指南.md       # libcaer 编译、rosdep 离线源与自动曝光补丁
    └── 03_厂商相机ROS包修改汇总.md                    # 跨包全部修改记录与还原方法
```

---

## 六、机载本地日常开发与 Git 同步模式

如果你希望机载端修改代码/脚本后能直接 `git push` 同步回这 3 个仓库（无需维护两份副本），推荐采用 **单份源码实时 Git 布局**：
- `~/my_work_space/catkin_ws/src/rtsp_publisher` → 直接挂载 `rtsp_publisher` 仓库；
- `~/my_work_space/catkin_ws/src/prophesee-evk5-optimized-package` → 直接挂载 `prophesee-evk5-optimized-package` 仓库（`catkin build` 原生支持递归识别其中的两个 ROS 包）；
- `~/my_work_space/jetson-event-camera-rtsp` → 存放本总仓库，并将 `~/my_work_space/scripts/` 中的公开脚本软链接指过来（私有脚本留本地不入库）。

详细操作命令、凭据缓存与 VS Code 终端排错见 [docs/00_使用指南与一键脚本说明.md](./docs/00_使用指南与一键脚本说明.md) 第六章。
