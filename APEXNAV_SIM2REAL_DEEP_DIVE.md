# ApexNav Sim2Real 深入说明：从 Habitat 仿真到 GO2 真机的完整技术路径

本文档专门解释 ApexNav 是如何从仿真迁移到 GO2 真机的。  
目标不是给出一套启动命令，而是把下面这些问题讲清楚：

- ApexNav 在仿真里原本是怎样工作的。
- 真机版到底新增了哪些桥接、过滤、控制和鲁棒性适配。
- 定位、建图、感知、规划、控制分别如何从 sim 迁到 real。
- 为什么真机上很多看起来像“算法失败”的问题，本质上其实是输入语义和执行闭环的问题。

本文默认读者已经了解 ROS、TF、里程计、RGB-D 相机、GO2 基本控制接口。

---

## 1. 总览

先给出一句话结论：

> ApexNav 的核心语义探索逻辑在 sim 和 real 之间基本复用，但所有“把传感器世界变成 ApexNav 可用输入”的外围系统，以及“把 ApexNav 输出变成真实机器人运动”的执行系统，都必须为真机单独适配。

也就是说，Sim2Real 不是“把同一段 ApexNav 算法直接扔到 GO2 上”，而是：

- 中间输入层要补桥接
- 建图层要补真实噪声处理
- 状态机要从离散动作切换为连续轨迹
- 控制层要接 GO2 底层并对真实执行误差做容忍

### 1.1 仿真链路

可以把仿真版理解成：

```text
Habitat simulator
  -> 提供 /habitat/odom
  -> 提供 /habitat/sensor_pose
  -> 提供 /habitat/camera_depth
  -> 提供 RGB

real_world_test_habitat.py / habitat_vel_control.py
  -> VLM + ITM + 目标点云 + 语义值

ExplorationFSM / ExplorationManager
  -> 选 frontier / object / next best action

Habitat 执行器
  -> 直接执行 action 或速度
```

特点是：

- 位姿几乎是真值
- 深度非常干净
- 时间同步几乎理想
- 控制执行误差极小

### 1.2 真机链路

当前 GO2 真机版可以理解成：

```text
GO2 侧
  Livox -> FAST_LIO -> /Odometry
  RealSense -> RGB + aligned Depth + camera_info
  TF: world / base_link / camera_link / camera_color_optical_frame
  ROS Master

主机侧
  go2_fastlio_bridge.py
    -> /apexnav/odom
    -> /apexnav/sensor_pose

  run_real_perception.sh + real_world_test_habitat.py
    -> /detector/detect_img
    -> /detector/clouds_with_scores
    -> /blip2/cosine_score

  ExplorationFSMReal + ExplorationManager
    -> /planning/trajectory

  traj_server
    -> /cmd_vel

  go2_control_bridge
    -> Unitree 底层移动命令
```

和仿真相比，真机多出来了 4 个关键复杂度：

1. 里程计语义不再天然正确。
2. 相机位姿不能直接拿 base pose 顶替。
3. 深度数据带噪声、错配、分辨率和帧率约束。
4. 真实机器人不会“理想跟踪”轨迹。

---

## 2. 仿真版 ApexNav 是怎么工作的

### 2.1 仿真入口

仿真相关入口主要有：

- `src/planner/exploration_manager/src/exploration_fsm.cpp`
- `src/planner/exploration_manager/launch/exploration.launch`
- `habitat_vel_control.py`

其中 `exploration.launch` 默认使用：

- `/habitat/odom`
- `/habitat/sensor_pose`
- `/habitat/camera_depth`

这些输入都来自 Habitat。

### 2.2 仿真位姿与深度的特点

仿真里最舒服的一点是：ApexNav 拿到的输入已经非常接近“算法理想输入”。

#### 位姿

- `/habitat/odom` 由仿真器直接提供
- `/habitat/sensor_pose` 也由仿真器直接提供
- 不需要额外推导相机外参
- 不存在“LIO 坐标系”和“机器人中心坐标系”语义不一致的问题

#### 深度

- `/habitat/camera_depth` 是仿真深度
- 没有 RealSense 那样的对齐误差、飞点、缺测、异常边缘
- 内参固定，分辨率和 FOV 与配置严格一致

### 2.3 仿真状态机

仿真版默认走的是 `ExplorationFSM`，不是 `ExplorationFSMReal`。

这套状态机的特点是：

- 面向 Habitat 这种“离散动作式”环境接口设计
- 会发布 `/habitat/plan_action`
- 启动时有一套比较明显的初始化转向动作序列
- 强依赖仿真环境对动作的理想响应

仿真状态机里，很多逻辑默认成立：

- 小幅转向总能转出来
- 前进一步基本就是前进一步
- 目标附近不会因为控制误差不断 overshoot

### 2.4 仿真为什么普遍比真机顺

不是因为仿真里的 ApexNav 更“聪明”，而是因为仿真帮它省掉了大量现实世界问题：

- 省掉了定位漂移和外参误差
- 省掉了 RGB-D 传感器时间同步麻烦
- 省掉了深度噪声和地面过滤复杂度
- 省掉了机器人底层执行死区和跟踪滞后

所以从系统工程角度说，仿真版 ApexNav 更像是在“算法理想条件”下运行。

---

## 3. 真机版 ApexNav 是怎么工作的

### 3.1 真机入口

真机相关入口主要有：

- `scripts/run_go2_platform_bridge_real.sh`
- `scripts/go2_fastlio_bridge.py`
- `scripts/run_real_perception.sh`
- `real_world_test_example/real_world_test_habitat.py`
- `scripts/run_exploration_real.sh`
- `src/planner/exploration_manager/src/exploration_fsm_traj.cpp`
- `src/planner/trajectory_manager/src/traj_server.cpp`

### 3.2 真机状态机切换点

`src/planner/exploration_manager/src/exploration_node.cpp` 会根据参数 `is_real_world` 选择：

- `false`：`ExplorationFSM`
- `true`：`ExplorationFSMReal`

真机版不是发布离散 action，而是：

1. `ExplorationFSMReal` 决定下一段局部目标
2. 调用规划器生成连续轨迹
3. 通过 `/planning/trajectory` 发给 `traj_server`
4. `traj_server` 再把轨迹跟踪成 `/cmd_vel`
5. `/cmd_vel` 经过 GO2 bridge 发送到底层

### 3.3 主机和 GO2 的职责边界

当前架构里，职责分工很明确。

#### GO2 侧负责

- ROS Master
- Livox 驱动
- FAST_LIO
- RealSense
- Unitree 网络控制接口

#### 主机负责

- ApexNav 规划与探索
- VLM 四服务
- 图像桥接与真机感知节点
- Odom / sensor pose 语义桥接
- RViz 可视化

### 3.4 为什么真机一定要桥接

仿真里，“算法想要什么输入，仿真器基本就直接给什么输入”。  
真机里不是这样。

真实机器人给出的通常是：

- 某个定位算法的参考位姿
- 某个物理安装位置的相机数据
- 某个底层控制接口能接受的速度指令

而 ApexNav 想要的则是：

- 机器人中心在世界系下的位置
- 相机在世界系下的位置
- 和 RGB 对齐的深度
- 一个在 2D 世界里可解释的轨迹执行接口

中间语义不对齐，所以必须桥接。

---

## 4. 定位 Sim2Real

定位是整个 Sim2Real 里最容易被低估的部分。

### 4.1 仿真里的定位

仿真中，Habitat 直接给出：

- `/habitat/odom`
- `/habitat/sensor_pose`

这些位姿天然满足 ApexNav 所需语义：

- 世界系一致
- 相机位姿可信
- 时间戳一致
- 不需要额外解释 “这个 pose 到底表示谁”

这意味着：

- 算法几乎不用考虑里程计语义歧义
- 也不需要写单独的位姿桥接节点

### 4.2 真机里的定位输入并不等于 ApexNav 所需输入

当前 GO2 侧实际提供的是 FAST_LIO 的 `/Odometry`。

但 `/Odometry` 本身并不能直接拿来替代：

- `/apexnav/odom`
- `/apexnav/sensor_pose`

原因有 3 个。

#### 原因 1：`/Odometry` 的 child frame 语义不一定等于机器人中心

LIO 输出的位姿通常是围绕其内部参考系或激光参考系组织的。  
而 ApexNav 的 2D 规划希望看到的是近似“机器人中心”的 `base_link`。

#### 原因 2：相机和 LIO 不是同一个物理位置

真实机器人上：

- 激光在一个地方
- 相机在另一个地方
- 机器人几何中心又在第三个参考点附近

如果直接把 LIO pose 当成相机 pose，会导致：

- 深度点云投影偏
- 目标点云偏
- 建图高度和障碍位置都偏

#### 原因 3：2D 规划不喜欢真实机身的 roll / pitch 抖动

四足机器人真实行走时，机身会有 roll / pitch 摆动。  
如果把这种姿态完整送入 2D 规划和地图投影，地图会抖、障碍会漂、局部目标会不稳定。

### 4.3 当前仓库如何做定位桥接

核心实现是 `scripts/go2_fastlio_bridge.py`。

它做了 3 件事。

#### 第 1 步：把 LIO 位姿换算成 `world -> base_link`

桥接节点会读取：

- 输入 `/Odometry`
- `base_to_lio` 外参

然后用矩阵关系把 `world -> lio_link` 转成 `world -> base_link`，发布成：

- `/apexnav/odom`

这一步的关键意义是：

- ApexNav 看到的 odom 终于变成了“机器人中心语义”，而不是“某个定位参考点语义”。

#### 第 2 步：可选 flatten 掉 base 的 roll / pitch

如果开启 `flatten_roll_pitch`：

- 保留平移
- 只保留 yaw
- 把 roll / pitch 清掉

这么做的意义不是“伪造姿态”，而是为了让：

- 2D 地图
- 2D 路径规划
- 2D 障碍判断

都基于一个近似水平的机器人参考系工作。

这对 GO2 这种会自然晃动的四足平台尤其重要。

#### 第 3 步：从 TF 推导 `world -> camera_color_optical_frame`

桥接节点进一步读取：

- `base_link -> camera_link`
- `camera_link -> camera_color_optical_frame`

然后计算：

```text
world -> base_link -> camera_link -> camera_color_optical_frame
```

最终发布：

- `/apexnav/sensor_pose`

### 4.4 为什么 `/apexnav/sensor_pose` 不能偷懒用 base pose

这是很多真机系统第一次迁移都会踩的坑。

假设你偷懒，直接令：

- `/apexnav/sensor_pose = /apexnav/odom`

那会直接导致：

1. 深度点云投影原点错
2. 相机视轴方向错
3. 目标点云世界坐标错
4. 物体是否“在相机视野内”的判断错
5. 地面和障碍的高度判断错

这些错不会只体现为“位置偏一点”，而是会放大成：

- 地图建不出来
- 前沿找不到
- 目标点云漂移

### 4.5 这次迁移中定位相关的真实问题

你们这次最典型的定位/TF 相关问题包括：

- `/apexnav/sensor_pose` 虽然有话题，但语义最初不稳定
- `camera_link -> camera_color_optical_frame` 必须真正可查到
- `BASE_TO_CAMERA_PITCH` 不补，地图高度过滤会明显错
- `FLATTEN_BASE_ROLL_PITCH=true` 后，2D 规划和建图更稳定

### 4.6 定位 Sim2Real 的结论

定位从 sim 到 real 不是“把 `/habitat/odom` 换成 `/Odometry`”这么简单，而是：

- 从“真值位姿直接可用”
- 变成“先把真实定位语义变成 ApexNav 可用语义”

这一步没有做好，后面所有模块都会表现得像算法出错。

---

## 5. 建图 Sim2Real

建图是这次 GO2 真机适配里最敏感的一环。

### 5.1 仿真深度输入的特点

Habitat 深度对 ApexNav 来说几乎是“理想深度”：

- 深度无物理噪声
- 与相机位姿严格同步
- 内参固定
- 没有 USB 带宽问题
- 没有压缩解压问题

因此仿真中的地图生成逻辑很少会被输入层拖后腿。

### 5.2 真机深度输入的问题

RealSense 在真机上带来的复杂度要大得多。

#### 问题 1：深度噪声

- 边缘飞点
- 远距离深度不稳定
- 反光和纹理不足区域缺测

#### 问题 2：对齐问题

- ApexNav 需要的是“与 RGB 对齐的深度”
- 如果深度不是 aligned 到彩色相机，那后续 mask 投点云会错位

#### 问题 3：帧率和带宽约束

- 真实相机分辨率越高，不一定系统越稳定
- 真机更需要平衡图像质量、帧率、CPU 解压负担、网络和整体延迟

#### 问题 4：相机安装俯角

- 同一张深度图，在仿真里相机姿态默认正确
- 在真机里，只要俯角配置偏一点，点云落点就会明显偏

#### 问题 5：地面与障碍过滤高度区间

- 真机里 MapROS 会根据相机高度、地面估计和过滤阈值筛点
- 一旦相机高度估错，可能整帧点都被过滤掉

### 5.3 `MapROS` 在真实模式下做了什么适配

当前实现位于 `src/planner/plan_env/src/map_ros.cpp`。

和仿真相比，真实模式至少做了下面这些调整。

#### 1. 更大的 depth/pose 同步窗口

仿真默认同步很紧。  
真机默认把 `sync_max_interval` 放宽到更大的范围，因为：

- RGB / Depth / sensor pose 时间戳不可能像仿真那样完美一致
- 过严的同步会让很多帧直接被丢掉

#### 2. 不同的离群点和地面过滤参数

真实模式下：

- obstacle filter 的邻域参数更宽松
- ground filter 的邻域参数也更适合真实点云

原因是：

- 真机点云稀疏、带噪
- 如果沿用仿真里的强过滤，会把太多本来有用的点删掉

#### 3. 支持 camera-height floor 估计

真实模式允许基于相机距地高度推断地面相对高度。  
这对前向安装的 RGB-D 相机尤其关键。

#### 4. 真实模式默认关闭“必须大俯角才更新目标点云”的约束

仿真里相机往往是向下观察，真机里相机通常偏前向。  
所以真实模式下：

- `min_object_camera_pitch` 默认更低

这能避免前向相机在正常观察目标时，被错误地判定为“不应更新目标点云”。

#### 5. 更贴近真实机的深度范围

真实模式下会显式使用：

- 深度最小距离
- 深度最大距离
- 原始深度是否为 mm
- 深度缩放系数

这些都是仿真里几乎不需要多想、真机里必须认真处理的参数。

### 5.4 这次迁移中建图失败的几个典型症状

#### 症状 1：`height_kept=0`

这表示：

- 深度点确实来了
- 但经过体素化、高度过滤、离群点过滤后，最终 2D 建图可用点为 0

这一般意味着：

- 相机姿态错
- 高度范围错
- 相机高度错

#### 症状 2：`No coverable frontier`

这常常不是 frontier 搜索逻辑错，而是：

- 可用地图没有真正建立出来
- 起点周围全是 unknown
- 规划器没看到可通行边界

#### 症状 3：只建一半地图

这通常意味着：

- 相机朝向配置与真实视场不一致
- 机身姿态或光学坐标语义不对
- 某一侧点被系统性投偏或过滤掉

#### 症状 4：RViz 里根本没有建图

优先排查顺序应该是：

1. 深度话题是否真的有消息
2. `/apexnav/sensor_pose` 是否真的正确
3. `camera_info` 是否与当前深度分辨率一致
4. 地图过滤是否把点全删掉了

### 5.5 为什么你们这次会出现 `height_kept=0`

从排障过程看，根因不是某个单点 bug，而是多个因素叠加：

- 最初相机俯角不对
- `sensor_pose` 语义必须是真实相机位姿
- 真实前向相机与仿真默认相机几何关系不同
- 地面高度估计需要配合真实安装高度

这些因素一旦同时偏掉，MapROS 的结果就是：

- 深度点有，但可用建图点为 0

### 5.6 建图 Sim2Real 的结论

真机建图失败，往往不是“前沿算法有问题”，而是“深度投影和坐标系语义错了”。  
这是 Sim2Real 里最重要的一个经验结论。

---

## 6. 感知与语义 Sim2Real

### 6.1 哪些感知模块是复用的

无论仿真还是真机，ApexNav 的语义感知大框架基本一致：

- YOLOv7
- GroundingDINO
- SAM
- BLIP2
- 可选 LLM

它们负责：

- 目标检测
- 目标分割
- 图像语义匹配
- 房间或语义提示融合

所以从算法功能上看，感知主干并没有因为换 GO2 而推翻重来。

### 6.2 真机感知节点多承担了什么职责

当前真机感知主入口是 `real_world_test_example/real_world_test_habitat.py`，由 `scripts/run_real_perception.sh` 启动。

它在真机里承担的职责远比仿真里重。

至少包括：

1. 订阅 RGB、Depth、`sensor_pose`
2. 做近似时间同步
3. 把检测 mask 投成 3D 点云
4. 再把局部相机点云转到世界系
5. 发布：
   - `/detector/clouds_with_scores`
   - `/detector/detect_img`
   - `/blip2/cosine_score`
   - `/detector/confidence_threshold`

也就是说，真机里感知节点不只是“跑 detector”，而是感知、几何投影、时间同步和可视化发布的综合节点。

### 6.3 为什么真机里要额外加 compressed 图像桥

你们这次真实排障已经证明了：

- 原始 raw 图像链路在当前环境下并不总是稳定
- 感知节点容易因为拿不到连续 RGB/Depth 而表现成“检测器挂了”

因此当前方案改成：

- 先订阅 `compressed` / `compressedDepth`
- 在主机本地解压
- 再发布到 `/apexnav/perception/*`

这么做的意义有两个：

1. 提高主机侧感知输入稳定性
2. 让规划侧和感知侧都统一消费桥接后的图像

### 6.4 真实部署里，感知为什么比仿真更脆弱

因为真机多了仿真里几乎没有的四类问题：

- 输入断流
- 时间不同步
- 深度噪声
- 模型服务虽然起了，但没有真正拿到有效输入

于是你们看到的典型现象是：

- `detect_img` 突然没了
- BLIP2 分数不刷新
- VLM 服务端口在，但前端节点没输出

### 6.5 你们这次遇到的几个典型感知问题

#### 问题 1：`detect_img` 之前有，后来突然没了

这不是 detector 必然挂了，更常见是：

- 输入 RGB/Depth 断了
- 同步没有匹配到
- 感知节点闪退

#### 问题 2：BLIP2 语义值不显示

这通常意味着：

- 感知节点没有持续跑到 `sync_value_callback`
- 或者 RGB 与 pose 时间差太大，被主动跳过

#### 问题 3：终端 4 没输出日志，看起来像“四个模型都不行了”

实际上要分清两层：

- VLM 服务层是否在监听端口
- 真机感知前端是否真的在消费图像并请求它们

很多时候模型服务没挂，挂的是前端输入链。

### 6.6 如何判断感知真的正常

不要只看“有没有检测框”。

更稳妥的判断标准是：

- 桥接后的 RGB/Depth 都持续有消息
- `/detector/detect_img` 持续刷新
- `/detector/clouds_with_scores` 持续刷新
- `/blip2/cosine_score` 持续刷新
- `real_world_node.log` 没有持续错误

### 6.7 感知 Sim2Real 的结论

从仿真到真机，语义模型本体可以复用，但“感知节点”已经从一个相对轻量的仿真前端，变成了一个必须同时处理：

- 输入桥接
- 同步
- 检测
- 几何投影
- 语义值发布

的复杂中间层。

---

## 7. 规划与探索策略 Sim2Real

### 7.1 哪些规划思想没有变

无论仿真还是真机，ApexNav 核心仍然是：

- 维护 frontier
- 维护 object map
- 维护 value / confidence
- 在 frontier exploration 和 object-driven search 间切换
- 可选 Hybrid / TSP 策略

换句话说，ApexNav 最核心的“下一步去哪”逻辑，并没有因为上真机而被推翻。

### 7.2 哪些规划接口变了

变化主要发生在状态机和执行接口层。

#### 仿真

- 规划后更接近发布离散 action
- 环境执行端近似理想

#### 真机

- 规划不再直接出 action
- 而是：
  - 找 next best point
  - 选 local target
  - 生成连续轨迹
  - 交由 `traj_server` 跟踪

### 7.3 `ExplorationFSMReal` 相比仿真的关键变化

真实状态机增加了仿真里不需要或不那么重要的内容：

- `WAIT_TRIGGER` 支持自动启动
- 可等待初始化扫描完成
- `PLAN_TRAJ / EXEC_TRAJ / REPLAN` 明确分离
- 支持 trajectory timeout
- 支持 frontier changed 后重规划
- 支持 `odom far from traj` 安全停

这说明真机版状态机本质上已经不再是“仿真动作代理”，而是一套真正面向连续轨迹执行的系统。

### 7.4 为什么仿真里“转两圈”更像初始化观测，而不只是动作

仿真初始化转圈的意义不是为了炫技，而是为了：

- 让 agent 在起步前获取周围更多观测
- 尽快建立起点附近可通行空间
- 让探索器不至于一上来就被 unknown 困住

在仿真里，这种初始化观测动作很便宜，因为：

- 旋转几乎无代价
- 视野更新稳定
- 地图更新及时

### 7.5 真机为什么不转圈或转圈不足时更容易起步失败

真机没有仿真那种“天然良好初始化条件”。

如果一开始不做足够的初始观察，可能出现：

- 起点周围自由空间还没建出来
- 前方还是 unknown
- 规划器觉得无 passable frontier

这就是你们之前观察到：

- 人工让 GO2 转一转或动一动，后面反而能跑起来

### 7.6 为什么“TSP 慢”不是当前主矛盾

从当前日志看：

- TSP 求解本身耗时并不大
- 真正导致系统表现不好的，是轨迹执行期间不断被：
  - frontier changed
  - odom far from traj
  - safety stop

打断

因此主观上看起来像“全局换目标慢”，实际上更像：

- 规划刚发出去
- 执行层跟不上
- 又被 stop
- 又触发新一轮重规划

### 7.7 真机规划层为什么更宽容地处理起点碰撞和 unknown

真实地图不可能像仿真那样一开始就干净。  
所以当前真实搜索逻辑已经增加了更宽容的策略：

- `allow_unknown_near_start`
- `repair_colliding_start`
- 起点附近 unknown 放宽
- colliding start 邻域搜索修复

这类策略的核心思想是：

- 真机局部地图初期不完美时，不要立刻把系统判死

### 7.8 规划 Sim2Real 的结论

从 sim 到 real，规划算法主干没有被推翻；真正变化的是：

- 从离散 action 走向连续轨迹
- 从理想地图走向噪声地图
- 从理想执行走向有误差的执行闭环

因此真机规划表现不佳时，不能立刻得出“探索策略不行”的结论。

---

## 8. 控制执行 Sim2Real

控制执行是这次 GO2 真实部署里最容易掩盖真实算法表现的部分。

### 8.1 仿真里的执行为什么轻松

仿真执行具有两个关键特征：

1. 指令消费链很短
2. 执行误差很小

无论是离散 action 还是 `/cmd_vel`，Habitat 基本都会按设计方式移动。  
这让规划器几乎不需要为“底层死区”和“跟踪滞后”操太多心。

### 8.2 真机控制链是什么样的

当前真机控制链是：

```text
ExplorationFSMReal
  -> 生成局部轨迹
  -> /planning/trajectory

traj_server
  -> MPC / 跟踪逻辑
  -> /cmd_vel

go2_control_bridge
  -> 限幅 / 超时 / 最小转向速度
  -> Unitree 网络控制

GO2 底层步态
  -> 真正产生机体运动
```

和仿真相比，真机多了两层：

- 轨迹跟踪器
- GO2 底层控制适配器

### 8.3 `traj_server` 在真机里做了什么

`traj_server` 不是简单地把轨迹坐标丢给机器人，而是承担了：

- 订阅轨迹
- 订阅 odom
- 跟踪轨迹并计算速度命令
- 初始化扫描
- emergency stop
- 到目标角度时单独旋转
- 轨迹结束后清零速度

这已经是一个真正的执行层，而不是薄薄的转发层。

### 8.4 为什么 GO2 会“扭来扭去，不动”

这是这次真实部署里最核心的问题之一。

根因通常不是单点，而是叠加效应：

#### 因素 1：角速度太小，GO2 只晃身体不迈腿

四足机器人和仿真点质量完全不同。  
在小角速度下，GO2 可能只产生姿态摆动，不真正形成稳定转向步态。

#### 因素 2：线速度和角速度组合不适合当前步态

如果转向时线速度过低或角速度变化太快，GO2 会表现出：

- 犹豫
- 晃动
- 小范围来回修正

#### 因素 3：轨迹误差触发安全停

当日志持续出现：

- `Odom far from traj after grace period. Stop!!!`

说明执行层认为实际机体偏离轨迹过大，于是主动停掉当前轨迹。

接下来系统又会：

- 重新规划
- 再次跟踪
- 再次偏离

主观体验就是“扭来扭去、老在重来”。

### 8.5 为什么到目标后不停，甚至继续转圈

早期如果 stop 只停了“当前轨迹”但没清掉“目标角旋转状态”，系统就可能出现：

- 轨迹结束了，但仍在执行 target-angle rotation
- 甚至 stop 后仍保留旧状态

现在的修复思路是：

- stop 时同时清轨迹、清 target-angle 状态、立即发零速度

### 8.6 为什么一开始 GO2 不动

你们观察到的“必须人为转一下它才动”，本质上多半不是单纯控制器 bug，而是：

- 初始建图不充分
- 起点周围没有可靠自由空间
- 局部目标刚好落在不稳定区域
- 机体又对小速度命令不敏感

因此系统会表现出：

- 看起来像在发命令
- 但底层没形成有效步态

这也是为什么初始化扫描很重要。

### 8.7 为什么控制误差最容易掩盖算法真实表现

因为一旦执行层不稳定，表层现象会全部错位：

- 你看到目标了却不接近
- 你看到路径大致对但机器人不跟
- 你看到规划不断重算却以为是 TSP 问题

但实际根因可能只是：

- 轨迹跟踪误差太大
- 指令超时
- GO2 步态对低速转向不敏感

### 8.8 控制 Sim2Real 的结论

真机部署中，控制执行链不是一个“实现细节”，而是决定 ApexNav 最终行为是否看起来像“真正智能体”的关键层。

如果这层不稳，再好的语义探索策略也会被表现成“机器人傻、不接近目标、老在乱晃”。

---

## 9. 这次 Sim2Real 迁移中做过的实改点

这一节只总结代码与脚本层面已经做过的适配，不讨论所有运行现象。

### 9.1 真实状态机支持自动启动 VLN

当前 `ExplorationFSMReal` 支持：

- 自动进入 `WAIT_TRIGGER`
- 自动延时进入 `PLAN_TRAJ`
- 不再强依赖 RViz 手工 `2D Nav Goal`

这使真机流程更接近“启动即可执行”。

### 9.2 `traj_server` 增加初始化扫描完成信号

当前 `traj_server` 会发布：

- `/traj_server/init_done`

真实 FSM 可以等它完成，再自动开始探索。  
这解决了“规划比建图预热更快启动”的时序问题。

### 9.3 更适合 GO2 的初始化扫描逻辑

为了适配 GO2，这次真实扫描逻辑增加了：

- 高频率发 `cmd_vel`
- 卡住时 boost 转速
- 必要时加一点前进速度
- 超时强制结束，防止死锁

这是一个非常典型的 Sim2Real 改动：  
同样叫“初始化扫描”，真机和仿真的动作设计完全不同。

### 9.4 stop 行为改成真正全停

真实系统里 stop 必须同时清掉：

- active trajectory
- target-angle rotation
- 上一拍平滑指令状态

否则你就会得到“明明停了却还在转”的伪停止行为。

### 9.5 `FrontierMap2D` 越界保护

真实地图比仿真地图更容易触发边界 case。  
这次已经对 frontier 搜索相关链路加了边界保护，修复了偶发段错误。

### 9.6 `SDFMap2D` 边界保护

真实深度点写图时，更新区域和清除区域的边界 case 比仿真多得多。  
`SDFMap2D::inputDepthCloud2D()` 及相关链路已经补上保护。

### 9.7 感知图像桥接

当前真实感知默认走本地 compressed 解压桥，解决 raw 图像链路不稳定导致的：

- detect_img 消失
- BLIP2 不更新
- 终端 4 偶发闪退

### 9.8 自动读取 camera intrinsics

真实分辨率可以切换，手工维护内参很容易出错。  
所以当前 `run_exploration_real.sh` 已支持从 `camera_info` 自动解析：

- `fx`
- `fy`
- `cx`
- `cy`

### 9.9 真机搜索与建图参数放宽

真实系统已相对仿真做过放宽：

- frontier 搜索时间
- relaxed success distance
- allow unknown near start
- colliding start repair
- map sync 容忍
- object camera pitch

### 9.10 这一节的核心结论

Sim2Real 绝对不是“只改 launch 文件”。  
这次真正改动的是：

- 输入桥接层
- 感知桥接层
- 真实状态机
- 轨迹执行层
- 若干地图和 frontier 稳定性逻辑

也就是说，真机版 ApexNav 已经是一套明显比仿真版更完整的系统工程实现。

---

## 10. 最终结论

最后用几条最重要的结论收束全文。

### 10.1 ApexNav 的语义探索核心算法基本复用

从仿真到真机，ApexNav 的核心探索思想没有推翻重来：

- 语义目标引导
- frontier exploration
- object map
- semantic value fusion
- Hybrid / TSP 策略

这些都还在。

### 10.2 真正变化大的，是输入和执行接口

变化最大的不是“去哪里”的算法，而是：

- 机器人中心位姿怎么定义
- 相机位姿怎么得到
- 深度怎么对齐、投影、过滤
- 轨迹怎么被真实机器人执行

### 10.3 Sim2Real 的难点主要在 3 个地方

1. 位姿语义
2. 深度建图
3. 执行闭环

这三项只要有一项没处理好，表面上都会像“算法坏了”。

### 10.4 真机上的失败症状，经常不是表面看起来那回事

例如：

- `No coverable frontier`
  - 常常不是 frontier 算法坏，而是地图没建出来
- 看到目标却不接近
  - 常常不是语义策略坏，而是执行层反复 stop
- `detect_img` 没了
  - 常常不是 detector 服务挂，而是前端图像链断了

### 10.5 当前 GO2 版本已经完成第一轮可落地 Sim2Real

这套系统已经从“论文仿真逻辑”进化到了“可在 GO2 上真实运行的系统”：

- 能接真实定位
- 能接真实 RGB-D
- 能做真实建图
- 能进行真实轨迹跟踪
- 能在看到目标后进行实机对象导航

但这不意味着已经完全稳定。

### 10.6 后续继续优化时，优先顺序应该是什么

如果后面继续迭代，建议优先级是：

1. 提升 GO2 轨迹跟踪稳定性
2. 继续减少 `odom far from traj` 触发频率
3. 进一步稳住图像和深度输入链
4. 最后才考虑继续调 TSP 频率或更复杂的语义策略

因为当前系统的主要短板，已经不是“探索思想不够强”，而是“真实世界闭环还不够稳”。

---

## 附录：关键实现文件索引

如果想把本文中的结论和当前代码逐一对应，建议优先读下面这些文件。

### A. 仿真侧

- `src/planner/exploration_manager/launch/exploration.launch`
  - 仿真默认入口，话题语义基线
- `src/planner/exploration_manager/src/exploration_fsm.cpp`
  - 仿真状态机、离散动作规划逻辑
- `habitat_vel_control.py`
  - Habitat 速度执行、仿真输入输出接口

### B. 真机侧

- `src/planner/exploration_manager/launch/exploration_traj_real.launch`
  - 真机 launch 入口、参数注入和节点拼装
- `scripts/run_exploration_real.sh`
  - 真机主启动脚本、自动内参与真实参数收口
- `src/planner/exploration_manager/src/exploration_fsm_traj.cpp`
  - 真机状态机、自动启动、重规划、mission complete 和 safety stop
- `src/planner/trajectory_manager/src/traj_server.cpp`
  - 初始化扫描、MPC 跟踪、`cmd_vel` 输出、紧急停止

### C. 定位与桥接

- `scripts/run_go2_platform_bridge_real.sh`
  - GO2 平台桥接统一入口
- `scripts/go2_fastlio_bridge.py`
  - LIO odom 到 ApexNav odom / sensor pose 的语义转换

### D. 建图与搜索

- `src/planner/plan_env/src/map_ros.cpp`
  - 真实模式下的深度同步、过滤、点云投影和对象点云接入
- `src/planner/path_searching/src/kino_astar.cpp`
  - 真机起点 unknown / colliding start 宽容策略
- `src/planner/exploration_manager/src/exploration_manager.cpp`
  - Hybrid / TSP / frontier 选择逻辑
- `src/planner/exploration_manager/launch/algorithm_traj.xml`
  - 真实模式下的搜索、重规划、建图参数入口

### E. 感知侧

- `scripts/run_real_perception.sh`
  - 图像桥接、前置检查、真机感知启动
- `real_world_test_example/real_world_test_habitat.py`
  - 检测框、目标点云、ITM 分数、标签输入
- `scripts/run_vlm_real.sh`
  - VLM 四服务的真实启动方式
