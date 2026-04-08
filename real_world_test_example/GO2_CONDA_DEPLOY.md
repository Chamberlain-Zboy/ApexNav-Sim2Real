# ApexNav GO2 真机部署手册（Conda 版）

这是当前仓库唯一保留的 GO2 真机部署文档。后续请直接以这份文档为准，不再维护额外的 quickstart 版本。

## 0. 这份文档适用什么情况

这份文档面向下面这类部署方式：

- ApexNav 跑在你的主机上，使用本地 `conda` 环境 `apexnav-real`
- GO2 侧负责 ROS Master、定位、相机和底层控制
- 你已经装好了 YOLO / GroundingDINO / SAM 权重
- 你不再使用 Docker

和你同事原来的 `realog_new.md` 相比，这里有 4 个关键区别：

- 当前仓库内置了 `scripts/go2_fastlio_bridge.py` 和 `scripts/run_go2_platform_bridge_real.sh`，可以直接把 `FAST_LIO` 的 `/Odometry` 桥到 ApexNav 需要的 `/apexnav/odom` 和 `/apexnav/sensor_pose`
- `/cmd_vel -> GO2` 底层控制仍然复用 `/home/ubt2204/catkin_ws` 里已经编译好的 `go2_control_bridge`，但启动已经收口到 `scripts/run_go2_platform_bridge_real.sh`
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

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=192.168.123.18
unset ROS_HOSTNAME

cd livox_ws/
source devel/setup.bash
roslaunch livox_ros_driver2 msg_MID360.launch
```

### 终端 3：启动定位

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

上面这组 `424x240 @ 6fps` 是当前默认推荐的低负载稳定档，适合先把真机链路跑稳。

如果你后面想稍微提一点画质和流畅度，再试这组：

```bash
roslaunch realsense2_camera rs_camera.launch \
  depth_width:=848 depth_height:=480 depth_fps:=30 \
  color_width:=848 color_height:=480 color_fps:=30 \
  align_depth:=true
```

如果你确认 GO2 侧 USB 带宽、算力和整机稳定性都扛得住，再试更高档位：

```bash
roslaunch realsense2_camera rs_camera.launch \
  depth_width:=1280 depth_height:=720 depth_fps:=30 \
  color_width:=1280 color_height:=720 color_fps:=30 \
  align_depth:=true
```

注意：

- 现在主机终端 3 的 `run_exploration_real.sh` 已经会自动读取当前 `camera_info`，所以分辨率切换后一般不需要你再手填内参
- 帧率主要由 GO2 侧这条 `rs_camera.launch` 命令决定；如果你还是看到约 `6 Hz`，说明 GO2 侧 RealSense 终端还没按新的参数重启
- 如果你想手工核对，仍然可以用下面命令读取：

```bash
rostopic echo -n 1 /camera/aligned_depth_to_color/camera_info
```

- 只要 `/camera/aligned_depth_to_color/camera_info` 是新的分辨率，主机终端 3 重启后就会自动吃到新的 `fx / fy / cx / cy`

如果你没有沿用这套 GO2 侧配置，也没关系。你只需要保证最终能提供第 1 节列出来的 4 类输入和 `/cmd_vel` 控制接口即可。

## 4. 主机 conda 侧启动

从这一节开始，命令都在你的主机上运行，不再需要 Docker。

下面所有主机终端都先执行同样的网络配置：

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME
```

如果主机无法解析 GO2 的名字或主机名 `ubuntu`，可以额外执行：

```bash
echo "192.168.123.18 go2 ubuntu" | sudo tee -a /etc/hosts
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

### 主机终端 2：启动 GO2 平台桥接

这里是现在真机流程里最关键的一步，负责三件事：

- 把 GO2 的 `FAST_LIO /Odometry` 转成 ApexNav 需要的 `/apexnav/odom`
- 结合 `camera_link -> camera_color_optical_frame` 的 TF，发布 `/apexnav/sensor_pose`
- 如果 `/home/ubt2204/catkin_ws` 里的 `go2_control_bridge` 可执行文件存在，还会一并启动 `/cmd_vel -> GO2` 控制桥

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

补充说明：

- 这一步起来后，`/apexnav/odom` 和 `/apexnav/sensor_pose` 应该都能到约 `10 Hz`
- 当前这台 GO2 实测需要给 `base_link -> camera_link` 补一个前俯角，`BASE_TO_CAMERA_PITCH=0.35` 后建图才会把视野里的障碍点正确落到可用高度区间
- `FLATTEN_BASE_ROLL_PITCH=true` 会把桥接输出的 `base_link` 保持为近似水平参考系，更适合 2D 规划和真机初始建图
- 当前默认把 GO2 的角速度上限提高到 `GO2_MAX_WZ=0.8`，并额外设置 `GO2_MIN_TURN_WZ=0.35`，避免角速度太小时机器狗只晃身体不真正迈腿转向
- 默认会尝试启动 `go2_control_bridge`，它的日志写到 `/home/ubt2204/ApexNav/go2_control_bridge.log`
- 如果你第一次只想做“静态验证，不让 GO2 真动”，可以在启动前先执行：

```bash
export GO2_CONTROL_ENABLED=false
```

### 主机终端 2.5：先启动自动录制守护（可选，但建议录真机时都开）

这里负责：

- 提前启动一个专门录建图画面的 RViz 窗口
- 等待主机终端 3 的自动触发
- 把 `detected_image` 和建图视频分别保存到 `/home/ubt2204/ApexNav/videos/real/`

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME

export DISPLAY=${DISPLAY:-:0}

./scripts/run_record_real.sh
```

补充说明：

- 这一步会常驻等待，不会立刻开始录；真正的开始时机是主机终端 3 启动 `run_exploration_real.sh`
- `run_record_real.sh` 会额外拉起一个专门的 RViz 建图录制窗口；你自己调试用的 `run_rviz_real.sh` 仍然可以单独再开
- `detected_image` 视频直接录的是 `/detector/detect_img`，内容和 RViz 里的 `detected_image` 面板一致
- 默认输出目录是 `/home/ubt2204/ApexNav/videos/real/`
- 默认文件名会带启动时间、终端 3 的 shell pid 和目标类别，例如：

```text
20260407_183000_12345_chair_detected_image.mp4
20260407_183000_12345_chair_map.mp4
```

- 如果当前终端没有图形桌面环境，先手工确认 `DISPLAY` 和 `XAUTHORITY` 是可用的；否则地图录制窗口起不来

### 主机终端 3：启动核心规划与轨迹跟踪

这里负责：

- 目标类别发布
- 轨迹生成与 MPC 控制
- 启动 `algorithm_traj.xml`

这一步默认依赖主机终端 2 已经把：

- `/Odometry -> /apexnav/odom`
- `world -> camera_color_optical_frame -> /apexnav/sensor_pose`
- `/cmd_vel -> GO2`

这几条链路打通。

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

补充说明：

- `run_exploration_real.sh` 现在默认会从 `/camera/aligned_depth_to_color/camera_info` 自动读取当前分辨率对应的 `fx / fy / cx / cy`
- 终端 3 现在默认不再直接吃 GO2 远端的 raw depth，而是默认使用主机本地桥接后的 `/apexnav/perception/aligned_depth_to_color/image_raw`
- 所以启动顺序上，建议先启动主机终端 4，再启动主机终端 3；否则终端 3 会因为等不到本地 depth 桥而直接退出
- 所以你在 GO2 侧切换分辨率之后，只要重新启动主机终端 3，就会自动同步新内参
- 如果当前相机宽度 `>= 1280`，终端 3 现在还会自动把 `map_ros/skip_pixel` 调到 `2`，这样可以保住建图和规划刷新率，不会影响 RViz 里看到的 RGB 清晰度
- 如果你已经提前启动了 `run_record_real.sh`，终端 3 现在会自动通知录制守护开始录 `detected_image` 和建图视频；终端 3 退出后也会自动收尾
- 真机模式下，深度图和 `/apexnav/sensor_pose` 的同步窗口现在默认放宽到 `0.20s`，这是为了适配 GO2 上相机与 FAST_LIO 的真实时间戳抖动；否则会出现“RViz 没地图、frontier 一直空”的情况
- 真机模式下，建图现在默认按 `camera_height_from_floor=0.32m` 从相机高度反推地面，再用 `FILTER_MIN_HEIGHT=0.05`、`FILTER_MAX_HEIGHT=1.5` 做障碍高度筛选；frontier 条件也放宽成 `cluster_min=2`、`min_contain_unknown=8`
- 真机模式下，目标接近模式默认要求 `OBJECT_MIN_OBSERVATION_NUM=1`，并且 `MIN_OBJECT_CAMERA_PITCH=0.0`，不会再因为前视相机俯仰角不够而直接丢掉目标点云
- 如果你看到 `MapROS Filter` 里 `height_kept=0` 且 `under_ground` 几乎等于 `voxel`，优先回到主机终端 2 检查 `BASE_TO_CAMERA_PITCH=0.35` 和 `FLATTEN_BASE_ROLL_PITCH=true` 是否已经生效
- 如果你想关掉自动读取，再手工指定内参，可以显式执行：

```bash
export AUTO_CAMERA_INTRINSICS=false
export CAMERA_FX=...
export CAMERA_FY=...
export CAMERA_CX=...
export CAMERA_CY=...
```

如果你想手工覆盖深度采样步长，也可以显式设置：

```bash
export MAP_SKIP_PIXEL=1
```

如果你想手工覆盖真机建图过滤参数，也可以显式设置：

```bash
export FILTER_MIN_HEIGHT=0.05
export FILTER_MAX_HEIGHT=1.5
export USE_CAMERA_HEIGHT_FLOOR=true
export CAMERA_HEIGHT_FROM_FLOOR=0.32
export FRONTIER_CLUSTER_MIN=2
export FRONTIER_MIN_CONTAIN_UNKNOWN=8
```

如果你想手工覆盖目标接近模式阈值，也可以显式设置：

```bash
export OBJECT_MIN_OBSERVATION_NUM=1
export MIN_OBJECT_CAMERA_PITCH=0.0
```

如果你这次不想让终端 3 自动触发录像，也可以显式关闭：

```bash
export REAL_RECORD_TRIGGER_ENABLED=false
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

补充说明：

- 终端 4 现在默认会把 `BLIP2` 的 ITM 推理限到约 `2 Hz`，这样能明显减轻 GPU 争抢，让检测框刷新更稳
- 高分辨率下，感知节点会自动对目标 mask 点云做抽样，减少大目标时的卡顿和 ROS 消息体积
- 终端 4 现在默认会把 `/detector/confidence_threshold` 设为 `0.5`，和原始项目逻辑保持一致
- 感知节点会周期性打印 `detect: target=... hits=... scores=[...]`，规划侧会打印 `[MapROS Object] ...`；后面如果还想排查目标接近问题，优先看这两类日志
- 如果你想继续压榨刷新率，可以再试这组环境变量：

```bash
export VALUE_MIN_INTERVAL=0.7
export MAX_OBJECT_POINTS=4000
export OBJECT_MASK_STRIDE=2
```

如果你想手工覆盖目标模式置信度阈值，也可以显式设置：

```bash
export DETECTOR_CONFIDENCE_THRESHOLD=0.5
```

### 主机终端 5：可选启动 RViz，仅用于可视化和手动调试

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME

./scripts/run_rviz_real.sh
```

## 5. 现在默认会自动开始 VLN 任务

如果你的目标是“程序启动后直接开始 VLN”，那主机侧真正必须启动的是终端 1、2、3、4：

- `run_vlm_real.sh`：后端 4 个视觉语言模型服务
- `run_go2_platform_bridge_real.sh`：真机平台桥接，负责 `/Odometry -> /apexnav/odom + /apexnav/sensor_pose`，并尝试启动 `go2_control_bridge`
- `run_exploration_real.sh`：启动 `exploration_node`、`traj_server`、`label_publisher`
- `run_real_perception.sh`：启动 `real_world_test_habitat.py`，负责目标检测、点云和 ITM 分数

`run_rviz_real.sh` 不是任务启动必需项，它现在只负责可视化和手动调试。

如果你还想自动留下真机视频，额外再提前启动：

- `run_record_real.sh`：等待终端 3 自动触发，分别录制 `detected_image` 和建图视频

现在 `run_exploration_real.sh` 默认会传入：

- `AUTO_START_VLN=true`
- `AUTO_START_DELAY=5.0`

也就是说，在真实模式下，`exploration_node` 会在下面两个条件都满足之后自动开始自主探索：

- 已经收到 odom
- 已经收到感知侧发布的目标置信度阈值

满足后会先进入 `WAIT_TRIGGER`，再等待大约 `5.0` 秒自动转入 `PLAN_TRAJ`，不需要你在 RViz 里再点 `2D Nav Goal`。

所以现在推荐顺序应该是：

1. GO2 侧传感器、定位、相机启动完成
2. 主机侧启动 `run_vlm_real.sh`
3. 主机侧启动 `run_go2_platform_bridge_real.sh`
4. 如果你要录像，先启动 `run_record_real.sh`
5. 主机侧启动 `run_exploration_real.sh`
6. 主机侧启动 `run_real_perception.sh`
7. 等待系统自动进入自主探索
8. 如果你想看可视化，再额外启动 `run_rviz_real.sh`

也就是说，下面这一组就是最小可运行链路：

```bash
# 终端 1
./scripts/run_vlm_real.sh

# 终端 2
./scripts/run_go2_platform_bridge_real.sh

# 终端 3
./scripts/run_exploration_real.sh

# 终端 4
./scripts/run_real_perception.sh
```

补充说明：

- RViz 现在主要用于可视化，不再是必须的启动触发器
- 如果你仍然想切回原来的手动模式，可以在启动前执行 `export AUTO_START_VLN=false`
- 如果你还想让系统多预热一会儿再自动出发，可以改成 `export AUTO_START_DELAY=8.0`
- 如果你在 RViz 里用 `2D Pose Estimate`，对应的是 `/initialpose`
- 当前代码里 `/initialpose` 更像“给一个固定目标点做点到点轨迹规划”
- `/move_base_simple/goal` 仍然保留，主要作为手动调试入口
- 真实场景下如果刚启动时还没来得及形成可通行 frontier，程序现在会在启动期持续重试一段时间，不会只重试 1 次就立刻判成完成

## 6. 你最需要改的只有三类内容

### 话题名

如果你沿用当前这套 GO2 链路，默认值通常不用改。当前桥接脚本默认使用：

```bash
export INPUT_ODOM_TOPIC=/Odometry
export ODOM_TOPIC=/apexnav/odom
export SENSOR_POSE_TOPIC=/apexnav/sensor_pose
export RGB_TOPIC=/camera/color/image_raw
export DEPTH_TOPIC=/camera/aligned_depth_to_color/image_raw
export CMD_VEL_TOPIC=/cmd_vel
```

如果你的真实话题不同，再改成你自己的：

```bash
export INPUT_ODOM_TOPIC=/go2/fastlio/odom
export ODOM_TOPIC=/go2/odom
export SENSOR_POSE_TOPIC=/go2/front_camera_pose
export RGB_TOPIC=/go2/realsense/color/image_raw
export DEPTH_TOPIC=/go2/realsense/aligned_depth_to_color/image_raw
export CMD_VEL_TOPIC=/go2/cmd_vel
```

### 平台外参

现在主机侧桥接脚本还需要两组外参：

- `BASE_TO_LIO_*`：`base_link -> lio_link`
- `BASE_TO_CAMERA_*`：`base_link -> camera_link`

当前仓库里的默认值是：

```bash
export BASE_TO_LIO_X=0.0
export BASE_TO_LIO_Y=0.0
export BASE_TO_LIO_Z=0.0

export BASE_TO_CAMERA_X=0.36
export BASE_TO_CAMERA_Y=0.0
export BASE_TO_CAMERA_Z=0.045
```

如果你的 GO2 物理安装和你同事一样，可以先直接用这个默认值跑通。后面如果发现：

- RViz 里机器人中心和真实机身明显偏移
- 目标点云整体前后偏一截
- 贴边避障时机器人“保守距离”明显不对

再回头精调这两组外参。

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

## 7. 上机前先做 6 个检查

### 检查 1：确认 GO2 原始输入真的在跳

```bash
rostopic hz /Odometry
rostopic hz /camera/color/image_raw
rostopic hz /camera/aligned_depth_to_color/image_raw
```

如果这一组都不正常，不要先查 ApexNav，先回到 GO2 侧查 Livox / FAST_LIO / RealSense。

### 检查 2：确认核心话题都存在

```bash
rostopic list | egrep "/apexnav/odom|/apexnav/sensor_pose|/apexnav/perception/aligned_depth_to_color/image_raw|/camera/color/image_raw|/camera/aligned_depth_to_color/image_raw|/cmd_vel"
```

### 检查 3：确认里程计和相机位姿真的在跳

```bash
rostopic echo -n 1 /apexnav/odom
rostopic echo -n 1 /apexnav/sensor_pose
```

### 检查 4：确认深度图编码正确

```bash
rostopic echo -n 1 /apexnav/perception/aligned_depth_to_color/image_raw/encoding
```

### 检查 5：确认 TF 连通

```bash
rosrun tf tf_echo world base_link
rosrun tf tf_echo world camera_color_optical_frame
```

### 检查 6：确认当前环境完整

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

### 主机终端 2 一启动就退出

先分成两类看：

- `go2_fastlio_bridge.py` 一启动就报 `waiting for TF camera_link -> camera_color_optical_frame`
- `run_go2_platform_bridge_real.sh` 报 `go2_control_bridge failed to start`

第一类说明相机静态 TF 还没起来，优先检查 GO2 上的 RealSense 节点。

第二类说明控制桥没起来，直接看：

```bash
tail -f /home/ubt2204/ApexNav/go2_control_bridge.log
```

如果你此时只是想先验证感知、建图和规划，不想让 GO2 真动，可以先：

```bash
export GO2_CONTROL_ENABLED=false
./scripts/run_go2_platform_bridge_real.sh
```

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

### `rostopic list` 能看到话题，但 `rostopic hz` / `rostopic echo` 收不到数据

这通常不是话题不存在，而是 ROS 网络配置不对。最常见的两个原因：

- GO2 上启动 Livox / FAST_LIO / RealSense 的终端没有单独设置 `ROS_MASTER_URI`、`ROS_IP`、`ROS_HOSTNAME`
- 主机无法解析 GO2 的实际主机名，例如当前机器狗发布者显示成 `http://ubuntu:xxxxx/`

正确做法：

- GO2 的终端 2、3、4 都要重新执行：

```bash
export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=192.168.123.18
unset ROS_HOSTNAME
```

- 主机侧执行：

```bash
echo "192.168.123.18 go2 ubuntu" | sudo tee -a /etc/hosts
```

如果你在主机上看到：

```bash
rostopic info /Odometry
```

里面的 publisher 是：

```text
http://ubuntu:xxxxx/
```

那主机必须能解析 `ubuntu`，否则虽然 `rostopic list` 能看到话题名，但实际订阅数据会失败。

### `rostopic info` 看到 `/apexnav/odom` 有 publisher，但 `hz` 一直 `no new messages`

这通常是 ROS Master 里残留了旧节点注册，例如之前起过但已经挂掉的：

- `/lidar_odom_to_base`
- `/apexnav_habitat_bridge`
- `/go2_control_bridge`

这时可以先清理一次残留节点：

```bash
rosnode cleanup
```

然后重新启动：

```bash
./scripts/run_go2_platform_bridge_real.sh
```

### 看到物体但点云位置不对

优先检查这 3 件事：

- `sensor_pose` 是不是相机位姿，而不是 `base_link`
- 深度图是不是对齐到彩色图
- `fx / fy / cx / cy` 是不是来自当前深度图对应的 `camera_info`

### 规划出来了，但 GO2 不动

这通常不是 ApexNav 本体问题，而是控制桥没有真正起来。优先检查：

```bash
rostopic info /cmd_vel
tail -f /home/ubt2204/ApexNav/go2_control_bridge.log
```

正常情况下，`/cmd_vel` 的 subscribers 里应该能看到 `go2_control_bridge`。

如果你明确知道当前这台 GO2 不需要 `go2_control_bridge`，而是底层已经直接消费 `/cmd_vel`，那可以忽略这一条。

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
