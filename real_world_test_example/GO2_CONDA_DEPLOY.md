# ApexNav GO2 真机部署手册（Conda 版）

这是当前仓库唯一保留的 GO2 真机部署文档。后续请直接以这份文档为准，不再维护额外的 quickstart 版本。

## 0. 这份文档适用什么情况

这份文档面向下面这类部署方式：

- ApexNav 跑在你的主机上，使用本地 `conda` 环境 `apexnav-real`
- GO2 侧负责 ROS Master、定位、相机和底层控制
- 你已经装好了 YOLO / GroundingDINO / SAM 权重
- 你不再使用 Docker

和你同事原来的 `realog_new.md` 相比，这里有 3 个关键区别：

- 当前仓库里没有 `go2_bridge` 包，所以不能直接照抄 `roslaunch go2_bridge go2_system.launch`
- 当前方案全部改成了 `conda + scripts/run_*_real.sh`，不再依赖 Docker 容器和自定义别名 `roson`
- 同事文档里的 `source ～/.bashrc` 有全角波浪号，直接执行会失败，这里已经改成了可直接运行的命令

## 1. 先明确最小输入和 TF 语义

ApexNav 真机最小依赖输入只有 4 类：

- `/apexnav/odom`：机器人中心位姿，消息类型 `nav_msgs/Odometry`
- `/apexnav/sensor_pose`：相机在世界坐标系下的位姿，消息类型 `nav_msgs/Odometry`
- `/camera/color/image_raw`：RGB 图像
- `/camera/aligned_depth_to_color/image_raw`：与 RGB 对齐的深度图，格式支持 `16UC1` 或 `32FC1`

控制输出只有 1 个：

- `/cmd_vel`：`geometry_msgs/Twist`

推荐 TF 语义和你同事文档保持一致：

```text
world -> base_link -> lidar
                  -> camera_link
camera_link -> camera_color_optical_frame
```

这里最容易出错的是：

- `/apexnav/sensor_pose` 必须是相机位姿，不能拿 `base_link` 代替
- 深度图必须和 RGB 对齐
- `camera_color_optical_frame` 必须与深度图对应的 `camera_info` 一致

## 2. 一次性准备

如果你已经创建好了 `apexnav-real`，可以直接从编译开始。

```bash
cd /home/ubt2204/ApexNav
./scripts/setup_conda_real.sh
./scripts/bootstrap_cv_bridge.sh
./scripts/build_catkin_real.sh
./scripts/check_apexnav_real.sh
```

说明：

- `bootstrap_cv_bridge.sh` 会把官方 `vision_opencv` 的 `noetic` 分支克隆到 `src/vision_opencv`，用于本地编译 `cv_bridge`
- `build_catkin_real.sh` 会把编译输出写到 `build_real/`、`devel_real/`、`install_real/`
- 这台机器上 `exploration_node` 存在一个已知最终链接问题，`build_catkin_real.sh` 已经内置了自动重链，不需要你手工处理

## 3. GO2 侧启动

如果你沿用你同事那套 GO2 传感器链路，可以按下面方式在机器狗上启动。注意，这一部分依赖的 `livox_ros_driver2`、`fast_lio`、`realsense2_camera` 都不在当前 ApexNav 仓库里，它们应该存在于 GO2 自己的工作区。

下面示例中的 GO2 IP 用 `192.168.123.18`，请按你的实际机器地址替换。

### 终端 1：在 GO2 上启动 ROS Master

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

cd livox_ws/
source devel/setup.bash
roslaunch livox_ros_driver2 msg_MID360.launch
```

### 终端 3：启动定位

```bash
ssh unitree@192.168.123.18

cd catkin_ws/
source /home/unitree/livox_ws/devel/setup.bash
source devel/setup.bash
roslaunch fast_lio mapping_mid360.launch
```

### 终端 4：启动 RealSense

```bash
ssh unitree@192.168.123.18

cd catkin_ws/
source devel/setup.bash
roslaunch realsense2_camera rs_camera.launch \
  depth_width:=424 depth_height:=240 depth_fps:=6 \
  color_width:=424 color_height:=240 color_fps:=6 \
  align_depth:=true
```

如果你没有沿用这套 GO2 侧配置，也没关系。你只需要保证最终能提供第 1 节列出来的 4 类输入和 `/cmd_vel` 控制接口即可。

## 4. 主机 conda 侧启动

从这一节开始，命令都在你的主机上运行，不再需要 Docker。

下面 4 个主机终端都先执行同样的网络配置：

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME
```

如果主机无法解析 GO2 的名字，可以额外执行：

```bash
echo "192.168.123.18 go2" | sudo tee -a /etc/hosts
```

### 主机终端 1：启动后端 4 个 VLM 服务

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME

./scripts/run_vlm_real.sh
```

补充说明：

- 现在 `run_vlm_real.sh` 会等待 4 个服务都真正就绪，不会再像以前那样“后台进程起完脚本就直接返回”
- 第一次启动 `BLIP2` 时，可能会先下载一个大约 `1.89G` 的模型文件，所以这一步可能需要额外等待几分钟
- 是否真的启动成功，优先看端口和日志，不要只看 `nvidia-smi`
- 你可以用下面命令检查：

```bash
ss -ltnp | egrep ":(12181|12182|12183|12184)\b"
tail -f gdino.log blip2.log sam.log yolo.log
```

### 主机终端 2：可选启动 RViz，仅用于可视化和手动调试

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME

./scripts/run_rviz_real.sh
```

### 主机终端 3：启动核心规划与轨迹跟踪

这里负责：

- 真实话题 remap
- 目标类别发布
- 轨迹生成与 MPC 控制
- 启动 `algorithm_traj.xml`

如果你已经有外部桥接把 GO2 真实话题转成 ApexNav 默认话题，可以直接用默认值。如果没有，就按你真实的话题设置环境变量。

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME

export TARGET_LABEL="chair"
export ODOM_TOPIC=/apexnav/odom
export SENSOR_POSE_TOPIC=/apexnav/sensor_pose
export RGB_TOPIC=/camera/color/image_raw
export DEPTH_TOPIC=/camera/aligned_depth_to_color/image_raw
export CMD_VEL_TOPIC=/cmd_vel

export CAMERA_FX=304.08868408203125
export CAMERA_FY=304.0729675292969
export CAMERA_CX=216.03964233398438
export CAMERA_CY=122.1353988647461

./scripts/run_exploration_real.sh 2>&1 | tee output.log
```

### 主机终端 4：启动感知节点

这里负责：

- VLM 目标检测
- 目标点云提取
- ITM 分数发布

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

## 5. 现在默认会自动开始 VLN 任务

如果你的目标是“程序启动后直接开始 VLN”，那主机侧真正必须启动的是终端 1、3、4：

- `run_vlm_real.sh`：后端 4 个视觉语言模型服务
- `run_exploration_real.sh`：启动 `exploration_node`、`traj_server`、`label_publisher`
- `run_real_perception.sh`：启动 `real_world_test_habitat.py`，负责目标检测、点云和 ITM 分数

`run_rviz_real.sh` 不是任务启动必需项，它现在只负责可视化和手动调试。

现在 `run_exploration_real.sh` 默认会传入：

- `AUTO_START_VLN=true`
- `AUTO_START_DELAY=1.0`

也就是说，在真实模式下，`exploration_node` 会在下面两个条件都满足之后自动开始自主探索：

- 已经收到 odom
- 已经收到感知侧发布的目标置信度阈值

满足后会先进入 `WAIT_TRIGGER`，再等待大约 `1.0` 秒自动转入 `PLAN_TRAJ`，不需要你在 RViz 里再点 `2D Nav Goal`。

所以现在推荐顺序应该是：

1. GO2 侧传感器、定位、相机启动完成
2. 主机侧启动 `run_vlm_real.sh`
3. 主机侧启动 `run_exploration_real.sh`
4. 主机侧启动 `run_real_perception.sh`
5. 等待系统自动进入自主探索
6. 如果你想看可视化，再额外启动 `run_rviz_real.sh`

也就是说，下面这一组就是最小可运行链路：

```bash
# 终端 1
./scripts/run_vlm_real.sh

# 终端 3
./scripts/run_exploration_real.sh

# 终端 4
./scripts/run_real_perception.sh
```

补充说明：

- RViz 现在主要用于可视化，不再是必须的启动触发器
- 如果你仍然想切回原来的手动模式，可以在启动前执行 `export AUTO_START_VLN=false`
- 如果你想让系统多预热一会儿再自动出发，可以改成 `export AUTO_START_DELAY=2.0`
- 如果你在 RViz 里用 `2D Pose Estimate`，对应的是 `/initialpose`
- 当前代码里 `/initialpose` 更像“给一个固定目标点做点到点轨迹规划”
- `/move_base_simple/goal` 仍然保留，主要作为手动调试入口

## 6. 你最需要改的只有两类内容

### 话题名

如果你的 GO2 实际话题不是默认值，就改这些环境变量：

```bash
export ODOM_TOPIC=/go2/odom
export SENSOR_POSE_TOPIC=/go2/front_camera_pose
export RGB_TOPIC=/go2/realsense/color/image_raw
export DEPTH_TOPIC=/go2/realsense/aligned_depth_to_color/image_raw
export CMD_VEL_TOPIC=/go2/cmd_vel
```

### 深度图对应的相机内参

不要手填旧参数，必须读你实际深度图对应的 `camera_info`：

```bash
rostopic echo -n 1 /camera/aligned_depth_to_color/camera_info
```

然后把 `K` 矩阵里的 `fx / fy / cx / cy` 写到：

```bash
export CAMERA_FX=...
export CAMERA_FY=...
export CAMERA_CX=...
export CAMERA_CY=...
```

## 7. 上机前先做 5 个检查

### 检查 1：确认核心话题都存在

```bash
rostopic list | egrep "/apexnav/odom|/apexnav/sensor_pose|/camera/color/image_raw|/camera/aligned_depth_to_color/image_raw|/cmd_vel"
```

### 检查 2：确认里程计和相机位姿真的在跳

```bash
rostopic echo -n 1 /apexnav/odom
rostopic echo -n 1 /apexnav/sensor_pose
```

### 检查 3：确认深度图编码正确

```bash
rostopic echo -n 1 /camera/aligned_depth_to_color/image_raw/encoding
```

### 检查 4：确认 TF 连通

```bash
rosrun tf tf_echo world base_link
rosrun tf tf_echo world camera_color_optical_frame
```

### 检查 5：确认当前环境完整

```bash
./scripts/check_apexnav_real.sh
```

## 8. 常见问题

### 起步就规划失败

大多数时候不是控制器坏了，而是起点附近自由空间还没建出来。常见原因：

- 起步位置附近都是 unknown
- 相机视野太窄，初始自由空间不足
- 规划器把 unknown 当障碍

建议先人工向前挪一点，再开始自动搜索。

### 节点都启动了，但机器人一直不动

先看 `exploration_node` 的日志。

如果一直停在 `No odom || No target confidence threshold.`，说明 odom 或感知侧阈值还没准备好。

如果停在 `Waiting for auto-start...`，说明系统已经起来了，只是在等自动启动延迟结束。

如果你显式设置了 `AUTO_START_VLN=false`，那它会回到旧行为，停在 `Waiting for trigger...`，这时才需要你在 RViz 里点 `2D Nav Goal`。

### 主机终端 4 一启动就退出

最常见的就是下面两类原因：

- 没连上 ROS Master：例如 GO2 侧 `roscore` 还没起，或者这个终端没重新设置 `ROS_MASTER_URI / ROS_IP`
- `apexnav-real` 环境里的 Python 包混装了：最典型的是 `numpy` 和 `opencv-python` 版本不匹配

现在 `./scripts/run_real_perception.sh` 已经加了前置检查，会直接打印中文原因。

如果你想在正式上机前先查环境，直接运行：

```bash
./scripts/check_apexnav_real.sh
```

如果你看到类似下面的报错：

```text
module compiled against ABI version ...
numpy.core.multiarray failed to import
```

说明就是 `numpy/cv2` 冲突。当前仓库要求：

- `numpy==1.23.5`
- `opencv-python==4.6.0.66`

### 看到物体但点云位置不对

优先检查这 3 件事：

- `sensor_pose` 是不是相机位姿，而不是 `base_link`
- 深度图是不是对齐到彩色图
- `fx / fy / cx / cy` 是不是来自当前深度图对应的 `camera_info`

### 规划出来了，但 GO2 不动

这通常不是 ApexNav 本体问题，而是控制桥还没接上。当前仓库不会自动把 `/cmd_vel` 翻译成 GO2 底层运动指令，如果 GO2 侧不直接消费 `/cmd_vel`，你还需要保留外部桥接节点。

## 9. 如果后续迁移到其他机器人

如果以后不再是 GO2，建议按下面顺序迁移：

### 1. 先保住最小输入

只要新平台还能提供下面 4 个输入，ApexNav 就能接：

- `/apexnav/odom`
- `/apexnav/sensor_pose`
- `/camera/color/image_raw`
- `/camera/aligned_depth_to_color/image_raw`

控制侧则需要能接 `/cmd_vel`。

### 2. 先统一 TF 语义，再写桥接

推荐统一成下面这套：

```text
world -> base_link
world -> slam_link
base_link -> lidar
base_link -> camera_link
camera_link -> camera_color_optical_frame
```

### 3. 桥接至少要做两件事

- 里程计桥接：把定位系统输出转成 `/apexnav/odom`
- 相机位姿桥接：把 `world -> camera_color_optical_frame` 转成 `/apexnav/sensor_pose`

### 4. 外参必须重新标定

迁移到新平台时至少要重新测量：

- `base_link -> lidar`
- `base_link -> camera_link`
- 如果定位算法有独立参考系，还要明确 `base_link -> slam_ref`

### 5. 先验证固定点导航，再验证自主搜索

建议按这个顺序验证：

1. 先只启动定位、深度、桥接和 RViz
2. 确认 TF、深度图、机器人模型正常
3. 再启动 `run_exploration_real.sh`
4. 先验证固定点导航
5. 最后再启动 `run_real_perception.sh` 验证目标检测和自主搜索
