# 05. 厂商相机 ROS 包修改记录

更新日期：2026-12-24。

在将图传节点迁移为 C++17 并优化双相机（DAVIS346 与 EVK）高帧率、高画质、自动曝光的过程中，除了本仓库 `rtsp_publisher` 自身的代码外，我们还对**两个外部厂商相机 ROS 包**各做了 **1 处精准、可控的最小化修改**。

本文档集中记录所有对外部相机 ROS 包的改动原因、精确位置、备份路径、影响评估及一键还原方法；同时，对应记录也已同步写入各自相机 ROS 包根目录的 `MODIFICATION_LOG.md` 中，方便日后维护、迁移或升级厂商源码时随时查证。

---

## 修改总览表

| 编号 | 相机 | 厂商 ROS 包 | 修改文件（绝对路径） | 原文件备份路径 | 是否需要重新编译 |
| --- | --- | --- | --- | --- | --- |
| 1 | **EVK** | `event_camera_renderer` | `/home/zhu/my_work_space/catkin_ws/src/event_camera_renderer/launch/renderer.launch
  - 新增 `launch/evk_camera_nodelet.launch`（纯相机 A1+A2 Nodelet 零拷贝一键启动，不含图传）` | `/home/zhu/my_work_space/backups/history/renderer.launch.bak` | 否（launch 文件即时生效） |
| 2 | **DAVIS346** | `rpg_dvs_ros` (`davis_ros_driver`) | `/home/zhu/my_work_space/catkin_ws/src/rpg_dvs_ros/davis_ros_driver/src/driver.cpp` | `/home/zhu/my_work_space/backups/history/davis_driver.cpp.bak` | 是（已在 `~/my_work_space/catkin_ws` 下用 `catkin build davis_ros_driver` 编译完成） |

> 说明：除上述两处文件外，本次未改动任何其他厂商驱动或渲染器源码（如 `metavision_driver`、`dvs_renderer`、`dvs_msgs` 等均保持原样）。

---

## 一、EVK 厂商包：`event_camera_renderer`

- **包路径**：`/home/zhu/my_work_space/catkin_ws/src/event_camera_renderer`
- **包内独立记录**：`/home/zhu/my_work_space/catkin_ws/src/event_camera_renderer/MODIFICATION_LOG.md`
- **修改文件**：`launch/renderer.launch`
- **备份文件**：`/home/zhu/my_work_space/backups/history/renderer.launch.bak`

### 1. 修改原因
原 `renderer.launch` 将渲染帧率写死为 `25 fps`，成为 60 fps 低延迟图传的上游瓶颈（25 fps 仅成帧周期就需要 40 ms）。

### 2. 精确改动内容
- 新增 launch 参数 `<arg name="fps" default="60"/>`；
- 将 `<param name="fps" value="25"/>` 改为 `<param name="fps" value="$(arg fps)"/>`。

### 3. 影响与实测结果
- 启动 `~/my_work_space/scripts/start.sh` 或 `roslaunch event_camera_renderer renderer.launch` 时，默认以 **60 fps** 渲染 `/renderer/image_raw`（`1280×720 bgr8`）；
- 若某些场景希望恢复 25 fps 或指定其他帧率，无需再改文件，启动时传参即可：`roslaunch event_camera_renderer renderer.launch fps:=25`；
- **Jetson Orin NX 真机实测**：稳定发布 **60.01 Hz**（周期标准差 0.49 ms），`renderer_node` 仅占单核约 **15.7% CPU**；
- **注意**：如果录制未压缩 `/renderer/image_raw` 的 `rosbag`，60 fps 下磁盘写入速率约为 25 fps 的 2.4 倍（而现有 `~/my_work_space/scripts/record.sh` 录制的是事件流和压缩流，基本不受影响）。

### 4. 一键还原命令
```bash
cp /home/zhu/my_work_space/backups/history/renderer.launch.bak \
   /home/zhu/my_work_space/catkin_ws/src/event_camera_renderer/launch/renderer.launch
```

---

## 二、DAVIS346 厂商包：`rpg_dvs_ros` (`davis_ros_driver`)

- **包路径**：`/home/zhu/my_work_space/catkin_ws/src/rpg_dvs_ros`
- **包内独立记录**：`/home/zhu/my_work_space/catkin_ws/src/rpg_dvs_ros/MODIFICATION_LOG.md`
- **修改文件**：`davis_ros_driver/src/driver.cpp`（第 861 行，`DavisRosDriver::computeNewExposure` 函数内）
- **备份文件**：`/home/zhu/my_work_space/backups/history/davis_driver.cpp.bak`

### 1. 修改原因
DAVIS346 彩色相机在开启自动曝光（`autoexposure_enabled:=true`）时，厂商源码将自动曝光上限硬编码限制在 `25000 μs`（25 ms）。在室内或傍晚弱光环境下，即使把目标亮度 `autoexposure_desired_intensity` 调高到 200，曝光也会被 `clip(..., 10, 25000)` 卡死在 25 ms，导致彩色底图偏暗。

### 2. 精确改动内容
将 `davis_ros_driver/src/driver.cpp` 第 861 行：
```cpp
static constexpr int max_exposure = 25000;
```
修改为：
```cpp
static constexpr int max_exposure = 100000;
```
并在工作空间 `/home/zhu/my_work_space/catkin_ws` 中执行 `catkin build davis_ros_driver` 完成零警告重新编译。

### 3. 影响与实测结果
- **仅影响开启 `autoexposure_enabled:=true` 时的上限**：强光/户外环境下自动曝光仍会自动降到几百至几千微秒（无过曝）；弱光/室内环境下自动曝光可突破 25 ms 最高提升至 **100 ms**（进光量上限扩大 4 倍）；
- 真机实测 `/dvs/exposure` 已可自动调节至 `100000 μs`；
- **副作用说明**：当环境极暗、自动曝光拉满至 100 ms 时，APS 彩色底图本身的物理帧率上限会受曝光时间限制降至约 10 fps（此时事件流仍保持高帧率刷新），快速运动时彩色底图可能略带运动模糊；如需要抑制模糊，可通过减小 `--intensity` 或切换手动曝光控制。

### 4. 一键还原命令
```bash
cp /home/zhu/my_work_space/backups/history/davis_driver.cpp.bak \
   /home/zhu/my_work_space/catkin_ws/src/rpg_dvs_ros/davis_ros_driver/src/driver.cpp
source /opt/ros/noetic/setup.bash
cd /home/zhu/my_work_space/catkin_ws && catkin build davis_ros_driver
```

---

## 三、配套脚本调用参数说明（未修改厂商包，仅在启动时传参）

除了上述两处源码/launch 文件改动外，`~/my_work_space/scripts/test_davis_rtsp.sh` 在启动时通过 ROS 私有参数向厂商节点传入了以下配置（不改动厂商包默认行为）：
- `davis_ros_driver`：`_aps_enabled:=true`、`_autoexposure_enabled:=true`、`_autoexposure_desired_intensity:=75`
- `dvs_renderer`：`_display_method:=red-blue`、`_color:=true`（对应厂商自带的 `davis_color.launch` 配置）

---

## 四、2026-12-29 补充修改：`event_camera_renderer/cmake/ROS1.cmake`

- **修改文件**：`/home/zhu/my_work_space/catkin_ws/src/event_camera_renderer/cmake/ROS1.cmake`
- **原文件备份**：`/home/zhu/my_work_space/backups/history/event_camera_renderer_ROS1.cmake.bak`
- **改动原因与内容**：修复上游 ROS1 漏链 Bug，将 `target_link_libraries(renderer_nodelet ${catkin_LIBRARIES})` 补全为 `target_link_libraries(renderer_nodelet renderer ${catkin_LIBRARIES})`，使 `event_camera_renderer/RendererNodelet` 能正常被 `nodelet manager` 加载（已通过 `catkin build event_camera_renderer` 零警告编译验证）。

---

## 五、2026-12-29 补充修改：`event_camera_renderer` 新增 `fast_time_slice` 极速渲染模式（方案 A1）

- **改动文件**：
  - 新增 `/home/zhu/my_work_space/catkin_ws/src/event_camera_renderer/include/event_camera_renderer/fast_evt3_decoder.h`
  - 修改 `/home/zhu/my_work_space/catkin_ws/src/event_camera_renderer/include/event_camera_renderer/renderer_ros1.h`
  - 修改 `/home/zhu/my_work_space/catkin_ws/src/event_camera_renderer/src/renderer_ros1.cpp`
  - 修改 `/home/zhu/my_work_space/catkin_ws/src/event_camera_renderer/launch/renderer.launch`
- **完整包备份**：`/home/zhu/my_work_space/backups/history/event_camera_renderer_pre_A1A2_20261229.tar.gz`
- **核心效果**：保留原 `time_slice`/`sharp` 兼容，不改动 `/event_camera/events` 原始事件流；通过收包与独立渲染线程解耦、有界队列 + 单帧最新 400 KB 字节预算截断、以及位扫描直接 EVT3 解码，配合 Nodelet 零拷贝将剧烈晃动下最热单线程峰值 CPU 从 **`99.5%`** 降至 **`15.9%`**，`/renderer/image_raw` 稳锁 **`30.0 fps`**（最大时间戳间隔 `33.4 ms`，零掉帧）。
- **一键还原**：解压上述 `event_camera_renderer_pre_A1A2_20261229.tar.gz` 到 `~/my_work_space/catkin_ws/src/` 后执行 `catkin build event_camera_renderer`。

---

## 六、2026-12-29（二）补充修改：滑动时间窗、`dynamic_reconfigure` 与 IMX646 降噪 Bias / 硬件拖尾滤波

1. **`event_camera_renderer`（方案 A 升级）**：
   - 新增 `cfg/FastRenderer.cfg`，更新 `package.xml`、`cmake/ROS1.cmake`、`renderer_ros1.h/cpp`、`renderer.launch`、`evk_camera_nodelet.launch`；
   - 将输出帧率 `fps` 与滑动累积时间窗 `accumulation_time_ms`（默认 `33.0 ms`）彻底解耦，单帧熔断上限 `max_render_bytes` 默认提高至 `1200000`（1.2 MB，`0`=不截断），并接入 `rqt_reconfigure` 实时调参。
2. **`metavision_driver`（方案 B）**：
   - 修改 `src/driver_ros1.cpp`（备份于 `/home/zhu/my_work_space/backups/history/metavision_driver_ros1.cpp.bak`）接出硬件 `trail_filter` / `trail_filter_type` / `trail_filter_threshold` 参数；
   - 新增 `config/imx646_default.bias` 与 `config/imx646_low_noise.bias`（实测静止态噪声带宽从 `23.84 MB/s` 降至 `0.17 MB/s`，叠加 `trail_filter` 降至 `0.13 MB/s`）；
   - 包内同步新建 `metavision_driver/MODIFICATION_LOG.md`。

---

## 七、2026-12-30 补充修改：默认参数收敛与各包改动范围总表

1. **默认参数调整**：
   - `event_camera_renderer`（`cfg/FastRenderer.cfg`、`src/renderer_ros1.cpp`、`launch/renderer.launch`、`launch/evk_camera_nodelet.launch`）：默认滑动累积时间窗 `accumulation_time_ms` 由 `33.0 ms` 调整为 **`15.0 ms`**，大幅提升画面锐利度与跟手度；
   - `evk_camera_nodelet.launch` 与 `rtsp_publisher/launch/evk_nodelet_rtsp.launch`、`scripts/test_evk_rtsp.sh`：默认 `bias_file` 设为 `$(find metavision_driver)/config/imx646_low_noise.bias`（需全 0 原始 Bias 时传 `--raw-bias` 或 `bias_file:=.../imx646_default.bias`）。
2. **全部第三方包改动范围核查（重要）**：
   - **已修改（仅 3 个包）**：`event_camera_renderer`、`metavision_driver`、`rpg_dvs_ros`（均为兼容旧话题与消息格式的局部增强）；
   - **100% 原版未改动**：**`event_camera_msgs`（事件消息格式完全未改）**、`event_camera_codecs`、`event_camera_py`、`nodelet_rosbag`、`catkin_simple`。
