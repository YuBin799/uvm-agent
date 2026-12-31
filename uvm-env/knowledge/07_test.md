# 07\_test

# Test —— 实现规范

## 0. 一句话定位

Test 是**整棵 testbench 的构建起点和唯一的"测试意图"载体**：它在 build 阶段决定拓扑（override + 配置 + 虚拟接口），在 run 阶段决定跑哪些 sequence，并唯一负责"什么时候可以结束"。

## 1. 职责边界

| 必须做 | 绝不做 | 边界外 |
| --- | --- | --- |
| 设 factory override（在建对象之前） | 在 build 里启动 sequence（build 是零时间函数） | 激励 → sequence |
| 创建并填写**所有** cfg 对象（含子 cfg） | 在 run 里 `new` 组件或 cfg | 结构 → env/agent |
| 把 HDL 顶层的 vif 取来塞进 cfg | 直接驱动 DUT 或连接 TLM | 连接 → env/agent |
| 创建 env，并把 env cfg 下发 | 做逐事务的检查 | 判决 → scoreboard |
| 在 `run_phase`：create vseq → 注入句柄 → raise → start → drop | 用 `default_sequence` 启动 | 启动方式 → 显式 `start()` |
| 唯一持有 objection（及 drain\_time 若需要） | 每个事务 raise/drop 一次 | 结束控制 |

## 2. 两类 test 的分工

| 类 | 承担 |
| --- | --- |
| `xxx_test_base extends uvm_test` | 全部 build 阶段工作：override、建 cfg、取 vif、下发 env cfg、建 env；常用配置放进可 overload 的 `virtual function configure_xxx(cfg)` |
| `xxx_smoke_test extends xxx_test_base` | **只**实现 `build_phase`（调 `super.build_phase()`）与 `run_phase`（选序列） |

> 判据：两个 test 的 `build_phase` 如果成段重复同一套配置逻辑，说明该逻辑应上移到 base test，或搬进 `configure_*()` 虚函数。

## 3. 按阶段的实现步骤

| 阶段 | 做什么 |
| --- | --- |
| `new` | 仅 `name`/`parent` |
| `build_phase`（base） | ① override ② `create` env cfg 与各 agent cfg ③ `configure_*(cfg)` 填参数 ④ 从 config\_db `get` 各 BFM vif 塞进 agent cfg ⑤ 把 agent cfg 挂进 env cfg ⑥ `set(this, "*", "env_cfg", m_env_cfg)` ⑦ `create` env |
| `build_phase`（派生） | 只写 `super.build_phase(phase);` + 改 cfg 的少数几行 |
| `configure_phase` / `main_phase` | 需要分阶段流程时，用 `reset → configure → main → shutdown`，不要用 pre/post 变体 |
| `run_phase` | create vseq → 赋句柄 → `raise_objection(this, "描述")` → `vseq.start(...)` → `drop_objection(this, "描述")` |
| `check_phase` | 可选：汇总全局判据（多数放在 scoreboard） |

## 4. 代码骨架

```systemverilog
class bus_test_base extends uvm_test;
  `uvm_component_utils(bus_test_base)

  bus_env      m_env;
  bus_env_cfg  m_env_cfg;
  bus_agent_cfg m_bus_cfg;
  gpio_agent_cfg m_gpio_cfg;

  function new(string name = "bus_test_base", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  // 可被派生 test overload：不同 test 只在这里改配置
  virtual function void configure_bus_agent(bus_agent_cfg cfg);
    cfg.active                 = UVM_ACTIVE;
    cfg.has_functional_coverage = 0;
    cfg.err_inject_en           = 1'b0;
  endfunction

  function void build_phase(uvm_phase phase);
    // ① factory override 必须在建对象之前
    // bus_driver::type_id::set_type_override(err_driver::get_type());

    // ② 建 cfg
    m_env_cfg  = bus_env_cfg ::type_id::create("m_env_cfg");
    m_bus_cfg  = bus_agent_cfg::type_id::create("m_bus_cfg");
    m_gpio_cfg = gpio_agent_cfg::type_id::create("m_gpio_cfg");

    // ③ 填配置
    configure_bus_agent(m_bus_cfg);

    // ④ 取 vif（HDL 顶层已 set 到 "uvm_test_top"）；失败必须 fatal
    if (!uvm_config_db #(virtual bus_driver_bfm) ::get(this, "", "BUS_drv_bfm", m_bus_cfg.drv_bfm))
      `uvm_fatal("NOVIF", "BUS_drv_bfm not found")
    if (!uvm_config_db #(virtual bus_monitor_bfm)::get(this, "", "BUS_mon_bfm", m_bus_cfg.mon_bfm))
      `uvm_fatal("NOVIF", "BUS_mon_bfm not found")

    // ⑤ 挂进 env cfg
    m_env_cfg.m_bus_cfg  = m_bus_cfg;
    m_env_cfg.m_gpio_cfg = m_gpio_cfg;

    // ⑥ 下发 + ⑦ 建 env
    uvm_config_db #(bus_env_cfg)::set(this, "*", "bus_env_cfg", m_env_cfg);
    m_env = bus_env::type_id::create("m_env", this);
  endfunction
endclass
```

```systemverilog
class bus_smoke_test extends bus_test_base;
  `uvm_component_utils(bus_smoke_test)

  function new(string name = "bus_smoke_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);          // 全部构建逻辑在 base
  endfunction

  task run_phase(uvm_phase phase);
    smoke_vseq vseq = smoke_vseq::type_id::create("vseq");

    vseq.bus  = m_env.m_bus_agent.m_sequencer;    // 句柄注入
    vseq.gpio = m_env.m_gpio_agent.m_sequencer;

    phase.raise_objection(this, "smoke_vseq running");   // 带描述
    vseq.start(null);                                    // 句柄已注入
    phase.drop_objection(this, "smoke_vseq done");
  endtask
endclass
```

## 5. Objection 规则（结束机制的唯一合法用法）

| 规则 | 说明 |
| --- | --- |
| 只在 test 的时间消耗阶段 raise/drop | test 是唯一知道"激励何时全部处理完"的角色 |
| 必须带 `description` | 加 `+UVM_OBJECTION_TRACE` 时能看出是谁在挂住 |
| 一般用默认 `count = 1` | 多于 1 会让计数推理变复杂 |
| `drain_time` 只设在 `uvm_top` 或顶层 test | 每层都设会让结束时间不可预测 |
| 禁止逐事务 raise/drop | 开销大，且结束判据被事务粒度污染 |
| 全部 drop 后仍需收尾 → 用 `phase_ready_to_end()` | 兜住"事务已发完、但还在等响应/排空"的最后一笔 |
| 不创建自定义 objection | 只使用 UVM 内建的 phase objection |

> 判定通过要同时满足：objection 归零（仿真可以停）+ 无 `UVM_ERROR/FATAL` + 覆盖率达到约定目标。第一条最容易满足，也最容易被误当成"通过"。

## 6. 相位语义（test 侧）

| 相位 | 用途 |
| --- | --- |
| `reset` / `configure` / `main` / `shutdown` | test 的推荐流程切分：复位 → 配置 DUT → 主激励 → 排空 |
| `pre_*` / `post_*` 变体 | 不预期大量使用 |
| `run_phase` | 与上述并行运行的粗粒度相位；最常用 |

## 7. 硬规则表

| 规则 | 违反后果 |
| --- | --- |
| override 必须写在建对象之前 | 对象已建好，override 静默失效 |
| 不用 `default_sequence` / sequence library | 激励启动隐式；无法按 test 编排、无法并行 |
| 不在 build 里启动 sequence | build 是零时间函数，sequence 根本没有时间可消耗 |
| 不在 test 里 `new` 组件 / 直接 `new` env | 绕过 factory，override 与层次名全部失效 |
| test 不能只有 `run_phase` 而没有 base 类 | 每个 test 重复几百行构建代码，改动成本爆炸 |
| 一个 test 一套意图（cfg + sequence 组合） | test 变成"万能 if 树"，回归无法定位 |
| vif 取不到必须 `uvm_fatal`（不是 `uvm_error`） | 带 X 继续跑，几百个周期后才发现 |
| 参数化的宽度在 elaboration 期固定，用 parameterized test / 参数包 | 用 cfg 变量去控位宽，编译不过或语义错误 |

## 8. 典型错误 → 正确做法

| 症状 | 根因 | 正确做法 |
| --- | --- | --- |
| 仿真 0 时刻就结束，什么都没跑 | objection 在 `start()` 之前就 drop，或根本没 raise | raise → `start()` → drop，顺序不能换 |
| 换了 test 但行为没变 | test 改了 cfg 但 env 已先建好（顺序错）或 override 写晚了 | 先 cfg 后 create，先 override 后 create |
| test 跑完还有事务在途 | objection 只覆盖了 `start()`，没覆盖排空 | 用 `drain_time`（只在顶层）或 `phase_ready_to_end` |
| 两个 test 的 build 代码成段相同 | 没有 base test | 抽出 base + `configure_*()` 虚函数 |
| 回归里某个 test 永远超时 | 某组件里也有 objection，且没 drop | 全库搜 `raise_objection`，只允许 test 与少数据皮书式例外 |

## 9. 上下游契约

| 对端 | 契约内容 |
| --- | --- |
| env | 提供完整 env cfg（子 cfg 已填、vif 已赋）；env 不改 |
| sequence | test 负责 create + 注入 sequencer 句柄 + raise/drop；sequence 不自行结束仿真 |
| HDL 顶层 | `hdl_top` 只负责 `set` vif + 时钟复位；`hvl_top` 只 `run_test()` |
| 回归脚本 | test 名即 `+UVM_TESTNAME=`；不同 test = 不同 cfg + 不同 vseq |

## 10. 签核清单

- [ ] 存在 `xxx_test_base`，且 build 逻辑只写一次
- [ ] 派生 test 只有 build（调 super）+ run
- [ ] override 在 create 之前
- [ ] 每个 vif `get` 失败都是 `uvm_fatal`
- [ ] `run_phase` 顺序为 create → 注入句柄 → raise → start → drop
- [ ] objection 带 description；无逐事务 objection；无自定义 objection
- [ ] 无 `default_sequence`；无 `#delay` 代替握手
- [ ] `uvm_review.py` 0 error
