<div align="right">

简体中文 | [English](./README_EN.md)

</div>

# ApexNav-Sim2Real

ApexNav GO2 真机部署手册。

## 0. 文档适用情况

- ApexNav 运行在主机环境 `apexnav-real`
- GO2 侧负责 ROS Master、定位、相机和底层控制
- 已准备好 YOLO / GroundingDINO / SAM 等模型权重
- 使用 `scripts/run_*_real.sh` 脚本流程，不使用 Docker

## 1. 最小输入与 TF 语义

ApexNav 真机最小输入只有 4 类：

- `/apexnav/odom`：机器人中心位姿，`nav_msgs/Odometry`
- `/apexnav/sensor_pose`：相机在世界坐标系下位姿，`nav_msgs/Odometry`
- `/camera/color/image_raw`：RGB 图像
- `/camera/aligned_depth_to_color/image_raw`：与 RGB 对齐的深度图（`16UC1` 或 `32FC1`）

控制输出：

- `/cmd_vel`：`geometry_msgs/Twist`

推荐 TF 语义：

```text
world -> base_link -> lidar
                  -> camera_link
camera_link -> camera_color_optical_frame
```

最常见错误：

- `/apexnav/sensor_pose` 使用了 `base_link` 位姿，而不是相机位姿
- 深度图与 RGB 未对齐
- `camera_color_optical_frame` 与深度 `camera_info` 不一致

## 2. 一次性准备

如果你已经创建好 `apexnav-real`，可直接从编译开始：

```bash
cd /home/ubt2204/ApexNav
./scripts/setup_conda_real.sh
./scripts/bootstrap_cv_bridge.sh
./scripts/build_catkin_real.sh
./scripts/check_apexnav_real.sh
```

说明：

- `bootstrap_cv_bridge.sh` 会克隆 `vision_opencv` 的 `noetic` 分支到 `src/vision_opencv`
- `build_catkin_real.sh` 输出目录为 `build_real/`、`devel_real/`、`install_real/`
- `build_catkin_real.sh` 已内置 `exploration_node` 的自动重链处理

## 3. GO2 侧启动

在开始 GO2 侧启动前，请先准备好 ApexNav 所需模型权重和依赖仓库，并确保 ApexNav 在 Habitat 仿真器中可以正常运行。

下面示例 GO2 IP 为 `192.168.123.18`，请按实际地址替换。  
`livox_ros_driver2`、`fast_lio`、`realsense2_camera` 不在当前仓库中，应位于 GO2 自身工作区。

### 终端 1：启动 ROS Master

```bash
ssh unitree@192.168.123.18

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=192.168.123.18
unset ROS_HOSTNAME

roscore
```

### 终端 2：启动 Livox 驱动

```bash
ssh unitree@192.168.123.18

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=192.168.123.18
unset ROS_HOSTNAME

cd livox_ws/
source devel/setup.bash
roslaunch livox_ros_driver2 msg_MID360.launch
```

### 终端 3：启动 FAST_LIO 定位

```bash
ssh unitree@192.168.123.18

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=192.168.123.18
unset ROS_HOSTNAME

cd catkin_ws/
source /home/unitree/livox_ws/devel/setup.bash
source devel/setup.bash
roslaunch fast_lio mapping_mid360.launch
```

### 终端 4：启动 RealSense

```bash
ssh unitree@192.168.123.18

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=192.168.123.18
unset ROS_HOSTNAME

cd catkin_ws/
source devel/setup.bash
roslaunch realsense2_camera rs_camera.launch \
  depth_width:=424 depth_height:=240 depth_fps:=20 \
  color_width:=424 color_height:=240 color_fps:=20 \
  align_depth:=true
```

如果要提高分辨率，可改为：

```bash
roslaunch realsense2_camera rs_camera.launch \
  depth_width:=848 depth_height:=480 depth_fps:=30 \
  color_width:=848 color_height:=480 color_fps:=30 \
  align_depth:=true
```

或：

```bash
roslaunch realsense2_camera rs_camera.launch \
  depth_width:=1280 depth_height:=720 depth_fps:=30 \
  color_width:=1280 color_height:=720 color_fps:=30 \
  align_depth:=true
```

## 4. 主机侧启动

所有主机终端先执行下面网络配置：

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME
```

如果主机无法解析 GO2 主机名，可补充：

```bash
echo "192.168.123.18 go2 ubuntu" | sudo tee -a /etc/hosts
```

启动顺序：终端 1、2、4、5 为必须；终端 3（录屏）为可选。

### 主机终端 1：启动后端 4 个 VLM 服务（必须）

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME

./scripts/run_vlm_real.sh
```

### 主机终端 2：启动 GO2 平台桥接（必须）

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME

export INPUT_ODOM_TOPIC=/Odometry
export ODOM_TOPIC=/apexnav/odom
export SENSOR_POSE_TOPIC=/apexnav/sensor_pose
export CMD_VEL_TOPIC=/cmd_vel

export BASE_TO_LIO_X=0.0
export BASE_TO_LIO_Y=0.0
export BASE_TO_LIO_Z=0.0

export BASE_TO_CAMERA_X=0.36
export BASE_TO_CAMERA_Y=0.0
export BASE_TO_CAMERA_Z=0.045
export BASE_TO_CAMERA_ROLL=0.0
export BASE_TO_CAMERA_PITCH=0.35
export BASE_TO_CAMERA_YAW=0.0

export FLATTEN_BASE_ROLL_PITCH=true
export GO2_MAX_WZ=0.8
export GO2_MIN_TURN_WZ=0.35

./scripts/run_go2_platform_bridge_real.sh
```

### 主机终端 3：启动录屏守护（可选）

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME

export DISPLAY=${DISPLAY:-:0}

./scripts/run_record_real.sh
```

### 主机终端 4：启动感知节点（必须）

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME

export ODOM_TOPIC=/apexnav/odom
export SENSOR_POSE_TOPIC=/apexnav/sensor_pose
export RGB_TOPIC=/camera/color/image_raw
export DEPTH_TOPIC=/camera/aligned_depth_to_color/image_raw

./scripts/run_real_perception.sh
```

### 主机终端 5：启动核心规划与轨迹跟踪（必须）

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME

export TARGET_LABEL="storage bin"
export ODOM_TOPIC=/apexnav/odom
export SENSOR_POSE_TOPIC=/apexnav/sensor_pose
export RGB_TOPIC=/camera/color/image_raw
export DEPTH_TOPIC=/apexnav/perception/aligned_depth_to_color/image_raw
export CMD_VEL_TOPIC=/cmd_vel

./scripts/run_exploration_real.sh 2>&1 | tee output.log
```

这一步启动后会默认自动进入任务，不需要手动触发。

## 5. 你最需要改的只有三类内容

### 话题名

默认桥接话题：

```bash
export INPUT_ODOM_TOPIC=/Odometry
export ODOM_TOPIC=/apexnav/odom
export SENSOR_POSE_TOPIC=/apexnav/sensor_pose
export RGB_TOPIC=/camera/color/image_raw
export DEPTH_TOPIC=/camera/aligned_depth_to_color/image_raw
export CMD_VEL_TOPIC=/cmd_vel
```

如果你的平台话题不同，再按实际修改。

### 平台外参

桥接脚本依赖两组外参：

- `BASE_TO_LIO_*`：`base_link -> lio_link`
- `BASE_TO_CAMERA_*`：`base_link -> camera_link`

默认值：

```bash
export BASE_TO_LIO_X=0.0
export BASE_TO_LIO_Y=0.0
export BASE_TO_LIO_Z=0.0

export BASE_TO_CAMERA_X=0.36
export BASE_TO_CAMERA_Y=0.0
export BASE_TO_CAMERA_Z=0.045
```

### 深度图对应相机内参

从实时 `camera_info` 读取，不要手填旧值：

```bash
rostopic echo -n 1 /camera/aligned_depth_to_color/camera_info
```

将 `K` 矩阵中的 `fx / fy / cx / cy` 写入环境变量：

```bash
export CAMERA_FX=...
export CAMERA_FY=...
export CAMERA_CX=...
export CAMERA_CY=...
```

## 6. 上机前先做 6 个检查

### 检查 1：确认 GO2 原始输入在发布

```bash
rostopic hz /Odometry
rostopic hz /camera/color/image_raw
rostopic hz /camera/aligned_depth_to_color/image_raw
```

### 检查 2：确认核心话题存在

```bash
rostopic list | egrep "/apexnav/odom|/apexnav/sensor_pose|/apexnav/perception/aligned_depth_to_color/image_raw|/camera/color/image_raw|/camera/aligned_depth_to_color/image_raw|/cmd_vel"
```

### 检查 3：确认里程计和相机位姿在更新

```bash
rostopic echo -n 1 /apexnav/odom
rostopic echo -n 1 /apexnav/sensor_pose
```

### 检查 4：确认深度图编码

```bash
rostopic echo -n 1 /apexnav/perception/aligned_depth_to_color/image_raw/encoding
```

### 检查 5：确认 TF 连通

```bash
rosrun tf tf_echo world base_link
rosrun tf tf_echo world camera_color_optical_frame
```

### 检查 6：确认环境完整

```bash
./scripts/check_apexnav_real.sh
```

## 9. 如果后续迁移到其他机器人

### 1. 先保住最小输入

只要新平台还能提供下面 4 个输入，ApexNav 就能接：

- `/apexnav/odom`
- `/apexnav/sensor_pose`
- `/camera/color/image_raw`
- `/camera/aligned_depth_to_color/image_raw`

控制侧需要能消费 `/cmd_vel`。

### 2. 先统一 TF 语义，再写桥接

推荐统一为：

```text
world -> base_link
world -> slam_link
base_link -> lidar
base_link -> camera_link
camera_link -> camera_color_optical_frame
```

### 3. 桥接至少做两件事

- 里程计桥接：定位系统输出转成 `/apexnav/odom`
- 相机位姿桥接：`world -> camera_color_optical_frame` 转成 `/apexnav/sensor_pose`

### 4. 外参必须重新标定

迁移到新平台至少重新测量：

- `base_link -> lidar`
- `base_link -> camera_link`
- 若定位算法有独立参考系，还需明确 `base_link -> slam_ref`

### 5. 建议验证顺序

1. 先只启动定位、深度、桥接和 RViz
2. 确认 TF、深度图、机器人模型正常
3. 再启动 `run_exploration_real.sh`
4. 先验证固定点导航
5. 最后启动 `run_real_perception.sh` 验证目标检测和自主搜索
