# coding-guidelines

# 编码规范与性能（coding-guidelines）

覆盖主题：SV 编码规范、SV 性能规范、UVM 规范、UVM 性能规范。

这份清单可以直接当评审表用（`anti-patterns.md` 是它的可执行版）。

---

## 1. UVM Do's / Don'ts

### Do's

- 类定义在 **package** 内；**一类一文件**（`<class>.svh`）
- 用 factory 注册宏（`uvm_object_utils` / `uvm_component_utils` / `_param_utils`）
- 用消息宏（`uvm_info/warning/error/fatal`）
- `uvm_object` 构造函数**总要传 name**
- **手写** `do_copy()/do_compare()/do_print()/do_pack()/do_unpack()`
- 用 `sequence.start(sequencer)` 启动序列
- 用 `start_item()/finish_item()` 发 item
- 用 `uvm_config_db`** API**
- **每个 agent 一个配置类**
- 用 phase **objection** 机制
- 用 `phase_ready_to_end()`
- transactor 用 `run_phase()`
- test 用 reset/configure/main/shutdown 分段 phase

### Don'ts

- 同一个类 `include` 到多处
- 构造函数除 name/parent 外的参数
- **字段自动化宏**（`uvm_field_*`）
- 从 UVM 基类派生的组件里调 `super.build_phase()`
- `uvm_comparer` 策略类
- **sequence list / default sequence**
- **sequence 宏（**`uvm_do`** 家族）**
- sequence 里的 `pre_body()/post_body()`
- sequence 里显式耗时（`#delay`）
- `set/get_config_string/_int/_object()`
- `uvm_resource_db` API
- **callback**
- **用户自定义 phase**
- phase jumping / phase domains
- 每事务 raise/drop objection

---

## 2. SystemVerilog 规范

### 排版

- 缩进 **2-3 空格**，**不用 tab**（不同编辑器 tab 宽度不同，格式会崩）。
- **一行一条声明/语句**。
- `if/else/for/while` 体**必须 **`begin-end`，即使只有一行（省掉"只有第一句受条件控制"的经典错误）。
- 布尔表达式**加括号**分组：`if ((a==b) && (b > (c*2)))`。
- 行长约 **80 列**，在逻辑断点折行。

### 命名

| 后缀 | 含义 |
| --- | --- |
| `_t` | typedef 类型 |
| `_e` | 枚举 |
| `_h` | 类句柄 |
| `_m` | protected 成员 |
| `_cfg` | 配置对象句柄 |
| `_ap` | analysis port |
| `_group` | covergroup |

- 全小写 + 下划线（`axi_fabric_scoreboard_error`），不用 CamelCase。
- 类型用**描述性 typedef**：`typedef bit [23:0] audio_sample_t;` 而不是裸 `bit [23:0]`。

### 结构

- 方法/类/包用 **end label**：`endfunction: do_compare`、`endclass: bus_driver`、`endpackage: bus_pkg`。
- **一个类一个文件**，只在唯一一个包里 `include`。
- **不在 **`$unit`** 放代码**；不 `include` 到多个作用域（会被当成不同类型）。
- 不用通配索引的关联数组（`aa[*]` 之类），行为难预测。
- **不用 **`#0`** 延迟**；不依赖静态初始化顺序。
- `$cast()` / `randomize()` 的返回值**必须检查**；方法调用状态用 `if` 判断而不是 `assert`。
- covergroup 包在类里；只用 `sample()` 采样；coverpoint/cross 必须命名。

---

## 3. 宏的成本收益

| 宏 | 判定 | 理由 |
| --- | --- | --- |
| `uvm_object_utils` / `uvm_component_utils` / `_param_utils` | **必用** | 提供 `type_id`、`get_type()`、`create()`；注册零运行时开销 |
| `uvm_sequence_utils` / `uvm_sequencer_utils` | **不用** | 老式注册，已被 `uvm_object_utils` 取代 |
| `uvm_info/warning/error/fatal` | **必用** | 先过滤再拼串，省性能；带文件行号 |
| `uvm_field_int/object/array_*` | **禁用** | 展开几百行不可读代码；触发 auto-configuration；与配置库同名会互相污染；`compare` 从 2 次调用变 45 次 |
| `uvm_do` / `uvm_do_on` / `uvm_do_with` / `uvm_rand_send*` / `uvm_send` / `uvm_create` | **禁用** | 18 个宏记不全；隐式 create/randomize/仲裁；出错无法定位；有些场景功能不够 |
| `uvm_declare_p_sequencer` | 可用 | 只是把 `p_sequencer` 做成带类型的句柄，语义清晰 |

**结论**：注册宏与消息宏用足；字段宏与 do 系列宏一律不用，改手写。

---

## 4. 性能规范

分两个阶段：**build/connect**（组件越多越明显）与 **run-time**。

### 4.1 建环境阶段

| 反模式 | 代价 | 替代 |
| --- | --- | --- |
| 字段宏 + `super.build_phase()` → auto-configuration | VERY expensive，随组件数不 scale；还引入配置库同名污染 | 显式 `config_db#(cfg)::get` + `if` 分支建组件 |
| 大量 `config_db` 条目（每个参数一条） | 配置库查找是正则+层次匹配，**随条目数指数恶化** | 一个 agent 一个 cfg 对象，一次 `set()` |
| 每个driver/monitor 各自 `get()` | 重复昂贵查找 | 只在 agent 层 `get()` 一次，句柄下传 |
| 10 个以内组件 | 影响小 | 不必过度优化 |

量级参考：把 4 条配置合并成 1 条，`set`+`get` 调用从 7 次降到 3 次；组件多、层次深的环境里累积开销显著。

### 4.2 运行时

| 主题 | 规则 |
| --- | --- |
| **constraint** | 用 `inside` 代替 `dist`（dist 要解分布，贵）；用位选 `addr[1:0]==0` 代替 `addr%4==0`；**不要**在 constraint 里用 `foreach` 生成大数组内容（放 `post_randomize()`）；**不要**在 constraint 里做乘法算长度；用最小位宽类型；用状态条件写进 constraint 代替 `constraint_mode()`/`rand_mode()` 动态开关 |
| **covergroup** | 禁止 `@(posedge clk)` + `iff` 采样；用显式 `sample()`；设计 user bins 把 bin 数压下来（8bit → 256 bin 是灾难）；裁剪 cross |
| **assertion** | 触发条件必须**唯一**（`$rose(req)` 而不是 `req`），否则同一属性多重求值：既错又慢 |
| **objection** | 不在 driver/monitor 里 raise/drop；不用 `drain_time`（除非顶层的必要等待） |
| **消息** | 高频路径不开 `UVM_HIGH`；用 `uvm_report_enabled()` 保护重字符串 |
| **callback** | 不用（注册开销 + 顺序问题），改 factory override / 派生 / 委托 |

### 4.3 一个具体的"慢随机"例子

慢写法：`length` 与数组大小都随机、constraint 里算 `3*length`、`foreach` 在 constraint 里逐元素随机。
快写法：尺寸从其它属性**算出**（不随机）、数组内容在 `post_randomize()` 里用 `$urandom_range` 填、只剩一个 `bit` 真正随机。

结论：**随机化只留给真正需要搜空间的变量**；能算的就不要随机。

---

## 5. 评审时的"停手线"

出现下面任一情况，**不要继续加功能**，先修：

- 有字段宏或 `uvm_do`（改写成显式调用，半小时的事，省几周的调试）
- 有 `set_config_int/string/object` 或 `resource_db`（迁移到 `config_db#(cfg)`）
- scoreboard 里有 DUT 层次引用（拆掉，改接 monitor）
- 一个 test 里出现 5 个以上 `config_db::set` 到同一个 agent（合并成 cfg 对象）
- driver/monitor 里有 objection（挪到 test / `phase_ready_to_end`）
- sequence 里有 `#delay`（挪到 item 字段）
- covergroup 有 `@(posedge clk)`（改 `sample()`）
- 有自定义 phase（删掉，用 fork/join + barrier）
