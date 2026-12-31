---
name: uvm-env
description: "Use for IP-level, subassembly or SoC verification environments built in UVM/SystemVerilog: building, extending, reviewing or debugging testbench architecture, agents, drivers/monitors, sequences, analysis ports/scoreboards, config\_db, objections/end-of-test, RAL register models, coverage and coding discipline. Module-level RTL verification normally uses a directed testbench instead."
---

# uvm-env

一套可直接执行的 UVM 验证环境工程规范，用于**建 / 改 / 审 / 查** UVM 环境。

本 skill 管「**验证环境的设计与实现纪律**」：顶层结构、组件职责、sequence 使用模型、检查机制、结束判据、RAL、覆盖率、编码规范。
调用方给出需求、测试目标和授权范围之后，还可以按 [references/dv-flow.md](references/dv-flow.md) 执行任务闭环。调用方可以是人，也可以是上层 agent。闭环是外层编排，不改上述纪律。
**不管** RTL 编码、综合、仿真器崩溃定位。

## 路由防护（routing guard）

本 skill 是 `writing-hdl` 流程里的**第六个 specialist**：\*\*IP 级及以上（形态 B）\*\*时，它拥有「环境架构与实现纪律」的全部正文；**模块级默认不走本 skill**（走 `hdl-verify` 的 directed tb 四步环）。
本 skill 的决策门见下文「决策门」。调用方已经给出的决定直接沿用；没给出才停下来问调用方。调用方可以是人，也可以是上层 agent。本 skill 只提选项、给建议，不自行拍板未给出的决定。任务若处在 `writing-hdl` 流程中，完成门仍由该流程处理。验证证据链由本 skill 自己定义，见下文「证据等级」。

| 任务 | 去哪儿 |
| --- | --- |
| **新建 RTL / 改接口** | `writing-hdl`，本 skill 不复制它的 decision gate |
| **DV 任务闭环（调用方已给出需求授权）** | 本 skill 的 [references/dv-flow.md](references/dv-flow.md)。需求授权和最终签核由调用方给出；本 skill 不自行补。缺则停下来向调用方要。任务若处在 `writing-hdl` 流程中，签核记录再交给其完成门 |
| **需要签核，但没有走 DV 闭环** | 向调用方要签核。任务若处在 `writing-hdl` 流程中，签核记录交给其完成门。本 skill 不自行签核 |
| **层级判定（模块级 or IP 级）/ 偏离默认形态** | 调用方已给出则沿用；未给出则停下来问调用方。本 skill 不自行判层级 |
| **单双顶层 / DUT 连接 / active-passive / 是否建 RAL / 覆盖率目标与 waiver 责任人** | 本 skill 的决策门。调用方已给出则沿用；未给出则停下来问调用方。本 skill 提选项，不自行拍板 |
| **环境跑不起来 / 行为异常后的根因定位** | `hdl-debug`；本 skill 只提供 UVM 侧排查顺序（messaging-debug.md §5）。DV 闭环里的 Debug Engineer 也只做这一侧 |
| **构建、跑 case、覆盖率、回归** | **本 skill 自包含**：`scripts/uvm_run.py` + `references/run-and-evidence.md`；不依赖其它 skill 的 runner |
| **UVM 环境的架构、组件、sequence、scoreboard、RAL、覆盖率、规范** | 本 skill |
| **模块级验证（单模块、端口信号级、无事务层）** | 不用本 skill：`hdl-verify` 的 directed tb 更便宜；确有协议合规需求时按 gate 提请升级 |
| **形态 A 的 lint / directed tb / golden model** | `hdl-verify`。两边**无交集**：那边不跑 UVM，本 skill 不跑 directed tb |

## 六条铁律

违反任一条，环境就不成立——不是风格问题，是**验证结论不成立**的问题。

1. **双顶层（dual top）**：`HDL top` 只放时钟/复位/DUT/接口/BFM（可 map 到 emulator），`HVL top` 只放 `run_test()` 与 OOP 环境。两个域**只经 **`uvm_config_db`** 连接**，接口句柄在 HDL top 的 `initial` 里 `set(null,"uvm_test_top",...)`，再由 test 分发进各 agent 配置对象。
2. **test 是构建起点**：`build_phase` 自上而下，`connect_phase` 自下而上。test 负责 factory override → 建配置对象 → 取虚接口 → 建顶层 env；**每个 agent 一个配置类**，一次 `set()`。
3. **配置只走 **`uvm_config_db`** + 配置对象**。禁用 `set/get_config_int|string|object`、`uvm_resource_db`、字段自动化宏（`uvm_field_*`）、`super.build_phase()`（除自建基类）。频繁通信走 TLM，不走配置库轮询。
4. **激励只用 **`sequence.start(sequencer)`** 与 **`start_item()/finish_item()`。禁用 `uvm_do` 家族 18 个宏、sequence list / default sequence、`pre_body()/post_body()`；sequence 内**不写 **`#delay`（伤复用、阻断加速）。
5. **检查必须与激励分离**：scoreboard **只从 monitor 的 analysis port 采样**，预测（predictor）与比较（comparator）**拆成两段**可替换的部件；跨 TLM 1.0 端口的句柄\*\*必须 clone（MCOW）\*\*后才能改。
6. **结束判据 = objection 归零 + 检查过 + 覆盖率达目标**。objection 主要在 test 的耗时 phase 里 raise/drop；transactor/scoreboard 需要收尾时用 `phase_ready_to_end()` 延后结束，**禁止每事务 objection**。

## 六步工作流

**输入是三个冻结基线**：已 **`SPEC_APPROVED`** 的 spec + 已 **`CASELIST_APPROVED`/`FROZEN`** 的 verify_caselist（vplan）+ design-intent。  
vplan **不得**在 `SPEC_APPROVED` 之前起草；顺序见 [vplan.md](references/vplan.md) §1。清单列以 [vplan.md](references/vplan.md) §2 为准：`模块`、`子模块`、`用例名称`、`用例描述`、`测试步骤`、`测试类型`、`测试代码`、`测试环境`、`硅前测试`（`SV0`–`SV3`）、`ASIC测试`、`完成时间`、一列表头空白列、`硅前用例`、`硅后用例`、`BU用例`、`owner`。**本 skill 不自行决定有哪些 case**，也不自行补 `CASELIST_APPROVED`——把每一行落成 test / sequence / coverpoint，并对孤儿负责（[vplan.md](references/vplan.md) §5）。调用方已经给出的冻结清单直接沿用；没给出则停下来向调用方要，不默认已经批准。清单未冻结就写激励 = 让 API 反定义验证目标。

| 步 | 动作 | 交付物 | 详 |
| --- | --- | --- | --- |
| 1 定架构 | 沿用调用方已给出的单/双顶层、块级 or 集成级、agent 主被动、DUT 连接方式（虚接口 / 抽象-具体类）；未给出则停下来问调用方 | 一张层次图 + 连接表 | `architecture.md` |
| 2 建骨架 | 一类一文件 → `*_pkg.sv` 聚合 → item/cfg/driver/monitor/agent/env/test | 可编译的空环境（能跑通 build/connect） | `components.md`、`templates/` |
| 3 写激励 | 定 use model（单向/双向/流水/乱序）→ 虚 sequence 协调 → 仲裁与 lock 策略 → 与 vplan 双向映射 | sequence 族 + 无孤儿的映射 | `sequences.md`、`vplan.md` |
| 4 建检查 | predictor + comparator + coverage 对照 vplan 行的 `测试步骤` 期望结果 | scoreboard + covergroup | `analysis-coverage.md` |
| 5 收口 | objection 与超时、RAL 一致性 | 可正常结束的 case | `end-of-test.md`、`ral.md` |
| 6 跑与收证 | 编译 → elaborate → 单 case → 覆盖率 → 回归（多 test × 多 seed，test 取自 vplan 中 `硅前用例` 为 `Yes` 的行）→ 按 `用例名称` 回填结果列 | case 日志 + 覆盖率报告 + waiver 表 + 回归汇总 + vplan 结果回填 | `run-and-evidence.md`、`vplan.md`、`scripts/uvm_run.py` |

## DV 任务闭环

调用方给出需求、测试目标和授权范围之后，按 [references/dv-flow.md](references/dv-flow.md) 执行。没有授权单，不进入闭环。缺这些时停下来向调用方要，不默认已经批准。

- 需求授权、最终签核由调用方给出。本 skill、DV Manager 和 Review Engineer 都不能代补、代签。
- 已有失败任务从 Debug Engineer 进入。没有失败任务的首轮不强制从 Debug Engineer 开始。
- Review Engineer 只审失败根因。Case Engineer 改完环境后、仿真前，仍跑 `uvm_review.py --strict`。
- 仿真失败回到 Debug Engineer。达到授权中的迭代上限后出报告，不自动加轮。上限未写时为 2。
- 新 case 必须再次得到调用方的 `CASELIST_APPROVED`。本 skill 不自行补这次批准。Spec Analyzer 不接管 `hdl-spec`。
- `TOOL=none` 只能记为无法继续，不能签核为通过。
- 记录默认写在 `build/uvm/dv/<task-id>/`。本 skill 不新增流程脚本。

## 决策门（调用方给出则沿用，未给出则问调用方）

调用方可以是人，也可以是上层 agent。嵌入用法和独立用法相同：调用方已经给出的决定直接沿用；没给出才停下来问调用方。本 skill 仍不自行拍板未给出的决定。已给出的决定留在调用方可核对的记录里。

- **单顶层 vs 双顶层**：要不要 emulation/加速、要不要跨项目复用 VIP。默认双顶层。调用方已选定则沿用。
- **DUT 连接方式**：虚接口（主流，仿真+加速都行）vs 抽象-具体类（**仅仿真**，不能用于加速/emulation）。调用方已选定则沿用。
- **agent 主被动**：DUT 侧接口若无激励需求必须 `UVM_PASSIVE`，省掉 driver/sequencer。调用方已给出该接口是否需要激励、或已指定主被动，则沿用并套用这条硬规则。
- **是否建 RAL**：有 CSR 就必须建；否则寄存器一致性没有证据。调用方或 spec 已写明有无 CSR，或已指定建不建 RAL，则沿用并套用这条硬规则。
- **覆盖率目标与 waiver 责任人**：无 owner 的覆盖率数字不可采信。调用方已给出则沿用。

需求授权、最终签核、`CASELIST_APPROVED` 不能由本 skill 自己补。调用方已经给出则沿用；没给出则停下来向调用方要，不默认已经批准。

## 证据等级

本 skill 使用自己的验证证据链。五级都由本 skill 产出：`[static]`，以及第 6 步的 `[build]` / `[sim]` / `[cov]` / `[regress]`。`[regress]` **单独列为一级**。后一级不能代替前一级。`[lint]` 属形态 A 的 RTL 侧，不在本 skill 范围。

| 等级 | 来源 | 能证明 | 不能证明 |
| --- | --- | --- | --- |
| `[static]` | 代码阅读 / `uvm_review.py` 扫描 | 结构和规范符合性 | 能编过、能跑、覆盖或稳定 |
| `[build]` | 编译和 elaborate | 能编过 | 这一次激励、覆盖率、稳定性 |
| `[sim]` | case 正常结束，且 `UVM_ERROR`、`UVM_FATAL` 为 0，并且确实跑过 sequence | 这一次激励下的行为 | 未覆盖激励；可签核 |
| `[cov]` | 功能覆盖率报告 + 有 owner 的 waiver；目标由授权给出，不设默认百分比 | 授权目标下的覆盖命中与缺口认领 | 比对是否正确；模型是否完备 |
| `[regress]` | 多 test、多 seed | 稳定性 | 形式化完备性；不能代替前面各级 |

- 后一级不能代替前一级。`[build]` 不能代替 `[static]`，`[sim]` 不能代替 `[build]`，`[cov]` 不能代替 `[sim]`，`[regress]` 不能代替 `[cov]` 或更前面的级。
- 通过一条 case 不等于可签核：还要看 vplan 行和覆盖率。`UVM_ERROR==0` 不等于 `[sim]` 成立（可能一条 sequence 都没跑）。
- `TOOL=none`、未跑 case、未出覆盖率必须写成没有，不能判通过。不得用「应该没问题」代替。

## 反模式速查（Top 10）

| 反模式 | 后果 | 正确做法 |
| --- | --- | --- |
| `uvm_field_*` 字段宏 + `super.build_phase()` | 隐式 auto-configuration，性能塌陷、行为不可预测 | 手写 `do_copy/do_compare/convert2string`，不调 `super.build_phase()` |
| `uvm_do` / `uvm_rand_send` 家族 | 隐式 create+randomize+start\_item，出错难定位 | 显式 `create → start_item → randomize → finish_item` |
| `default_sequence` / sequence library | 隐式启动、无法控制顺序与 objection | test 内 `seq.start(sequencer)` |
| `set_config_int/string/object`、`uvm_resource_db` | 已废弃 / 行为怪异 / 名字冲突 | 只用 `uvm_config_db#(cfg_class)` |
| driver/monitor 里 raise/drop objection | 每事务开销，仿真变慢 | `phase_ready_to_end()` + `fork/join_none` |
| scoreboard 读 DUT 内部层次信号 | 检查与 DUT 实现耦合，重构即失效 | 只接 monitor 的 analysis port |
| analysis port 传出句柄后原地修改 | 多个 subscriber 互相污染 | MCOW：`$cast(t, txn.clone())` |
| 自定义 phase / phase jumping | 极难调试，与复用冲突 | 用 fork/join 或 `uvm_barrier` 做同步点 |
| 回调（callback）做横切 | 注册步骤繁琐、顺序问题、内存开销 | 派生类 + factory override |
| `covergroup @(posedge clk)` + `iff` | 空采样、性能浪费、语义误解 | 包进类，只在有效时刻调 `sample()` |

完整清单与出处见 `references/anti-patterns.md`。

## 起手动作

新环境从 `templates/` 拷贝，按项目前缀改名，**不要从零手写类层次**：

```bash
cp -r <skill>/templates/* <proj>/tb/
# 1) 改 bus_if.sv 的信号与 clocking block
# 2) 改 bus_params_pkg（宽度/超时）、bus_item 字段
# 3) bus_pkg.sv 里按实际文件调整 include 列表
# 4) 先只跑通 build+connect（无 sequence），确认层次与 config_db 链路
# 5) 加 sequence → 加 scoreboard → 加 coverage
```

评审现有环境：

```bash
python <skill>/scripts/uvm_review.py <proj>/tb --strict     # error>0 则退出码 1
python <skill>/scripts/uvm_review.py <proj>/tb --json       # 给 CI 用
```

评审前先确认 vplan 存在且 `spec_rev` 与当前 spec 一致。没有 vplan 的环境，评审只能给 `[static]`：能判断"写得合不合规"，判断不了"验得够不够"。

跑起来并收证据（判据是 UVM 的，不找 `ALL CHECKS PASSED`）：

```bash
python <skill>/scripts/uvm_run.py build   --cmd "<仓库既定编译命令>"
python <skill>/scripts/uvm_run.py run     --cmd "<仓库既定仿真命令>" --test bus_smoke_test --seed 1
python <skill>/scripts/uvm_run.py check   --log build/uvm/logs/bus_smoke_test_1.log
python <skill>/scripts/uvm_run.py regress --cmd "<仿真命令>" --tests smoke,rw --seeds 1,7,13
# 退出码：0 通过 / 1 失败 / 2 TOOL=none（不得当通过）
```

## 资源

| 文件 | 内容 |
| --- | --- |
| [knowledge/README.md](knowledge/README.md) | **组件实现知识库入口**：阅读顺序、八组件速查、阶段×组件责任矩阵、贯穿五条 |
| [knowledge/01_driver.md](knowledge/01_driver.md) | driver：职责边界、两种 API 握手模型、BFM 不自启动、vif 由 agent 赋 |
| [knowledge/02_monitor.md](knowledge/02_monitor.md) | monitor：只读、COW 规则、协议识别放 BFM、ap 广播 |
| [knowledge/03_sequencer.md](knowledge/03_sequencer.md) | sequencer：只用 typedef、active 才建、仲裁速查、虚拟 sequencer 不推荐 |
| [knowledge/04_agent.md](knowledge/04_agent.md) | agent：cfg 成员与默认值、build 三步、四条固定连接、包目录结构 |
| [knowledge/05_sequence.md](knowledge/05_sequence.md) | sequence：三层结构、item 字段约定、API 用法、并发禁忌、配置与 override |
| [knowledge/06_env.md](knowledge/06_env.md) | env：聚合与跨接口连接、cfg 俄罗斯套娃、块级/集成级复用 |
| [knowledge/07_test.md](knowledge/07_test.md) | test：base/派生分工、build 六步、run 五步、objection 七条 |
| [knowledge/08_coverage.md](knowledge/08_coverage.md) | coverage：三层分工、uvm\_subscriber、covergroup 六条、多流 imp、RAL 覆盖率 |
| [references/architecture.md](references/architecture.md) | 双顶层、块级/集成级、DUT 连接、虚接口、抽象-具体类、参数化、加速约束 |
| [references/components.md](references/components.md) | 组件职责、factory、phasing、driver/monitor/agent、config\_db、包组织、命名 |
| [references/sequences.md](references/sequences.md) | item、API、四种 use model、仲裁/优先级/lock、slave、中断、分层、virtual sequence |
| [references/analysis-coverage.md](references/analysis-coverage.md) | analysis port/export/imp、predictor、scoreboard、in/out-of-order 比较、metric、post-run、覆盖率 |
| [references/end-of-test.md](references/end-of-test.md) | objection 语义、phase\_ready\_to\_end、drain\_time、超时、结束哨兵 |
| [references/ral.md](references/ral.md) | 寄存器模型结构、adapter、set\_sequencer、predictor、backdoor、内建序列、寄存器级检查 |
| [references/messaging-debug.md](references/messaging-debug.md) | 消息宏、report catcher、verbosity、plusargs、UVM 侧排查顺序 |
| [references/coding-guidelines.md](references/coding-guidelines.md) | Do's/Don'ts、SV 规范、宏成本收益、性能规范 |
| [references/anti-patterns.md](references/anti-patterns.md) | 反模式全表 + 评审清单（可直接当 checklist 用） |
| [templates/](templates) | `bus_if` / `tb_top_dual` / `bus_pkg` / item / cfg / driver / monitor / agent / seq / vseq / scoreboard / env / test / RAL adapter / coverage |
| [references/vplan.md](references/vplan.md) | **vplan（用例清单）**：产出时机与 `spec_rev` 锚定、确认表的列定义、测试步骤三段、结果列、双向映射与孤儿、变更传播 |
| [references/run-and-evidence.md](references/run-and-evidence.md) | **运行与证据**：六步运行环、UVM 判据、失败分类、覆盖率与 waiver、回归矩阵、反模式 |
| [scripts/uvm_review.py](scripts/uvm_review.py) | 静态扫描环境代码命中上述反模式（`--strict` 有命中即非零退出） |
| [scripts/uvm_run.py](scripts/uvm_run.py) | **运行驱动**：`build` / `run` / `check` / `regress`；按 UVM report summary 判定，不依赖哨兵字符串 |
| [references/dv-flow.md](references/dv-flow.md) | **DV 任务闭环**：授权后的 9 步、失败再入、迭代上限、记录目录 |
| [references/roles/](references/roles) | DV Manager、Debug Engineer、Review Engineer、Spec Analyzer、Case Engineer、EDA Tools |
| [templates/dv-intake.md](templates/dv-intake.md) 等 | 授权、失败分析、根因评审、判定、报告、签核的记录模板 |
