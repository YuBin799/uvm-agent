# 03\_sequencer

# Sequencer —— 实现规范

## 0. 一句话定位

Sequencer 是**sequence 与 driver 之间的双向 TLM 通道 + 仲裁器**。它是组件层次里唯一能被 sequence 抓住的把手（sequence 靠它反查 testbench 资源）。它本身没有用户业务逻辑。

## 1. 职责边界

| 必须做 | 绝不做 | 边界外 |
| --- | --- | --- |
| 用一个 `typedef` 参数化出具体类型 | 为每个 agent 手写一个 sequencer 类 | 特殊行为 → 放 sequence / driver |
| 由 agent 创建（仅 active 时） | 自己 `new` 出子组件或 FIFO | 结构 → agent |
| 由 agent 连到 driver 的 `seq_item_port` | 自己连、自己找 driver | 连接 → agent `connect_phase` |
| 仲裁多个 sequence 的请求 | 决定"发什么数据" | 激励内容 → sequence |
| 作为 sequence 的配置查找锚点 | 存放业务状态/计数器 | 统计 → coverage / scoreboard |

## 2. 按阶段的实现步骤

| 阶段 | 做什么 |
| --- | --- |
| 类型定义 | `typedef uvm_sequencer #(bus_item) bus_sequencer;` 放进 agent package |
| `build_phase`（在 agent 里） | `if (cfg.active == UVM_ACTIVE) m_sequencer = bus_sequencer::type_id::create("m_sequencer", this);` |
| `connect_phase`（在 agent 里） | `m_driver.seq_item_port.connect(m_sequencer.seq_item_export);` |
| `run_phase` | **不实现**。sequencer 无 run 行为；driver/monitor 才用 `run_phase` |
| 仲裁配置 | 需要时在 env/test 里 `set_arbitration(UVM_SEQ_ARB_*)`；默认 FIFO 即可 |

## 3. 代码骨架

```systemverilog
// 1) 只有 typedef，没有自定义类
typedef uvm_sequencer #(bus_item) bus_sequencer;
```

```systemverilog
// 2) agent 里按 active 建、无条件连（连接只在 active 时存在）
function void bus_agent::build_phase(uvm_phase phase);
  // monitor 恒建；driver/sequencer 仅 active
  if (m_cfg.active == UVM_ACTIVE) begin
    m_driver    = bus_driver   ::type_id::create("m_driver",    this);
    m_sequencer = bus_sequencer::type_id::create("m_sequencer", this);
  end
endfunction

function void bus_agent::connect_phase(uvm_phase phase);
  if (m_cfg.active == UVM_ACTIVE) begin
    m_driver.seq_item_port.connect(m_sequencer.seq_item_export);  // 唯一必须的连接
    m_driver.m_bfm = m_cfg.drv_bfm;                               // vif 在这里给
  end
endfunction
```

```systemverilog
// 3) 需要改仲裁策略时（默认 FIFO 已覆盖 90% 场景）
m_env.m_bus_agent.m_sequencer.set_arbitration(UVM_SEQ_ARB_WEIGHTED);
```

## 4. 仲裁机制速查

| 需求 | 手段 | 说明 |
| --- | --- | --- |
| 默认：先来先服务 | `UVM_SEQ_ARB_FIFO` | 不用配置；不要无理由改 |
| 按权重抢 | `UVM_SEQ_ARB_WEIGHTED` + sequence 的 `priority` | 必须先给 sequence 设 `priority`，否则权重参数无意义 |
| 严格优先级 | `UVM_SEQ_ARB_STRICT_FIFO` / `STRICT_RANDOM` | 高优先级会饿死低优先级 |
| 独占一段激励 | `lock()` / `unlock()` | 期间其它 sequence 拿不到授权；必须成对，否则死锁 |
| 立即抢占 | `grab()` / `ungrab()` | 用于中断/紧急序列；滥用导致时序不可复现 |

> 取舍：仲裁细节越复杂，复现性越差。默认 FIFO + 少量 `lock` 覆盖绝大多数总线协议；中断类需求用独立的 interrupt sequence，而不是全局改仲裁。

## 5. Virtual sequencer：不推荐

| 做法 | 立场 | 替代 |
| --- | --- | --- |
| 建 `class v_sqr extends uvm_sequencer #(uvm_sequence_item)`，里面塞各 agent 的 sequencer 句柄，vseq 用 `$cast(v_sqr, m_sequencer)` 取 | **不推荐**（章标题即 "Not Recommended"） | 独立 virtual sequence：句柄由 test 或 env 直接赋值 |
| 在 env 的 `connect_phase` 把子 sequencer 赋给 v\_sqr 的句柄 | 仅在必须沿用它时：句柄赋值要放在 `connect` 之后（`end_of_elaboration`） | 同上 |
| vseq 里直接用 `p_sequencer.xxx` | 不推荐 | `body()` 开头判 null 再赋值；或由 test 的 `set_seqs()` 注入 |

```systemverilog
// 推荐形态：vseq 只有句柄，谁 start 谁负责赋值
class bus_vseq_base extends uvm_sequence #(uvm_sequence_item);
  `uvm_object_utils(bus_vseq_base)
  bus_sequencer bus;               // 由 test 的 set_seqs() 赋
  gpio_sequencer gpio;

  task body();
    if (bus == null)  `uvm_fatal(get_full_name(), "bus sequencer null")
    if (gpio == null) `uvm_fatal(get_full_name(), "gpio sequencer null")
  endtask
endclass
```

## 6. 硬规则表

| 规则 | 违反后果 |
| --- | --- |
| 用 `typedef uvm_sequencer #(ITEM)`，不手写 sequencer 类 | 多一份无意义代码，且 factory override 失效 |
| 一个 sequencer 只连一个 driver | 双 driver 抢同一 item，事务错乱 |
| 仅 active agent 建 sequencer | 集成级 TB 出现悬空 sequencer，vseq 空指针 |
| sequencer 不实现 `run_phase` | 多余代码：sequencer 的行为由 API 驱动，不需要相位逻辑 |
| 不用 `default_sequence`（`uvm_config_db` 设 `"default_sequence"`） | 启动顺序隐式、不可调试、无法做并行/分层激励 |
| 不给 sequencer 挂 `uvm_analysis_fifo` 做激励旁路 | 激励流脱离仲裁，事务顺序不可解释 |
| `lock`/`grab` 必须与 `unlock`/`ungrab` 成对 | sequencer 永久独占 → 全 test 挂死 |

## 7. 上下游契约

| 对端 | 契约内容 |
| --- | --- |
| driver | 提供 `seq_item_export`；同一时刻只服务一个 driver；请求 FIFO 由 `get_next_item/get/peek` 拉取 |
| sequence | 通过 `start(sequencer)` 提交；仲裁结果由 sequencer 决定，sequence 不可假设自己一定先跑 |
| 配置 | sequencer 只作为**路径锚点**：sequence 用 `config_db::get(null, get_full_name(), ...)` 取 cfg，不靠 `p_sequencer` 传业务数据 |
| agent | sequencer 是 agent 私有成员；对外只暴露句柄给 vseq |

## 8. 签核清单

- [ ] 只有 `typedef`，没有自建 sequencer 类（除非项目已有 v\_sqr 遗留，且已标注不推荐）
- [ ] 在 agent 的 `build` 里仅 active 时创建
- [ ] `connect` 里与 driver 1:1 相连
- [ ] 无 `run_phase`、无 `default_sequence`、无仲裁相关的硬编码
- [ ] 若存在 virtual sequence：句柄由 test/env 赋值，`body()` 开头判 null
- [ ] `lock/grab` 有配对的 `unlock/ungrab`
