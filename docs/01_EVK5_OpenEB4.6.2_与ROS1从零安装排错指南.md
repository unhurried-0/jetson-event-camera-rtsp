# 01. Prophesee EVK5（IMX646）OpenEB 4.6.2 与 ROS1 Noetic 从零安装与踩坑指南

> 适用环境：**NVIDIA Jetson（aarch64）+ Ubuntu 20.04 LTS + ROS1 Noetic**。  
> **核心前提**：OpenEB 5.x 已放弃 Ubuntu 20.04，且 `ros-event-camera` 官方组织最新 `master` 已转向 ROS2。**请务必严格使用 OpenEB `4.6.2` 与锁定 Commit 的 ROS1 包！**

---

## 一、安装基础系统依赖

```bash
sudo apt-get update
sudo apt-get install -y \
  build-essential cmake git pkg-config \
  libusb-1.0-0-dev libboost-all-dev libopencv-dev \
  hdf5-tools libglfw3 libglfw3-dev libgmock-dev \
  python3-h5py python3-catkin-tools \
  ros-noetic-pybind11-catkin \
  libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev libgstrtspserver-1.0-dev
```

---

## 二、编译安装 OpenEB 4.6.2（含 Sensing IMX646 补丁）

> 本仓库已在 `patches/sensing_imx646.diff` 中自带 IMX646 传感器补丁，无需再从第三方网盘寻找。

### 1. 拉取 OpenEB 4.6.2 与 pybind11 v2.6.0（可选独立前缀安装）

```bash
mkdir -p ~/my_work_space/EVK5
cd ~/my_work_space/EVK5

# 拉取 OpenEB 4.6.2（含子模块）
git clone https://github.com/prophesee-ai/openeb.git
cd openeb
git checkout 4.6.2
git submodule update --init --recursive
```

### 2. 应用 IMX646 补丁

假设本总仓库克隆在 `~/jetson-event-camera-rtsp`：
```bash
cd ~/my_work_space/EVK5/openeb
git apply --check ~/jetson-event-camera-rtsp/patches/sensing_imx646.diff
git apply ~/jetson-event-camera-rtsp/patches/sensing_imx646.diff
```

### 3. 编译并安装 OpenEB 4.6.2

**方式 A（推荐，安装到独立前缀 `~/my_work_space/EVK5/install`，不污染系统目录）**：
```bash
cmake -S ~/my_work_space/EVK5/openeb -B ~/my_work_space/EVK5/openeb/build \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX=$HOME/my_work_space/EVK5/install \
  -DCMAKE_PREFIX_PATH=$HOME/my_work_space/EVK5/install \
  -DPython3_EXECUTABLE=/usr/bin/python3 \
  -DBUILD_TESTING=OFF \
  -DUDEV_RULES_SYSTEM_INSTALL=OFF
cmake --build ~/my_work_space/EVK5/openeb/build --config Release -- -j4
cmake --install ~/my_work_space/EVK5/openeb/build
```

**方式 B（安装到系统 `/usr/local`）**：
```bash
cd ~/my_work_space/EVK5/openeb
mkdir -p build && cd build
cmake .. -DBUILD_TESTING=OFF
cmake --build . --config Release -- -j$(nproc)
sudo cmake --build . --target install
```

### 4. 配置环境变量（`env.sh` 或 `~/.bashrc`）

按你的安装前缀二选一：
- **若采用独立前缀 `~/my_work_space/EVK5/install`**：
  ```bash
  export OPENEB_PREFIX="$HOME/my_work_space/EVK5/install"
  export LD_LIBRARY_PATH="$OPENEB_PREFIX/lib:${LD_LIBRARY_PATH:-}"
  export MV_HAL_PLUGIN_PATH="$OPENEB_PREFIX/lib/metavision/hal/plugins"
  export HDF5_PLUGIN_PATH="$OPENEB_PREFIX/lib/hdf5/plugin:${HDF5_PLUGIN_PATH:-}"
  export PATH="$OPENEB_PREFIX/bin:$PATH"
  ```
- **若安装到 `/usr/local`**：
  ```bash
  export LD_LIBRARY_PATH="/usr/local/lib:${LD_LIBRARY_PATH:-}"
  export HDF5_PLUGIN_PATH="/usr/local/lib/hdf5/plugin:${HDF5_PLUGIN_PATH:-}"
  ```

### 5. 配置 USB 相机 udev 权限规则

确保普通用户无需 `sudo` 即可打开 EVK USB3 设备（可复制 OpenEB 源码中的 `hal_psee_plugins/resources/rules/` 下的 `.rules` 文件到 `/etc/udev/rules.d/` 后执行）：
```bash
sudo udevadm control --reload-rules && sudo udevadm trigger
```

---

## 三、拉取并编译 ROS1 工作空间

使用总仓库提供的一键锁定脚本拉取全部源码（包含 `rtsp_publisher`、`prophesee-evk5-optimized-package` 及 4 个锁定精确 Commit 的上游依赖包）：

```bash
cd ~/jetson-event-camera-rtsp
./scripts/fetch_workspace_src.sh ~/my_work_space/catkin_ws/src

source /opt/ros/noetic/setup.bash
cd ~/my_work_space/catkin_ws
catkin config --init --extend /opt/ros/noetic \
  --cmake-args -DCMAKE_BUILD_TYPE=Release -DCATKIN_ENABLE_TESTING=OFF \
  -DPYTHON_EXECUTABLE=/usr/bin/python3 \
  -DMetavisionSDK_DIR=$HOME/my_work_space/EVK5/install/share/cmake/MetavisionSDK
catkin build
source devel/setup.bash
```

> 若 OpenEB 安装在 `/usr/local`，把 `-DMetavisionSDK_DIR` 改为 `/usr/local/share/cmake/MetavisionSDK`（或省略）。

---

## 四、高发踩坑与排错实录

### 坑 1：千万不要执行上游文档里的 `vcs import < xxx.repos`！
上游 `ros-event-camera` 组织在 2024 年底之后将 `.repos` 里的版本写成了 `version: master`（现已转向 ROS2）。一旦执行 `vcs import`，它等价于在每个子包里运行 `git reset --hard origin/master && git clean -fd`，不仅会把所有依赖强制升级成**不兼容 ROS1 的 ROS2 版本**，还会**抹掉你本地的所有修改**！  
**正确做法**：使用本仓库的 `./scripts/fetch_workspace_src.sh`（按精确 Commit SHA 检出）。

### 坑 2：编译 OpenEB 时报 `GMock can't be found`
```text
CMake Error at CMakeLists.txt:239 (message):
  GMock can't be found. Please install 'libgmock-dev' package.
```
**解决**：确认已装 `libgmock-dev`，并在 `cmake` 命令中显式追加：
```bash
-DGMOCK_ROOT=/usr -DGTEST_ROOT=/usr
```

### 坑 3：旧版 OpenEB 4.6.0 升级到 4.6.2 残留库冲突
若机器之前装过 OpenEB 4.6.0，必须彻底清理后再装 4.6.2，否则编译通过但运行时会加载错动态库：
```bash
# 在旧 build 目录执行 sudo make uninstall，然后手动清干净：
sudo rm -rf /usr/local/lib/libmetavision_* \
            /usr/local/share/cmake/MetavisionSDK \
            /usr/local/include/metavision \
            /usr/local/bin/metavision_* \
            /usr/local/share/metavision
```
并检查 `~/.bashrc` 中的 `LD_LIBRARY_PATH` 与 `HDF5_PLUGIN_PATH` 是否仍指向旧目录。

### 坑 4：编译 `nodelet_rosbag` 时 CMake 报 `Could NOT find Threads (missing: Threads_FOUND)`
如果出现该异常，通常是系统工具链头文件损坏或环境错乱：
```bash
sudo apt-get install --reinstall gcc g++ libc6-dev
# 强烈建议重启机器后再执行：
cd ~/my_work_space/catkin_ws && catkin clean --all && catkin build
```
