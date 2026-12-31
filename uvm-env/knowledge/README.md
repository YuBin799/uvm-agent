# README

# UVM 组件实现知识库（Agent / Driver / Monitor / Sequencer / Sequence / Env / Test / Coverage）

本知识库只回答一件事：**这八类组件怎么写、按什么顺序写、什么绝对不能写。**

- 每篇结构固定：定位 → 职责边界 → 按阶段的实现步骤 → 代码骨架 → 硬规则表 → 典型错误 → 上下游契约 → 签核清单（部分篇附复用/性能备注）。
- 每条规则给出可观察的**违反后果**；没有可验证依据的经验性条目会明确标注。
- 与 `references/` 的关系：`references/` 是横向方法论（按主题）；`knowledge/` 是纵向实现手册（按组件）。做设计时先看这里，做评审时对照 `references/anti-patterns.md`。

## 1. 阅读顺序

自底向上建，就自底向上读。每一篇都能独立成立，但依赖关系是：

```
        test            决定：谁 active、跑什么 vseq、什么时候结束
          |
         env            聚合 agent + scoreboard + coverage，做跨接口连接
        /   \
    agent   agent       一个逻辑接口一个 agent（pin if + 2 个 BFM + pkg）
    /  |  \
driver seq monitor      driver 拉 item；sequencer 仲裁；monitor 只发布
   \  |  /
    sequence            激励内容本身，API → worker → virtual 三层
          |
       coverage         订阅事务流，独立于激励与检查
```

| 序 | 文件 | 覆盖主题 |
| --- | --- | --- |
| 1 | [01_driver.md](01_driver.md) | driver 职责、driver-sequence 握手 API、sequencer-driver 连接 |
| 2 | [02_monitor.md](02_monitor.md) | monitor 职责、analysis port 广播 |
| 3 | [03_sequencer.md](03_sequencer.md) | sequencer、仲裁机制、虚拟 sequencer（不推荐） |
| 4 | [04_agent.md](04_agent.md) | agent 组成、包组织、config\_db |
| 5 | [05_sequence.md](05_sequence.md) | sequence 与 item、API、激励生成、分层 sequence、use model |
| 6 | [06_env.md](06_env.md) | testbench 架构、构建流程、块级/集成级 TB |
| 7 | [07_test.md](07_test.md) | 构建流程中的 test、配置、objection、结束判据 |
| 8 | [08_coverage.md](08_coverage.md) | analysis 连接、metric analyzer、后处理阶段、寄存器覆盖率、SV/UVM 规范 |

## 2. 八组件速查

| 组件 | 基类 | 注册宏 | 必须实现 | 绝不实现 |
| --- | --- | --- | --- | --- |
| driver | `uvm_driver #(REQ,RSP)` | `uvm_component_utils` | `build_phase`、`run_phase`（拉 item + 调 BFM） | objection、检查判决、`randomize`、`uvm_do` |
| monitor | `uvm_monitor` | `uvm_component_utils` | `build_phase`（建 ap）、`run_phase`（启动 BFM） | 驱动任何信号、比较判决、内联采样 covergroup |
| sequencer | `uvm_sequencer #(ITEM)`（typedef 即可） | 不需要自建类 | 无（用 typedef） | 自定义代码、`default_sequence`、当配置中转站 |
| agent | `uvm_agent` | `uvm_component_utils` | `build_phase`、`connect_phase` | 建 scoreboard/其它 agent、启动 sequence |
| sequence | `uvm_sequence #(ITEM)` / `uvm_sequence #(uvm_sequence_item)` | `uvm_object_utils` | `body()` | `#delay`、`pre_body/post_body`、`uvm_do`、`fork/join_any+disable fork` |
| env | `uvm_env` | `uvm_component_utils` | `build_phase`、`connect_phase` | 测试决策、objection、驱动 DUT |
| test | `uvm_test` | `uvm_component_utils` | `build_phase`（override + cfg + vif + 建 env）、`run_phase` | 在 build 里建 sequence 并启动、`default_sequence`、每事务 objection |
| coverage | `uvm_subscriber #(T)` 或 `uvm_component` + imp | `uvm_component_utils` | `write()`/`write_SUFFIX()`、covergroup 在构造函数 `new()` | 放在 monitor 内、用 `@(posedge clk)` 自动采样、把覆盖率当检查 |

## 3. 阶段 × 组件责任矩阵

phasing 语义：build 组自顶向下，connect 自底向上，run 并行，extract/check/report 自底向上。

| 阶段 | driver | monitor | agent | env | test | coverage |
| --- | --- | --- | --- | --- | --- | --- |
| `build_phase` | 从 cfg 取 vif 句柄 | 建 analysis port、取 vif | 按 cfg 决定建谁（monitor 恒建，driver/sequencer 仅 active，fcov 按开关） | 取 env cfg，建 agent，下发子 cfg，建 scoreboard | factory override → 建 cfg 对象 → 取 vif → 建 env | 建 covergroup/Coverage 对象 |
| `connect_phase` | 被动：等 agent 赋 vif | 被动：等 agent 赋 vif | `driver.seq_item_port.connect(sqr.seq_item_export)`；`ap = monitor.ap`；vif 赋给 proxy | 把 monitor/agent 的 ap 连到 scoreboard/coverage/predictor；赋 vseq 句柄 | 无（连接都在 env/agent 内部完成） | 由 env/agent 连接其 `analysis_export` |
| `run_phase` | `get_next_item` → BFM → `item_done` | 启动 BFM 的 `run()`，只读采样 → `ap.write()` | 无 | 无（只有 virtual sequence 在这里被 start） | `create` vseq、`raise_objection`、`start()`、`drop_objection` | `write()` 里 `sample()` |
| `extract/check/report` | — | — | — | 汇总（可选） | 判 PASS/FAIL | 统计命中率、`$get_coverage()`、写覆盖率报告 |

## 4. 贯穿八组件的五条（违反任一条，八篇里的细节都救不回来）

1. **类只在 package 里定义，一个类一个文件，**`_pkg`** 后缀，导入集中在 package 顶部**。唯一例外是 abstract/concrete 类必须定义在 module 内。
2. **禁止字段自动化宏**（`uvm_field_*`）。`do_copy/do_compare/do_print` 手写；调用 `super.build_phase()` 会激活字段自动化，因此从 UVM 基类直接派生的组件不要调。
3. `uvm_config_db`** 是唯一配置通道**，`set_config_*` / `uvm_resource_db` 都禁用。`set` 用 `this` + 具体路径（`"m_agent*"`），不用 `"*"` 一把梭；`get` 必须检查返回值并给可读的 `uvm_fatal/uvm_error`。
4. **检查与激励分离**：driver/monitor/sequence 不做判决；判决在 scoreboard/checker；覆盖率不做判决。
5. **objection 主要在 test 的时间消耗阶段 raise/drop，且带 description**。drain\_time 只允许放在 `uvm_top` 或顶层 test。
