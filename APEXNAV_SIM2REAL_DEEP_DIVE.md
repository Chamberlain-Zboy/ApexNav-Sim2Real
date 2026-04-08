# ApexNav Sim2Real 深入说明：GO2 真机部署中的传感器链路、坐标语义与代码差异

本文档只做 3 件事：

1. 解释 ApexNav 在仿真里原本怎样工作。
2. 解释 GO2 真机部署时，真实传感器怎样进入 ROS，再进入 ApexNav。
3. 解释代码层面，仿真版和真机版到底换了哪些逻辑。

本文不再记录具体故障、报错现象和排障个案。  
这些内容统一收口到根目录的 `APEXNAV_GO2_MIGRATION_HANDOVER.md`。

另外说明一个当前主机上的实际情况：

- 你提供的 Livox 工作区目前不是解压目录，而是归档文件 `/home/ubt2204/livox_ws.zip`
- FAST_LIO 单独位于 `/home/ubt2204/FAST_LIO`
- GO2 bridge 与 RealSense 工作区位于 `/home/ubt2204/catkin_ws`

因此本文关于 GO2 端传感器链路的说明，以这几处当前真实存在的文件为准。

---

## 1. 总览：ApexNav 的 Sim2Real 不是“换个话题名”这么简单

从算法角度看，ApexNav 在 sim 和 real 之间保留下来的东西很多：

- frontier 探索
- object map
- semantic value / confidence fusion
- Hybrid / TSP 风格的 next-best-view 选择

真正变化大的，不是“去哪里”的高层策略，而是下面这些输入输出接口：

- 位姿由谁提供
- 相机位姿如何定义
- 深度图如何投到世界系
- 检测结果如何变成世界系目标点云
- 规划结果如何真正驱动 GO2

所以更准确地说：

> ApexNav 的核心探索思想基本复用，但定位语义、建图输入、感知投影、状态机执行方式和控制闭环，都为了真机单独做了适配。

---

## 2. 不是两阶段，而是三阶段：原始仿真、过渡仿真、GO2 真机

理解当前工程时，最容易忽略的一点是：它并不是直接从论文仿真一下跳到 GO2。  
中间其实还有一个非常关键的过渡层。

### 2.1 阶段 A：原始仿真阶段

主要入口：

- `src/planner/exploration_manager/launch/exploration.launch`
- `src/planner/exploration_manager/src/exploration_fsm.cpp`

这个阶段的特点是：

- Habitat 直接提供仿真位姿和仿真深度
- 状态机是 `ExplorationFSM`
- 执行接口更接近离散动作
- 环境执行近似理想，没有真实控制误差

这一版更接近论文里的“算法原生形态”。

### 2.2 阶段 B：过渡仿真阶段

主要入口：

- `real_world_test_example/README.md`
- `src/planner/exploration_manager/launch/exploration_traj.launch`
- `habitat_vel_control.py`
- `src/planner/trajectory_manager/src/traj_server.cpp`

这个阶段还在 Habitat 里，但执行逻辑已经开始向真实机器人靠拢：

- 仍然使用 Habitat 传感器
- 但不再走纯离散 action
- 而是走 `/planning/trajectory -> traj_server -> /cmd_vel`
- 再由 `habitat_vel_control.py` 在仿真器中积分速度

这一步的意义非常大：

> 它先把 ApexNav 从“动作型仿真智能体”改造成“轨迹型机器人系统”，再去接真机传感器。

### 2.3 阶段 C：GO2 真机阶段

主要入口：

- `scripts/run_go2_platform_bridge_real.sh`
- `scripts/go2_fastlio_bridge.py`
- `scripts/run_real_perception.sh`
- `real_world_test_example/real_world_test_habitat.py`
- `scripts/run_exploration_real.sh`
- `src/planner/exploration_manager/src/exploration_fsm_traj.cpp`

这个阶段最大的变化不是 frontier 算法变了，而是：

- Habitat 不再提供真值位姿
- Habitat 不再提供理想深度
- Habitat 不再充当理想执行器

因此系统必须自己补齐：

- 真实传感器驱动
- 坐标系语义桥接
- 深度与位姿同步
- 世界系目标点云投影
- 轨迹跟踪控制
- GO2 底层控制适配

---

## 3. 一张总链路图：真机版 ApexNav 的数据流

可以把 GO2 真机版系统拆成下面这条链：

```text
MID360
  -> livox_ros_driver2
  -> /livox/lidar + /livox/imu

FAST_LIO
  -> /Odometry

RealSense
  -> /camera/color/image_raw
  -> /camera/aligned_depth_to_color/image_raw
  -> /camera/aligned_depth_to_color/camera_info
  -> TF(camera_link -> camera_color_optical_frame)

run_go2_platform_bridge_real.sh
  -> go2_fastlio_bridge.py
  -> /apexnav/odom
  -> /apexnav/sensor_pose

run_real_perception.sh
  -> 图像桥 / 预检查 / 参数下发
  -> real_world_test_habitat.py
  -> /detector/detect_img
  -> /detector/clouds_with_scores
  -> /blip2/cosine_score

run_exploration_real.sh
  -> 自动解析 camera_info
  -> exploration_traj_real.launch
  -> algorithm_traj.xml
  -> exploration_node(MapROS + ExplorationFSMReal)
  -> /planning/trajectory

traj_server
  -> /cmd_vel

go2_control_bridge
  -> Unitree SportClient
  -> GO2 真正运动
```

如果把仿真版放在旁边对比，会更清楚：

```text
原始仿真:
Habitat 传感器/真值位姿
  -> /habitat/*
  -> ExplorationFSM
  -> /habitat/plan_action
  -> Habitat 执行动作

过渡仿真:
Habitat 传感器
  -> ExplorationFSMReal + traj_server
  -> /cmd_vel
  -> habitat_vel_control.py
  -> Habitat 内部积分速度
```

结论很明确：

- 仿真里，Habitat 一个人扮演了“传感器 + 定位 + 执行器”
- 真机里，这三个角色被拆成了多套独立组件

---

## 4. GO2 端的真实传感器是怎样进入 ROS 的

这一节只回答一个问题：  
真实世界里的 Livox、RealSense、GO2 本体状态，究竟怎样一步步变成 ApexNav 可消费的数据。

### 4.1 Livox MID360 驱动层

当前主机上可见的相关文件来自：

- `/home/ubt2204/livox_ws.zip`
- 其中关键启动文件是 `livox_ws/src/livox_ros_driver2/launch_ROS1/msg_MID360.launch`

从这个 launch 可以看到几个关键参数：

- `publish_freq` 默认是 `10.0`
- `msg_frame_id` 默认是 `livox_frame`
- `user_config_path` 使用 `MID360_config.json`
- 节点本体是 `livox_ros_driver2_node`

这一层做的事情很纯粹：

- 采集 MID360 雷达数据
- 采集其 IMU 数据
- 发布为 ROS 话题

它提供的不是“机器人位姿”，而是：

- `/livox/lidar`
- `/livox/imu`

也就是说，Livox 驱动层只负责把真实传感器数字化，不负责定位语义。

### 4.2 FAST_LIO 定位层

关键文件：

- `/home/ubt2204/FAST_LIO/launch/mapping_mid360.launch`
- `/home/ubt2204/FAST_LIO/config/mid360.yaml`

`mid360.yaml` 里明确写了：

- `lid_topic: /livox/lidar`
- `imu_topic: /livox/imu`

`mapping_mid360.launch` 则启动：

- `fastlio_mapping`

这一层完成的事情是：

- 接收 Livox 点云与 IMU
- 进行激光惯导里程计估计
- 发布 `/Odometry`

这里必须抓住一个关键点：

> FAST_LIO 输出的是“LIO 参考位姿”，不是 ApexNav 语义上最终可直接使用的机器人中心位姿。

它解决的是“我在世界里大概在哪里”，还没有解决：

- 这个 pose 到底是哪个 rigid body 的 pose
- 和 `base_link` 的关系是什么
- 相机在世界里的 pose 又该怎么算

### 4.3 RealSense RGB-D 层

关键文件：

- `/home/ubt2204/catkin_ws/src/realsense-ros/realsense2_camera/launch/rs_camera.launch`

从这个 launch 可以看到，RealSense 层可配置：

- `color_width / color_height / color_fps`
- `depth_width / depth_height / depth_fps`
- `align_depth`
- `publish_tf`

对 ApexNav 真机部署真正重要的，不是“相机开没开”，而是下面 5 件事同时成立：

1. RGB 正常发布
2. Depth 正常发布
3. `align_depth:=true`
4. `camera_info` 与当前分辨率一致
5. 相机 TF 能够连入机器人 TF 树

因此从系统视角看，RealSense 提供的是：

- 彩色图像
- 深度图
- 相机内参
- 相机自身 TF

### 4.3.1 点云

MID360 提供的是 激光雷达点云，主要给 FAST_LIO 做定位

RealSense 提供的是 深度图，再被 ApexNav 转成 任务相关点云和地图

### 4.4 GO2 平台侧桥接层

GO2 侧工作区里还能看到：

- `/home/ubt2204/catkin_ws/src/go2_bridge/launch/go2_system.launch`
- `/home/ubt2204/catkin_ws/src/go2_bridge/scripts/pose_fuse_to_odom.py`
- `/home/ubt2204/catkin_ws/src/go2_bridge/src/go2_control_bridge.cpp`

`go2_system.launch` 说明 GO2 平台原本就把系统拆成了三部分：

- `go2_velocity_bridge`
- `pose_fuse_to_odom.py`
- `go2_control_bridge`

这意味着 GO2 侧本身就承认一件事：

> 真实机器人不是只要有一个 `/Odometry` 就够了，而是必须把位姿、速度和控制接口分别桥接成 ROS 语义。

`pose_fuse_to_odom.py` 里最值得注意的是两类逻辑：

- `R_OPTICAL_TO_ROS`：显式做光学坐标系到 ROS 坐标系的旋转
- `sensor_world_to_base_world(...)`：根据相机偏移，反解机器人中心位姿

这和 ApexNav 主机侧 `go2_fastlio_bridge.py` 的思想高度一致，只是定位不同：

- `go2_bridge` 更偏平台通用
- `go2_fastlio_bridge.py` 更偏 ApexNav 专用

---

## 5. 仿真里这些输入为什么显得天然简单

理解真机之前，要先看 Habitat 帮你做掉了什么。

### 5.1 原始仿真直接给 ApexNav 想要的语义

在仿真入口里，ApexNav 使用的是 Habitat 直接发布的：

- 机器人 odom
- 相机 pose
- 深度图

这三个量和 ApexNav 需要的语义几乎天然一致：

- 机器人中心就是机器人中心
- 相机 pose 就是相机 pose
- 深度和位姿来自同一个仿真器时间轴

所以在 sim 里，ApexNav 几乎不需要额外处理：

- 参考系外参
- TF 链路
- 时间同步窗口
- 深度与 RGB 对齐

### 5.2 `habitat_vel_control.py` 把 Habitat 包装成了“像真机的执行器”

`habitat_vel_control.py` 的作用不是规划，而是执行：

- 订阅 `/cmd_vel`
- 在 Habitat 中用速度积分更新 agent
- 持续发布观测
- 发布 `/detector/label` 和 `/detector/confidence_threshold`

因此它本质上不是普通 sensor driver，而是：

> 把 Habitat 包装成一个“长得像 ROS 机器人”的仿真执行器。

### 5.3 仿真为什么天生更顺

因为 Habitat 同时扮演了 3 个角色：

1. 传感器提供者
2. 真值定位提供者
3. 理想执行器

真机部署时，这三层被拆散后，系统才需要补上大量桥接代码。

---

## 6. 定位 Sim2Real：从真值位姿到语义桥接位姿

定位层是整个 Sim2Real 的第一关。

### 6.1 仿真中的定位语义

仿真里 ApexNav 基本不用考虑这些问题：

- `odom` 到底表示 base 还是 sensor
- child frame 是什么
- 相机相对机体有无固定外参
- roll / pitch 是否应该参与 2D 建图

原因很简单：Habitat 已经把这些语义处理好了。

### 6.2 真机中的定位语义分成三层

在 GO2 真机里，至少有 3 套不同语义：

1. LIO 的参考位姿
2. 规划器所需的 `base_link` 位姿
3. 相机观测所需的 `camera_color_optical_frame` 位姿

如果把这三者混为一谈，后面会同时影响：

- 建图
- 目标点云投影
- 局部轨迹规划

### 6.3 `go2_fastlio_bridge.py` 的定位职责

当前 ApexNav 选择在主机侧用 `go2_fastlio_bridge.py` 完成定位语义桥接。

它的流程可以精确写成：

#### 第一步：读取 FAST_LIO 的 `/Odometry`

输入是：

- `world -> lio_frame`

代码里默认：

- `input_odom_topic = /Odometry`
- `world_frame = world`
- `lio_frame = lio_link`

#### 第二步：根据 `base_to_lio` 反推出 `world -> base_link`

`go2_fastlio_bridge.py` 启动时会读取：

- `base_to_lio`
- `base_to_camera`

核心公式是：

```text
T_world_base = T_world_lio * inverse(T_base_lio)
```

然后发布：

- `/apexnav/odom`

这一步的意义是：

- ApexNav 终于看到的是机器人中心语义
- 而不再是 LIO 参考刚体语义

#### 第三步：查 TF，求出 `world -> camera_color_optical_frame`

桥接节点还会查：

- `camera_link -> camera_color_optical_frame`

然后计算：

```text
T_world_camera_optical =
  T_world_base
  * T_base_camera
  * T_camera_link_optical
```

最终发布：

- `/apexnav/sensor_pose`

### 6.4 为什么 `/apexnav/sensor_pose` 不能偷懒直接用 `/apexnav/odom`

因为真实相机并不在机器人中心。

当前默认外参里，`run_go2_platform_bridge_real.sh` 使用：

- `base_to_camera.x = 0.36`
- `base_to_camera.y = 0.0`
- `base_to_camera.z = 0.045`

这说明相机相对机器人中心前移且抬高。  
如果直接把 `base_link` pose 当成相机 pose，会同时破坏两件事：

1. 深度投影的世界坐标
2. 目标 mask 投影出来的世界系点云

所以 `sensor_pose` 必须是“相机光学系在世界中的位姿”，不能用机器人中心位姿近似代替。

### 6.5 为什么桥接里还提供 flatten roll / pitch

四足机器人运行时，机身会有自然起伏。  
这对底层姿态是真实的，但对 2D 规划和 2D 地图并不一定总是有益。

`go2_fastlio_bridge.py` 支持：

- 保留平移
- 保留 yaw
- 可选压平 roll / pitch

它不是在“伪造状态”，而是在给 2D 规划器提供一个更稳定的平面参考。

### 6.6 GO2 侧 `pose_fuse_to_odom.py` 提供了同样的工程结论

`pose_fuse_to_odom.py` 里你能看到同样的共识：

- 光学系和 ROS 机器人系必须显式变换
- 相机 pose 和 base pose 必须区分
- 需要根据传感器偏移反推出 base pose

所以定位 Sim2Real 的本质不是“换个 odom 源”，而是：

> 必须把真实传感器的参考系，转换成 ApexNav 真正理解的机器人语义和相机语义。

---

## 7. 建图 Sim2Real：从理想深度到真实 RGB-D 几何系统

建图层的核心消费者仍然是 `MapROS`，但它面对的输入性质已经完全不同。

### 7.1 真实模式下，话题是如何灌进 `MapROS` 的

`run_exploration_real.sh` 最后启动：

- `exploration_traj_real.launch`

`exploration_traj_real.launch` 再 include：

- `src/planner/exploration_manager/launch/algorithm_traj.xml`

而 `algorithm_traj.xml` 里有三条关键 remap：

- `/odom_world -> $(arg odometry_topic_)`
- `/map_ros/pose -> $(arg sensor_pose_topic_)`
- `/map_ros/depth -> $(arg depth_topic_)`

也就是说，真机模式下 `MapROS` 和 `ExplorationFSMReal` 实际消费的是：

- `/apexnav/odom`
- `/apexnav/sensor_pose`
- `/apexnav/perception/aligned_depth_to_color/image_raw`

这一步非常关键，因为它说明：

> ApexNav 内核没有直接订阅 GO2 原生话题，而是只订阅经过桥接后的 ApexNav 语义话题。

### 7.2 相机内参是怎样进入建图链路的

这次真机版和仿真版很不一样的一点，是内参不再写死。

`run_exploration_real.sh` 会先读取：

- `/camera/aligned_depth_to_color/camera_info`

通过：

- `scripts/resolve_camera_intrinsics.py`

自动解析：

- `fx`
- `fy`
- `cx`
- `cy`

然后把这些值作为 launch 参数传给：

- `algorithm_traj.xml`
- `map_ros/cx, cy, fx, fy`

同时 `real_world_test_habitat.py` 也会从参数服务器读取：

- `/exploration_node/map_ros/fx`
- `/exploration_node/map_ros/fy`
- `/exploration_node/map_ros/cx`
- `/exploration_node/map_ros/cy`

这意味着当前系统的设计是：

- 规划建图用哪套内参
- 感知投影也用同一套内参

这样可以避免“感知和建图各自拿一套不同相机模型”的几何漂移。

### 7.3 `MapROS` 在真实模式下默认切换了哪些逻辑

`map_ros.cpp` 在 `is_real_world=true` 时，至少切换了下面这些默认策略：

- `sync_max_interval` 从仿真的 `0.01` 放宽到 `0.20`
- `use_camera_height_floor` 默认开启
- `camera_height_from_floor` 默认按真实相机离地高度估计
- `obstacle_filter_radius / min_neighbors` 使用更适合真实稀疏点云的值
- `ground_filter_radius / min_neighbors` 使用更适合真实地面的值
- `min_object_camera_pitch` 默认不再使用仿真那种强俯视假设

这说明 `MapROS` 在真实模式下不是“同一套配置换个 topic”，而是明确承认：

- 深度噪声更大
- 位姿与图像同步更松
- 前向相机姿态和仿真俯视相机不同
- 地面高度不能靠理想环境假设

### 7.4 深度图如何变成世界系点云

`MapROS::processDepthImage()` 里的几何逻辑非常直接：

1. 从深度图逐像素取深度
2. 用 `fx, fy, cx, cy` 把像素反投影到相机系
3. 用 `camera_q_` 和 `camera_pos_` 变换到世界系

核心关系是：

```text
x = (u - cx) * depth / fx
y = (v - cy) * depth / fy
z = depth

pt_world = R_camera * pt_camera + t_camera
```

当前 launch 还明确设置了：

- `map_ros/depth_is_raw_mm = true`

这说明在真机当前基线里，`MapROS` 预期输入的是 RealSense 的原始毫米深度语义，再由内部转成米。

### 7.5 真实建图不是直接拿深度全塞进 2D 栅格

`MapROS::filterPointCloudToXY()` 实际做的是一套分层过滤：

1. 先 voxel downsample
2. 用相机离地高度估计当前 floor
3. 根据 `filter_min_height / filter_max_height` 截取障碍高度窗口
4. 对障碍点做 radius outlier removal
5. 再把保留下来的 3D 点投影到 XY 平面

其中 floor 的估计方式是：

```text
floor_z = camera_pos.z - camera_height_from_floor
```

这和仿真最大的不同在于：

- 仿真里地面是天然“知道的”
- 真机里地面是靠相机高度与真实点云分布共同估计的

### 7.6 ApexNav 里的地图其实不是一张图

从 `MapROS` 的发布器和回调逻辑可以看出，真机版系统至少同时维护：

- 占据图
- 膨胀障碍图
- free / unknown
- object map
- value map
- confidence map

也就是说，ApexNav 里的“地图”并不只是 `/grid_map/occupied`，而是多个图层一起决定探索和接近目标策略。

### 7.7 对象地图如何接入建图层

`MapROS::detectedObjectCloudCallback()` 会消费：

- `/detector/clouds_with_scores`

对每个对象点云做：

- voxel 下采样
- 深度范围筛选
- 目标点/过深点统计
- 写入 `object_map2d`

同时 `MapROS::itmScoreCallback()` 会消费：

- `/blip2/cosine_score`

也就是说，在真机里：

- 几何地图来自真实深度
- 语义对象层来自真实 RGB-D 投影后的对象点云
- 语义 value 层来自 BLIP2 / ITM 分数

### 7.8 仿真和真机建图的本质差异

仿真里，建图更像“处理一个干净的深度源”；  
真机里，建图更像“处理一个完整的 RGB-D 几何系统”。

两者差异主要在：

- 深度噪声
- 对齐误差
- 帧率
- 时间同步
- 外参语义
- 相机安装角度
- 地面高度过滤

所以从工程上讲，Sim2Real 中建图层的核心挑战并不是 frontier 算法本身，而是：

> 让真实深度、真实相机姿态和真实地面约束，最终生成 ApexNav 可用的 2D 地图语义。

---

## 8. 感知与语义 Sim2Real：从检测结果到世界系目标点云

### 8.1 复用的是模型，不是输入管线

当前系统在 sim 和 real 中高层复用的感知模块主要还是：

- YOLOv7
- GroundingDINO
- SAM
- BLIP2
- 可选 LLM

因此从“模型名字”上看，sim2real 变化不大。  
但从输入输出流程看，变化其实很大。

### 8.2 `run_real_perception.sh` 做的不是简单启动

`scripts/run_real_perception.sh` 真正承担了四类职责：

1. 环境预检查
2. 图像桥接
3. 参数注入
4. 启动真机感知前端

它会：

- 检查 ROS Master 是否可达
- 检查 `numpy` / `cv2` 是否可导入
- 默认启动 compressed 图像桥
- 设置 `/real_world_node/*` 参数
- 最后运行 `real_world_test_habitat.py`

这说明真机感知入口不是“直接跑模型”，而是先保证输入图像链稳定。

### 8.3 为什么真机里默认加 compressed 图像桥

当前脚本默认开启：

- `PERCEPTION_USE_COMPRESSED_BRIDGE=true`

然后把：

- `/camera/color/image_raw/compressed`
- `/camera/aligned_depth_to_color/image_raw/compressedDepth`

重发成：

- `/apexnav/perception/color/image_raw`
- `/apexnav/perception/aligned_depth_to_color/image_raw`

这层桥的意义不是算法，而是工程稳定性：

- 先稳定图像输入
- 再让感知节点消费

因此在真机中，感知链路实际上从图像传输层就开始了，不是从 detector 才开始。

### 8.4 `real_world_test_habitat.py` 在真机中承担了什么职责

这个文件虽然名字里还有 `habitat`，但在真机里它已经变成了一个真正的前端感知与几何节点。

它主要做下面几件事：

1. 订阅 RGB
2. 订阅 Depth
3. 订阅 `/apexnav/sensor_pose`
4. 订阅 `/apexnav/odom`
5. 订阅 `/detector/label`
6. 通过 `ApproximateTimeSynchronizer` 进行近似时间同步
7. 跑 detector 得到框、mask、score
8. 把 mask 区域深度投影到相机光学系
9. 用 `sensor_pose` 变换到世界系
10. 发布检测可视化和语义点云

### 8.5 它怎么把 mask 变成世界系点云

`real_world_test_habitat.py` 的核心几何流程是：

#### 第一步：从深度图和 mask 提取局部点云

`extract_object_cloud_optical_frame(...)` 会依据：

- `fx, fy, cx, cy`
- 深度图
- 目标 mask

生成光学系下的 3D 点：

```text
x right
y down
z forward
```

#### 第二步：把相机系点云变换到世界系

`pose_msg_to_matrix(sensor_pose_msg)` 会把 `/apexnav/sensor_pose` 变成齐次矩阵，之后：

```text
world_cloud = T_world_sensor * local_cloud
```

#### 第三步：打包为 ROS 点云消息

最后发布到：

- `/detector/clouds_with_scores`

同时还会发布：

- `/detector/detect_img`
- `/blip2/cosine_score`

### 8.6 检测和语义分数实际上是两条并行同步流

`real_world_test_habitat.py` 里实际上建立了两套同步器：

- `sync_detect`
- `sync_value`

两者都同步：

- RGB
- Depth
- sensor pose

但分别负责：

- 目标检测与对象点云
- BLIP2 / ITM 语义分数

这说明真机感知节点并不是“一个 callback 干到底”，而是把：

- 几何对象提取
- 语义 value 估计

拆成了两条节奏不同的前端流水线。

### 8.7 真机感知与仿真感知到底哪里不同

虽然模型复用，但真实部署里新增了这些工程前提：

- 输入图像来自真实相机，不是仿真器直接给的数组
- 深度编码可能是 `16UC1` 或 `32FC1`
- 目标点云要经过真实内参与真实姿态投影
- 时间同步是近似同步，不再是同源时钟

因此仿真里的感知模块更像“纯算法模块”，而真机里的感知前端更像：

> 算法模块 + RGB-D 几何模块 + ROS 同步模块 + 可视化发布模块。

---

## 9. 规划与状态机 Sim2Real：核心探索思想没变，但执行范式变了

### 9.1 原始仿真状态机：`ExplorationFSM`

`src/planner/exploration_manager/src/exploration_fsm.cpp` 更接近 action planner：

- `INIT`
- `WAIT_TRIGGER`
- `PLAN_ACTION`
- `PUB_ACTION`
- `WAIT_ACTION_FINISH`
- `FINISH`

并且会发布：

- `/habitat/plan_action`

它的初始化扫描本质上是动作序列：

- `TURN_DOWN`
- 若干次 `TURN_LEFT`
- `TURN_UP`
- 再若干次 `TURN_LEFT`

这说明原始版本的探索逻辑，是建立在“仿真器原生支持离散动作”的前提上的。

### 9.2 真机状态机：`ExplorationFSMReal`

`src/planner/exploration_manager/src/exploration_fsm_traj.cpp` 则明显是 trajectory planner 思维：

- `INIT`
- `WAIT_TRIGGER`
- `PLAN_TRAJ`
- `EXEC_TRAJ`
- `REPLAN`
- `FINISH`

它关心的是：

- 当前是否已有 odom 和 confidence threshold
- 是否等初始化扫描完成
- 是否自动启动 VLN
- 何时重新规划 local trajectory
- 何时结束或停止

### 9.3 真机版状态机为什么必须这样改

因为真实机器人不是每一步“瞬移到下一个 action 结果”，而是：

- 有当前速度
- 有惯性
- 有跟踪误差
- 有 trajectory start / duration / replan 时间

所以真机状态机必须和下面这些量耦合：

- local target
- trajectory start state
- odom velocity
- replan timeout
- 轨迹结束阈值

### 9.4 `algorithm_traj.xml` 显示了内核其实仍然复用

`algorithm_traj.xml` 很能说明问题。

它一方面保留了 ApexNav 核心参数：

- `frontier/*`
- `object/*`
- `exploration/*`
- `astar/*`

另一方面又切入了真机适配参数：

- `is_real_world`
- `map_ros/*`
- `fsm/auto_start_vln`
- `fsm/object_reach_distance`

这说明：

- ApexNav 的探索核心没有被重写
- 但输入接口和执行方式已经按真机重构过一轮

### 9.5 `real_world_test_example` 的真正意义

`real_world_test_example` 的意义不是“多了个 demo”，而是提供了从 sim 到 real 的中间层：

- 先把 `ExplorationFSMReal + traj_server` 在仿真里跑通
- 再把 Habitat 传感器换成 GO2 传感器

所以它本质上是整个 Sim2Real 过渡带。

---

## 10. 控制执行 Sim2Real：从 Habitat 执行器到 GO2 底层控制

### 10.1 仿真执行：`habitat_vel_control.py`

在过渡仿真阶段，`habitat_vel_control.py` 会：

- 订阅 `/cmd_vel`
- 在 Habitat 中积分线速度和角速度
- 更新 agent state
- 继续回放仿真观测

它还会在开头用一个固定角速度做一段初始旋转，这本质上是在仿真里模拟“初始化观测”。

因此在仿真里：

- 轨迹跟踪和速度执行几乎是理想的
- `/cmd_vel` 和 agent 运动之间没有真实底层步态误差

### 10.2 真机执行：`traj_server`

到了真机，`traj_server.cpp` 成了真正的局部执行控制器，而不是简单转发器。

它做的事情包括：

- 订阅 `/planning/trajectory`
- 订阅 odom
- 通过 MPC 计算跟踪速度
- 发布 `/cmd_vel`
- 处理 `/traj_server/stop`
- 管理 target angle rotation
- 管理初始化扫描
- 通过 `/traj_server/init_done` 告诉状态机初始化动作是否结束

这意味着真实执行链是：

> 规划器发布轨迹，`traj_server` 负责把轨迹变成机器人当前时刻应该执行的速度命令。

### 10.3 初始化扫描在真机里已经不再是 action 序列

在 `traj_server.cpp` 中，初始化扫描不再是仿真里那种离散动作序列，而是：

- 根据 `init_rotation_turns`
- 根据 `init_rotation_speed`
- 根据 odom yaw 累积量
- 发布连续角速度命令

并通过：

- `init_done_pub_`

把“扫描完成”状态告诉 `ExplorationFSMReal`。

这说明仿真和真机初始化行为虽然目标相似，机制已经完全不同：

- 仿真是动作序列
- 真机是基于 odom 闭环的连续旋转

### 10.4 真机最终还要经过 `go2_control_bridge`

`run_go2_platform_bridge_real.sh` 在主机侧不仅启动 `go2_fastlio_bridge.py`，还会尝试启动：

- `go2_control_bridge`

并下发参数：

- `max_vx`
- `max_vy`
- `max_wz`
- `min_turn_wz`
- `control_hz`
- `cmd_timeout`
- `startup_action`

而 GO2 工作区里的 `go2_system.launch` 也说明平台层本来就需要：

- `/cmd_vel -> SportClient`

这一层存在的原因是：

- ApexNav 发出的 `/cmd_vel` 是 ROS 机器人语义
- GO2 底层需要的是 Unitree 平台语义

两者中间必须有一层桥。

### 10.5 真机控制链为什么和仿真完全不是一回事

仿真控制更像：

- 给一个速度
- 环境几乎理想执行

真机控制更像：

- 规划器给轨迹
- `traj_server` 结合 odom 做跟踪
- `go2_control_bridge` 再做平台限幅与接口转换
- GO2 步态系统实际执行
- 最终通过 odom 回馈上来

因此真机部署里，控制层不是“最后的配套小模块”，而是决定 ApexNav 最终行为是否成立的关键闭环。

---

## 11. 代码层面：仿真器逻辑和真机逻辑到底换了什么

如果只从代码入口做对照，可以把差异总结成 6 组。

### 11.1 输入源

仿真：

- Habitat 直接提供传感器和 pose

真机：

- Livox 驱动提供原始雷达与 IMU
- FAST_LIO 提供 LIO odom
- RealSense 提供 RGB-D、camera_info、TF
- `go2_fastlio_bridge.py` 再产出 ApexNav 语义位姿

### 11.2 定位语义

仿真：

- 仿真器直接给 `robot pose` 和 `sensor pose`

真机：

- 必须从 `/Odometry` 推导 `/apexnav/odom`
- 再从 TF 链推导 `/apexnav/sensor_pose`

### 11.3 建图入口

仿真：

- 直接吃仿真深度

真机：

- `run_exploration_real.sh` 先解析 `camera_info`
- `algorithm_traj.xml` 再把内参和 `/apexnav/*` 话题送入 `MapROS`

### 11.4 感知前端

仿真：

- 输入几乎天然同步
- 几何投影近似理想

真机：

- `run_real_perception.sh` 先做图像桥与参数注入
- `real_world_test_habitat.py` 再做同步、检测、世界系点云投影

### 11.5 状态机

仿真：

- `ExplorationFSM`
- 偏 action planning

真机：

- `ExplorationFSMReal`
- 偏 trajectory planning

### 11.6 执行器

仿真：

- `habitat_vel_control.py` 自己就是执行器

真机：

- `traj_server` 负责轨迹跟踪
- `go2_control_bridge` 负责平台适配

所以从代码组织上讲，Sim2Real 的主要增量并不在 ApexNav 核心算法内部，而在：

- 算法输入前面的语义桥接层
- 算法输出后面的真实执行层

---

## 12. 当前这套 Sim2Real 实现到底复用了什么，又新增了什么

### 12.1 直接复用的部分

- FrontierMap / ObjectMap / ValueMap 的总体思想
- Hybrid / TSP 风格探索策略
- ExplorationManager 的主体逻辑
- MapROS 作为建图入口的总体角色
- YOLO / GroundingDINO / SAM / BLIP2 / LLM 这组高层语义模块

### 12.2 为真机新增或重构的部分

- `go2_fastlio_bridge.py`
- `run_go2_platform_bridge_real.sh`
- `run_real_perception.sh`
- 图像压缩桥接
- camera intrinsics 自动解析
- `ExplorationFSMReal`
- `exploration_traj_real.launch`
- `traj_server` 真机初始化扫描与轨迹跟踪逻辑
- `go2_control_bridge` 平台控制适配
- `MapROS` 真实模式下的同步与点云过滤策略

### 12.3 这说明了什么

这说明 ApexNav 的 GO2 版本不是“只改了几个 launch 文件”，而是：

> 在保持核心探索算法基本连续的前提下，额外实现了一整套真实输入层和真实执行层。

---

## 13. 最终结论

### 13.1 ApexNav 的主算法确实大体复用了仿真版本

从探索思想上看，ApexNav 并没有因为上 GO2 就重写成另一套算法。  
frontier、object、semantic fusion 这些核心概念依然是主线。

### 13.2 真正变化最大的是输入语义和执行闭环

Sim2Real 的最大工作量不在“下一步去哪”，而在：

- 真实位姿怎么定义
- 真实深度怎么投影
- 真实对象点云怎么生成
- 真实轨迹怎么执行

### 13.3 真实部署里，定位、建图、控制是三条关键闭环

如果用一句话概括当前 GO2 版 ApexNav 的系统结构，就是：

> Livox + FAST_LIO 解决“我在哪里”，RealSense + 感知前端解决“我看到了什么”，MapROS + ExplorationFSMReal 解决“我要去哪里”，traj_server + go2_control_bridge 解决“我怎样真的走过去”。

### 13.4 这也是为什么 `Sim2Real` 和 `handover` 必须分开

- `APEXNAV_SIM2REAL_DEEP_DIVE.md`
  - 负责解释系统结构、传感器链路、坐标语义和代码差异
- `APEXNAV_GO2_MIGRATION_HANDOVER.md`
  - 负责记录迁移中遇到的具体现象、根因、修复和当前稳定基线

只有把“系统设计说明”和“项目排障复盘”拆开，后续继续维护 GO2 版本时，才不会把算法问题、接口问题和工程问题混成一团。

---

## 附录：关键实现文件索引

### A. GO2 端传感器与平台

- `/home/ubt2204/livox_ws.zip`
  - 当前主机上的 Livox 工作区归档
- `livox_ws/src/livox_ros_driver2/launch_ROS1/msg_MID360.launch`
  - Livox MID360 ROS1 驱动入口
- `/home/ubt2204/FAST_LIO/launch/mapping_mid360.launch`
  - FAST_LIO 启动入口
- `/home/ubt2204/FAST_LIO/config/mid360.yaml`
  - FAST_LIO 订阅 `/livox/lidar` 与 `/livox/imu` 的配置
- `/home/ubt2204/catkin_ws/src/realsense-ros/realsense2_camera/launch/rs_camera.launch`
  - RealSense RGB-D 相机入口
- `/home/ubt2204/catkin_ws/src/go2_bridge/launch/go2_system.launch`
  - GO2 平台系统入口
- `/home/ubt2204/catkin_ws/src/go2_bridge/scripts/pose_fuse_to_odom.py`
  - GO2 侧位姿融合与光学系转换逻辑
- `/home/ubt2204/catkin_ws/src/go2_bridge/src/go2_control_bridge.cpp`
  - `/cmd_vel -> Unitree SportClient`

### B. ApexNav 主机侧

- `scripts/run_go2_platform_bridge_real.sh`
  - 主机侧平台桥入口
- `scripts/go2_fastlio_bridge.py`
  - `/Odometry -> /apexnav/odom, /apexnav/sensor_pose`
- `scripts/run_real_perception.sh`
  - 真机感知入口、图像桥和参数下发
- `real_world_test_example/real_world_test_habitat.py`
  - 真机感知前端、对象点云与语义分数发布
- `scripts/run_exploration_real.sh`
  - 真机规划入口与 camera_info 自动解析
- `src/planner/exploration_manager/launch/exploration_traj_real.launch`
  - 真机轨迹版 launch
- `src/planner/exploration_manager/launch/algorithm_traj.xml`
  - 真机参数、remap 与 `MapROS` 接线
- `src/planner/exploration_manager/src/exploration_fsm_traj.cpp`
  - 真机状态机
- `src/planner/plan_env/src/map_ros.cpp`
  - 真实模式建图与对象层接入
- `src/planner/trajectory_manager/src/traj_server.cpp`
  - 轨迹跟踪、初始化扫描、`/cmd_vel` 输出

### C. 仿真侧

- `src/planner/exploration_manager/launch/exploration.launch`
  - 原始仿真入口
- `src/planner/exploration_manager/src/exploration_fsm.cpp`
  - 原始仿真状态机
- `src/planner/exploration_manager/launch/exploration_traj.launch`
  - 过渡仿真入口
- `habitat_vel_control.py`
  - 仿真速度执行器
