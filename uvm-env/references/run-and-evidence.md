# run-and-evidence

# 运行与证据（run-and-evidence）

本文件是 `uvm-env` 的参考文件：**环境建好之后怎么跑、怎么判通过、怎么收证据、怎么组织回归**。
本 skill **自包含**：构建、跑 case、覆盖率、回归全部在本 skill 内完成，不依赖其它 skill 的 runner。

> 为什么必须自包含：通用 HDL 验证脚本的通过判据是「日志里出现 `ALL CHECKS PASSED` 哨兵」。
> UVM 环境没有这个哨兵，日志结构也不同（`UVM_ERROR : N` / `UVM_FATAL : N` 报告摘要 + 正常结束）。
> 用哨兵式 runner 跑 UVM，结果只有两种：永远判失败，或为了让它通过而在 `report_phase` 里伪造一个哨兵。两者都不可接受。

## 1. 六步运行环

| 步 | 动作 | 通过条件 | 产出 |
| --- | --- | --- | --- |
| 1 | **编译**（UVM 库 + 环境包） | 编译 0 error | 编译日志 |
| 2 | **elaborate**（`build` 目标） | 无 unresolved / 无层次名错误 | elab 日志、`[build]` |
| 3 | **跑单 case** | 仿真正常结束，且 `UVM_ERROR=0`、`UVM_FATAL=0` | case 日志、`[sim]` |
| 4 | **覆盖率合并** | 覆盖率库生成、报告可读 | 覆盖率报告、`[cov]` |
| 5 | **回归**（多 test × 多 seed） | 全绿；失败 case 可凭 seed 复现 | 回归汇总、`[regress]` |
| 6 | **收口** | waiver 表有 owner 与到期日 | waiver 表、完成判据 |

第 3 步与第 4 步**不可互相替代**：`UVM_ERROR=0` 只说明“没报错”，不说明“激励打到点上”；覆盖率达标也不说明“比对正确”。

## 1.1 DV 闭环里的 EDA 步

任务闭环见 [dv-flow.md](dv-flow.md)。EDA 步只调用本文的命令和 `scripts/uvm_run.py`，不另设判据。

- 进入条件：根因评审已通过；若 Case Engineer 改过环境，`uvm_review.py --strict` 也已通过。没有失败任务时，DV Manager 可以按计划直接跑已有环境。
- 仿真失败：回到 Debug Engineer。已达到授权中的迭代上限时，不再回去，由 DV Manager 出报告。
- 退出码 `2`（`TOOL=none`）：记为无法继续，不得当通过，也不能签核为通过。
- 日志仍写在 `build/uvm/logs/`。任务记录默认在 `build/uvm/dv/<task-id>/`，只引用日志，不改写判定。

## 2. 判据（唯一口径）

通过 = 下面三条同时成立：

1. 仿真**正常结束**（走到 `$finish` / `run -all` 返回；挂死、超时、被外部 kill 均判失败）；
2. `UVM_ERROR : 0` 且 `UVM_FATAL : 0`（来自 UVM report summary，不是自己 grep 关键词）；
3. 覆盖率报告已生成，且达到约定目标或缺口有 waiver。

不成立的常见伪装：

| 现象 | 真实含义 |
| --- | --- |
| 日志最后一行是 `UVM_INFO`，但进程被 kill | 没正常结束，判失败 |
| `UVM_ERROR : 0`，一条 sequence 都没跑 | 空跑，`[sim]` 不成立 |
| 覆盖率 100%，scoreboard 从未触发比对 | 只证明激励打到点，不证明正确 |
| `report_phase` 里自己打印 `ALL CHECKS PASSED` | 伪造哨兵，禁止 |

**vplan 行 `测试步骤` 里的期望结果必须落成 **`check_phase`** 里的 **`UVM_ERROR`**。** `uvm_run.py` 只读 report summary：环境没把"这行该验的行为不对"转成错误，runner 就会判绿。也就是说 `UVM_ERROR=0` 只覆盖"环境自己认为错了"的部分，覆盖不到没写进检查的东西（每行的期望写法见 [vplan.md](vplan.md) §3）。反过来，`check_phase` 报出的错也要能指回具体某一行 vplan 的 `用例名称`，否则无法判断是漏检还是误报。

## 3. 命令

优先用仓库既有的构建脚本 / Makefile；没有时用本 skill 的 `scripts/uvm_run.py`（零依赖，只用标准库）：

```bash
# 1) 编译 + elaborate
python <skill>/scripts/uvm_run.py build --cmd "<仓库既定的编译命令>"

# 2) 跑单个 case
python <skill>/scripts/uvm_run.py run --cmd "<仓库既定的仿真命令>" --test bus_smoke_test --seed 1

# 3) 只校验已有日志（CI 里复用）
python <skill>/scripts/uvm_run.py check --log build/uvm/logs/bus_smoke_test_1.log

# 4) 回归：多 test × 多 seed
python <skill>/scripts/uvm_run.py regress --cmd "<仿真命令>" \
       --tests bus_smoke_test,bus_rw_test --seeds 1,7,13

# 5) 给 CI 的机器可读结果
python <skill>/scripts/uvm_run.py check --log <log> --json
```

退出码：`0` 通过 / `1` 失败 / `2` 无工具或无命令（`TOOL=none`，**不得当作通过**）。

命令统一用角色称呼（“仓库既定的编译命令 / 仿真命令”），不绑定具体仿真器；`uvm_run.py` 只负责**执行 + 解析 + 判定**，不替仓库决定工具链。

## 4. 失败分类与第一个动作

按日志特征先分类，再动手——直接改代码是最常见的浪费。

| 失败类型 | 典型特征 | 第一个动作 |
| --- | --- | --- |
| 编译错 | 编译阶段 error，含文件行号 | 修语法/类型/包顺序；先确认 `pkg` import 顺序 |
| elaborate 错 | 编译过、elab 报 unresolved / 层次名不存在 | 查 `config_db` 路径字符串与 `run_test()` 名字是否一致 |
| 配置没送到 | 组件字段全是默认值 | 在 `build_phase` 里打印关键 cfg 字段；确认 `set` 在 `build` 之前、路径匹配 |
| 事务没到 driver | monitor 有事务、driver 不动 | 查 sequencer–driver 连接（`seq_item_port` 连了吗）、`run_phase` 是否在跑 |
| `UVM_ERROR` | report summary \> 0 | 按 `UVM_ERROR` 的 ID 分组看第一条，不要看最后一条 |
| 挂死 / 超时 | 仿真不结束、无新日志 | 查 objection 是否没人 drop、`phase_ready_to_end` 是否死循环；先看 phase trace |
| 覆盖率不涨 | 报告 0% 或某 coverpoint 恒 0 | 查 `sample()` 是否真被调用、covergroup 是否在有效时刻采样 |

排查顺序与消息控制（verbosity、report catcher、断点式 `uvm_info` 插桩）见 [messaging-debug.md](messaging-debug.md) §5。使用本 skill 时，debug 只走该节；DV 闭环里再走 Debug Engineer。UVM 侧排查由本 skill 完成。跨到 RTL 语义、DUT 波形或时序根因时，可交 `hdl-debug`。本仓库没有该 skill 时，写明 RTL 根因未在本 skill 内完成。

## 5. 覆盖率与 waiver

覆盖率报告必须能回答三个问题：**谁的目标、谁在看、缺口谁负责**。

waiver 表每行至少五列：

| coverpoint / bin | 未覆盖理由 | 替代覆盖手段 | owner | 到期日 |
| --- | --- | --- | --- | --- |
| `cg_bus.cp_len.len_max` | 协议上限长度，DUT 侧不产生 | 定向 case `len_max_test` 已覆盖 | 张三 | 2027-03-01 |

- 没有 owner 的 waiver 不成立；没有到期日的 waiver 等于永久豁免，禁止。
- waiver 只能豁免**覆盖点**，不能豁免**比对失败**。

## 6. 回归矩阵

| 维度 | 怎么取 | 记录 |
| --- | --- | --- |
| test | **取自 vplan 的 `硅前用例` 列**（值为 `Yes` 的行），test 名与该行 `用例名称` 一致，不在回归阶段另行挑选 | test 名进日志文件名 |
| seed | 固定基线 seed 集合（如 1,7,13,29），不是纯随机 | seed 写进日志名，失败可复现 |
| 配置 | cfg 的合法组合抽样，不是全排列 | 组合编号进日志 |
| 错误注入 | 开关默认关；开启时**记录 seed + 注入点 + 注入时刻** | 三者缺一，问题不可回放 |

- **回归集合不是自选**：跑哪些 test 由 vplan 的 `硅前用例` 列决定，值为 `Yes` 的行才进入本 skill 的 UVM 回归。清单外临时加的 case 要么补进清单并再次获得 `CASELIST_APPROVED`，要么不计入验证结论——两不留，清单就会慢慢与实际跑的东西脱钩。
- 回归结论只看**汇总**（通过数/总数 + 失败清单），不看“最后一条日志”。
- 失败清单里每条都要带 test + seed + 日志路径，否则无法复现。
- 随机激励必须绑定 coverpoint：**没有对应 coverpoint 的 random sequence 视为无效激励**。

## 7. 证据产出（与 SKILL.md 的证据等级一一对应）

| 等级 | 产出物 | 谁产生 |
| --- | --- | --- |
| `[static]` | `uvm_review.py` 扫描结果 | 本 skill |
| `[build]` | 编译 + elaborate 日志（0 error） | 本 skill（第 1–2 步） |
| `[sim]` | case 日志 + report summary（`UVM_ERROR=0`、正常结束） | 本 skill（第 3 步） |
| `[cov]` | 覆盖率报告 + waiver 表 | 本 skill（第 4 步） |
| `[regress]` | 多 test × 多 seed 汇总 | 本 skill（第 5 步） |

- 报告必须引用**实际命令、工具名与版本、日志路径、seed**；没有日志的“应该没问题”不算证据。
- 每条 `[sim]` / `[cov]` 结论都要能指回 [vplan](vplan.md) 的一行（`用例名称`）。指不回去的 case 属于临时试验：不进验证结论，也不计入覆盖率目标的达成。
- 工具缺失或命令未配置 → `TOOL=none`** 明说**，不得用“没报错”代替通过。

## 8. 反模式

| 反模式 | 后果 |
| --- | --- |
| 编译过就宣称 `[sim]` | 一条 case 没跑，验证结论为空 |
| 只跑一条 smoke 当回归 | 稳定性无证据，随机 bug 留在硅上 |
| 用 `UVM_ERROR=0` 单独判通过 | 空跑也满足该条件 |
| 在 `report_phase` 打印哨兵字符串骗过 runner | 伪造证据，比不验证更危险 |
| 覆盖率达标即签核 | 覆盖率不证明比对正确，verdict 仍归 review |
| 回归失败只记“挂了”不记 seed | 问题不可复现，等于没发现 |
| 清单外另写 case 跑绿当作完成 | 验证结论与 vplan 脱钩，覆盖率与清单无法对账 |
