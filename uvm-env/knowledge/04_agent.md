# 04\_agent

# Agent —— 实现规范

## 0. 一句话定位

Agent 是**一个逻辑接口的完整验证组件"套件"**：一组管脚接口 + driver BFM + monitor BFM + 一个 package + 容器类（内含 sequencer、driver proxy、monitor proxy，以及可选的覆盖率收集器）。它是 testbench 的最低层次边界，对外只暴露两样东西：**analysis port** 和 **sequencer 句柄**。

## 1. 职责边界

| 必须做 | 绝不做 | 边界外 |
| --- | --- | --- |
| 按 cfg 决定建谁：monitor 恒建，driver/sequencer 仅 active，fcov 按开关 | 建 scoreboard/其它 agent（属 env） | 跨接口检查 → env |
| 在 `connect` 完成 4 条固定连接 | 启动 sequence（属 test/env） | 激励调度 → test |
| 把 cfg 里的 vif 赋给 driver/monitor proxy | 让子组件自己去 config\_db 查 vif | vif 分发 → agent 内赋 |
| 对外只暴露 `ap` 与 `m_sequencer` | 暴露内部 driver/monitor 句柄给外部去连 | 层次封装 |
| 自带 config 类，全部成员有合理默认值 | cfg 成员无默认值，靠 test 逐项填 | 默认策略 → cfg 类 |

## 2. 组成（BFM-proxy 对）

```
agent_dir/
  bus_if.sv            管脚接口（连 DUT 的信号）
  bus_driver_bfm.sv    driver BFM（时序）
  bus_monitor_bfm.sv   monitor BFM（协议识别）
  bus_agent_pkg.sv     包：按下述顺序 include
    bus_item.svh            sequence_item
    bus_agent_cfg.svh       配置类
    bus_driver.svh          driver proxy
    bus_monitor.svh         monitor proxy
    bus_coverage.svh        （可选）覆盖率收集器
    typedef uvm_sequencer #(bus_item) bus_sequencer;   ← 包内 typedef，不建类
    bus_agent.svh           agent 容器
    reg2bus_adapter.svh     （可选）RAL adapter
    bus_seq.svh / bus_read_seq.svh / bus_write_seq.svh  API 序列
```

> 一个 agent 一个目录、一个 package、包名 `_pkg` 后缀；包文件是**唯一**出现 `include` 的地方；`import` 只写在 package 体最前面。

## 3. 按阶段的实现步骤

| 阶段 | 做什么 |
| --- | --- |
| `new` | 仅 `name`/`parent` |
| `build_phase` | ① 取 cfg（null 才取，取不到 `uvm_fatal`）② 恒建 monitor ③ `if (active) begin` 建 driver + sequencer `end` ④ `if (has_functional_coverage)` 建 fcov 收集器 |
| `connect_phase` | ① `ap = m_monitor.ap`（不 new）② active 时 `driver.seq_item_port.connect(sqr.seq_item_export)` ③ `m_monitor.ap.connect(m_fcov.analysis_export)` ④ `driver/monitor.m_bfm = cfg.xxx_bfm` |
| 其它阶段 | 不实现。agent 不做 `run/extract/check/report` |

## 4. 代码骨架

```systemverilog
class bus_agent_cfg extends uvm_object;
  `uvm_object_utils(bus_agent_cfg)

  // 拓扑：决定建谁
  uvm_active_passive_enum active              = UVM_ACTIVE;   // 默认 active
  bit                     has_functional_coverage = 0;        // 默认关：覆盖率是 test 的决策
  bit                     has_scoreboard          = 0;

  // vif：由 test 从 HDL 顶层取来，塞进 cfg
  virtual bus_driver_bfm  drv_bfm;
  virtual bus_monitor_bfm mon_bfm;

  // 行为参数：全部给默认值
  int unsigned            addr_base  = 32'h0000_0000;
  int unsigned            resp_timeout_ns = 1000;
  bit                     err_inject_en    = 1'b0;

  function new(string name = "bus_agent_cfg");
    super.new(name);
  endfunction
endclass
```

```systemverilog
class bus_agent extends uvm_agent;
  `uvm_component_utils(bus_agent)

  bus_agent_cfg                     m_cfg;
  bus_driver                        m_driver;
  bus_sequencer                     m_sequencer;
  bus_monitor                       m_monitor;
  bus_coverage                      m_fcov;
  uvm_analysis_port #(bus_item)     ap;

  function new(string name = "bus_agent", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    if (m_cfg == null)
      if (!uvm_config_db #(bus_agent_cfg)::get(this, "", "bus_agent_cfg", m_cfg))
        `uvm_fatal("NOCFG", {"bus_agent_cfg missing at ", get_full_name()})

    m_monitor = bus_monitor::type_id::create("m_monitor", this);   // 恒建

    if (m_cfg.active == UVM_ACTIVE) begin                          // 仅 active
      m_driver    = bus_driver   ::type_id::create("m_driver",    this);
      m_sequencer = bus_sequencer::type_id::create("m_sequencer", this);
    end
    if (m_cfg.has_functional_coverage)
      m_fcov = bus_coverage::type_id::create("m_fcov", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    ap = m_monitor.ap;                    // 复用 monitor 的 ap，省一个对象
    m_monitor.m_bfm = m_cfg.mon_bfm;      // vif 在 agent 赋，子组件不查表

    if (m_cfg.active == UVM_ACTIVE) begin
      m_driver.seq_item_port.connect(m_sequencer.seq_item_export);
      m_driver.m_bfm = m_cfg.drv_bfm;
    end
    if (m_cfg.has_functional_coverage)
      m_monitor.ap.connect(m_fcov.analysis_export);
  endfunction
endclass
```

## 5. 四条固定连接（一条都不能漏）

| # | 连接 | 条件 |
| --- | --- | --- |
| 1 | `agent.ap = monitor.ap` | 恒 |
| 2 | `driver.seq_item_port → sequencer.seq_item_export` | 仅 active |
| 3 | `monitor.ap → fcov.analysis_export`（或 env 层的 scoreboard/coverage） | 按开关 |
| 4 | `proxy.m_bfm = cfg.xxx_bfm`（driver 与 monitor 各一条） | 恒 |

> 需要第二条响应通路时才加 `driver.rsp_port.connect(sequencer.rsp_export)`；这是冗余的历史通道，一般不需要。

## 6. 硬规则表

| 规则 | 违反后果 |
| --- | --- |
| monitor 必须在两种模式下都存在 | 集成级 TB 无观测能力 |
| driver + sequencer 只在 `active` 时创建 | 被动 agent 驱动 DUT，与上游 driver 冲突 |
| `agent.ap` 指向 `monitor.ap`，不要新建第二个 ap | 两个 ap 只有一个被连，数据凭空消失 |
| vif 在 agent 的 `connect` 赋给 proxy，子组件不从 config\_db 取 | 组件换层次即失效，且每事务多一次查表 |
| agent cfg 必须由 test/env 通过 config\_db 下发，用 `"m_agent*"` 覆盖 agent 与子组件 | 只覆盖 agent 自己时，driver/monitor 取不到 cfg |
| cfg 成员一律给默认值 | 不同 test 的行为差异变成"未初始化 X" |
| agent 内不启动 sequence | 被动模式也会跑激励，破坏集成级复用 |
| agent 不 `import` 其它 agent 的 package | 两个 agent 互相依赖，无法单独复用 |
| 不在 agent 里给兄弟组件 `config_db::set` | 覆盖顺序不可预测（build 期上层优先，之后后写者胜） |

## 7. 典型错误 → 正确做法

| 症状 | 根因 | 正确做法 |
| --- | --- | --- |
| 集成级 TB 报 "driver drove X onto bus" | 上游 agent 应为 passive 但仍建了 driver | 检查 `active` 是否被 test 显式设为 `UVM_PASSIVE` |
| monitor 有事务、scoreboard 收不到 | `ap` 被 new 成新对象但没连，或连的是 agent.ap 而 agent.ap 没指向 monitor.ap | 严格用 `ap = m_monitor.ap` |
| driver 里 vif 为 null | vif 在 cfg 里但没赋给 proxy | 在 agent 的 `connect` 里加两条赋值 |
| 两个 test 行为无法区分 | cfg 成员缺默认值 / 用 `"*"` set 导致互相覆盖 | 默认值 + 具体路径 |
| 想把 scoreboard 塞进 agent | 职责错位 | 跨接口/跨 agent 检查一律放 env |

## 8. 上下游契约

| 对端 | 契约内容 |
| --- | --- |
| test | 提供 `bus_agent_cfg`（active、开关、vif、参数）；agent 只消费不修改 |
| env | 提供层次位置；env 从 `agent.ap` 连 scoreboard/coverage，从 `agent.m_sequencer` 赋给 vseq 句柄 |
| DUT | 只经 `bus_if`；BFM 内部才碰管脚 |
| sequence | 通过 `m_sequencer` 提交；API 序列随 agent package 一起发布 |

## 9. 签核清单

- [ ] 一个目录 = 一个 package = 一个 agent；`_pkg` 后缀，`import` 只在包首
- [ ] cfg 类所有成员有默认值；`active` 默认 `UVM_ACTIVE`
- [ ] `build` 中 monitor 无条件创建；driver/sequencer 受 `active` 控制；fcov 受 bit 控制
- [ ] `connect` 中四条连接齐全，且 `ap = m_monitor.ap`
- [ ] agent 无 `run_phase`、无 sequence 启动、无 objection
- [ ] 对外只暴露 `ap` 和 `m_sequencer`
- [ ] `uvm_review.py` 0 error
