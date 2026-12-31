# 06\_env

# Env —— 实现规范

## 0. 一句话定位

Env 是**结构聚合与跨接口连接层**：把若干个 agent、scoreboard、覆盖率收集器、predictor 装进一个可复用单元，并把它们之间的分析通路连好。它不决定"测什么"，只决定"用什么搭"。

## 1. 职责边界

| 必须做 | 绝不做 | 边界外 |
| --- | --- | --- |
| 聚合 agent + 检查/覆盖率组件 | 决定 active/passive（属 test） | 测试意图 → test |
| 接收 env cfg，向其子 cfg 逐级下发 | 自己 `new` 配置对象并硬编码取值 | 配置构造 → test |
| 连所有跨组件分析通路 | 驱动 DUT、启动主激励 | 激励 → test + sequence |
| 把子 sequencer 句柄暴露给上层 | 在 env 内做 PASS/FAIL 判决 | 判决 → scoreboard |
| 支持"块级/集成级"两种装配（同一份代码） | 为集成级另写一套 env | 复用 → cfg 开关 |

> 激励启动的归属：**统一放在 test 的 **`run_phase`，env 只暴露 sequencer 句柄。理由：env 不知道测试意图，也不知道激励何时算发完；把启动放进 env，同一 env 的不同 test 就无法各自控制激励与 objection。

## 2. 按阶段的实现步骤

| 阶段 | 做什么 |
| --- | --- |
| `new` | 仅 `name`/`parent` |
| `build_phase` | ① 取 env cfg（取不到 `uvm_fatal`）② `create` 各 agent ③ 把 env cfg 里的子 cfg 逐个 `config_db::set(this, "m_agent*", ...)` 下发给对应 agent ④ `create` scoreboard / predictor / 跨 agent 覆盖率 |
| `connect_phase` | ① 各 agent 的 `ap` → scoreboard / predictor / coverage ② 若沿用虚拟 sequencer：在这里赋子 sequencer 句柄（须在 agent 的 connect 之后） |
| `run_phase` | 默认**不实现**（除非项目约定 env 负责背景激励） |
| `extract/check/report` | 可选：汇总子组件的统计（多数情况交给 scoreboard 自己报） |

## 3. 代码骨架

```systemverilog
class bus_env_cfg extends uvm_object;
  `uvm_object_utils(bus_env_cfg)

  // 俄罗斯套娃：env cfg 里持有子 cfg 句柄
  bus_agent_cfg  m_bus_cfg;
  gpio_agent_cfg m_gpio_cfg;

  bit            has_scoreboard = 1;
  bit            has_coverage   = 1;

  function new(string name = "bus_env_cfg");
    super.new(name);
  endfunction
endclass
```

```systemverilog
class bus_env extends uvm_env;
  `uvm_component_utils(bus_env)

  bus_env_cfg  m_cfg;
  bus_agent    m_bus_agent;
  gpio_agent   m_gpio_agent;
  bus_scoreboard m_sb;
  bus_coverage   m_cov;

  function new(string name = "bus_env", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    if (!uvm_config_db #(bus_env_cfg)::get(this, "", "bus_env_cfg", m_cfg))
      `uvm_fatal("NOCFG", {"bus_env_cfg missing at ", get_full_name()})

    // 1) 建 agent
    m_bus_agent  = bus_agent ::type_id::create("m_bus_agent",  this);
    m_gpio_agent = gpio_agent::type_id::create("m_gpio_agent", this);

    // 2) 下发子 cfg：context 用 this，路径带 *，否则 agent 的子组件取不到
    uvm_config_db #(bus_agent_cfg) ::set(this, "m_bus_agent*",  "bus_agent_cfg",  m_cfg.m_bus_cfg);
    uvm_config_db #(gpio_agent_cfg)::set(this, "m_gpio_agent*", "gpio_agent_cfg", m_cfg.m_gpio_cfg);

    // 3) 建检查/覆盖率（跨 agent 的放 env，单接口的放 agent）
    if (m_cfg.has_scoreboard) m_sb  = bus_scoreboard::type_id::create("m_sb",  this);
    if (m_cfg.has_coverage)   m_cov = bus_coverage  ::type_id::create("m_cov", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    // 跨组件分析通路：agent.ap → scoreboard / coverage
    if (m_sb  != null) m_bus_agent.ap.connect(m_sb.bus_export);
    if (m_cov != null) m_bus_agent.ap.connect(m_cov.analysis_export);
  endfunction
endclass
```

## 4. 配置的"俄罗斯套娃"

| 层 | 谁创建 | 谁修改 | 谁消费 |
| --- | --- | --- | --- |
| test | 全部 cfg 对象（env cfg + 每个 agent cfg） | test / 派生 test 的 virtual 函数 | — |
| env | 不创建，只 `get` env cfg | 可在**下发前**微调子 cfg（本地策略） | agent |
| agent | 不创建，只 `get` 自己的 agent cfg | 不改 | driver / monitor / sequencer |

这样做的收益：中间层可以做"本地配置"（如按 env 内固定映射改地址窗口），同时不破坏上层对整体的控制。

## 5. 块级 → 集成级复用

| 场景 | 做法 |
| --- | --- |
| 块级 TB | 一个 env 装本模块的 agent，`active` 全开 |
| 集成级 TB | 复用同一个 env 类，把上游接口的 agent 设为 `UVM_PASSIVE`（因为此时由真实 RTL 驱动） |
| 双顶层 | `hdl_top` 放 DUT + pin if + BFM + `config_db::set`；`hvl_top` 只 `run_test()` |
| 垂直复用 | 子 env 作为 env 的成员再包一层，cfg 继续套娃 |

```systemverilog
// 同一条路径支持两种装配：集成级只需在 test 里关掉上游 agent
m_env_cfg.m_bus_cfg.active = UVM_PASSIVE;   // 上游总线由真实 RTL 驱动
```

## 6. 硬规则表

| 规则 | 违反后果 |
| --- | --- |
| env 不决定 `active`，只执行 test 给的 cfg | 集成级复用必须改 env 源码 |
| 子 cfg 下发用 `set(this, "m_agent*", ...)` | 漏掉 `*` 后 agent 的子组件取不到 cfg，全部 `uvm_fatal` 或默认值运行 |
| 不创建配置对象（`xxx_cfg::type_id::create`） | 配置所有权混乱，test 的意图被 env 覆盖 |
| env 不 `import` test package | 反向依赖，env 无法给别人复用 |
| 全 env 无 objection | 结束条件被结构层接管，test 无法控制 |
| 分析连接全部在 `connect_phase`，不在 `build` | build 期端口尚未建好，连接失效 |
| 跨 agent 检查/覆盖率放 env，单接口的放 agent | 组件职责与复用粒度错位 |
| 不用 `"*"` 全局 set | 兄弟组件、后续 env 被误覆盖，行为依赖 set 顺序 |

## 7. 典型错误 → 正确做法

| 症状 | 根因 | 正确做法 |
| --- | --- | --- |
| 集成级 TB 里"两份 driver 打同一总线" | env 强行把上游 agent 设成 active | active 由 test 的 cfg 决定 |
| 加一个 agent 就要改 3 处 | cfg 没有套娃，或者 env 里硬编码 | env cfg 持子 cfg 句柄，env 只做下发 |
| scoreboard 收不到事务 | 连了 `monitor.ap` 而不是 `agent.ap`，或 env 的 connect 写在了 build | 统一从 `agent.ap` 连，且放 `connect_phase` |
| 某 test 修改 cfg 不生效 | env 在下发前又覆盖了子 cfg | 只在 test 里设值；env 的本地修改必须显式且可关 |
| 覆盖率在集成级重复统计 | fcov 收集器同时放在 agent 和 env | 单接口放 agent，跨接口放 env |

## 8. 上下游契约

| 对端 | 契约内容 |
| --- | --- |
| test | test 提供完整 env cfg（含所有子 cfg、vif 已赋）；env 只读不改 |
| agent | env 保证给每个 agent 下发正确的 cfg、保证 agent 名字路径与 `set` 路径一致 |
| scoreboard / coverage | env 负责连接其 `analysis_export`；组件自身负责 `write()` 语义 |
| virtual sequence | env 暴露 `m_xxx_agent.m_sequencer` 句柄（或按项目约定提供 `m_v_sqr`） |

## 9. 签核清单

- [ ] env cfg 套娃结构完整，所有成员有默认值
- [ ] `build` 中只 `get` 不 `create` cfg
- [ ] 每个 agent 的 cfg 下发路径为 `"m_<agent>*"`
- [ ] 所有分析连接在 `connect_phase`，且从 `agent.ap` 出发
- [ ] 无 `run_phase`（或仅背景激励且已文档化）、无 objection、无判决
- [ ] 不 import test package；不硬编码 agent 实例名以外的路径
- [ ] 同一份代码可通过 cfg 装配出块级与集成级
- [ ] `uvm_review.py` 0 error
