# DV 任务闭环（dv-flow）

本文件是 `uvm-env` 的外层编排。它规定调用方授权之后，任务如何在角色之间流转。调用方可以是人，也可以是上层 agent。
六条铁律、六步工作流、vplan 冻结和 UVM 判据仍然有效；本流程不改那些纪律。

本 skill 没有独立的流程脚本，也没有 hook。门禁靠本文件、角色文档和任务目录里的记录执行。
调用方按记录判断下一步，不把口头结论当成已经过门。

## 1. 何时进入

同时满足下面三条，才进入本闭环：

1. 调用方已经提交需求、测试目标和授权范围，记录在任务目录的 `intake.md`。已经给出的授权直接沿用；没给出则停下来向调用方要，不默认已经批准。
2. 调用方加载了本 skill，并按本文执行。
3. 任务属于本 skill 覆盖的 IP 级及以上 UVM 环境。模块级或 directed tb 若不属于本 skill，本 skill 不处理，交给调用方决定下一步。

没有授权单时，其它 skill 可以继续做原有的环境评审或单次 `uvm_run.py`，但不得进入本闭环，也不得签核。

授权范围至少写明：

- 本次允许改什么：只分析，或允许改验证环境。
- 迭代上限。未写时按 **2**。调用方可以改这个数。
- 是否允许新增 case。未写时视为不允许。
- 记录目录。未写时用 `build/uvm/dv/<task-id>/`。

## 2. 记录目录

默认目录：调用方项目的 `build/uvm/dv/<task-id>/`。

| 文件 | 谁写 | 模板 |
| --- | --- | --- |
| `intake.md` | 调用方 | `templates/dv-intake.md` |
| `plan.md` | DV Manager | 角色文档规定的字段，无单独模板 |
| `debug.md` | Debug Engineer | `templates/dv-debug-record.md` |
| `review.md` | Review Engineer | `templates/dv-review-record.md` |
| `decision.md` | DV Manager | `templates/dv-manager-decision.md` |
| `report.md` | DV Manager | `templates/dv-report.md` |
| `signoff.md` | 调用方 | `templates/dv-signoff.md` |

仿真与编译日志仍写到现有的 `build/uvm/logs/`。任务记录引用这些日志路径，不另造一套判据。

`<task-id>` 由 DV Manager 在授权后指定，写入 `intake.md` 与 `plan.md`。同一任务的后续迭代复用同一个目录，新记录追加或按迭代号分节，不另开互不相认的目录。

## 3. 九步

正式边只有下面这些。Manager 在判定里用文字说明下一步，不另增未确认的回边。

1. **调用方提出需求、测试目标和授权范围。**  
   写入 `intake.md`。缺需求、缺目标或缺授权范围时，停在本步，向调用方要，不默认已经批准。

2. **DV Manager 理解需求、拆解任务、制定执行计划。**  
   写入 `plan.md`。计划必须指向已有的冻结基线：已 `SPEC_APPROVED` 的 spec、已 `CASELIST_APPROVED`/`FROZEN` 的 vplan、design-intent。基线缺失时只记缺口并停止，不自行发明 case 清单。

3. **自动调度进入协作与迭代。**  
   已有失败任务直接进入 Debug Engineer，不重走授权，除非授权范围本身变了。  
   没有失败任务时，不强制从 Debug Engineer 开始。Manager 按计划进入 Spec Analyzer / Case Engineer，或在环境与用例已经具备时直接进入 EDA Tools。

4. **Debug Engineer 做失败分析，Review Engineer 独立评审根因。**  
   使用本 skill 时，debug 只走 [messaging-debug.md](messaging-debug.md) 和 Debug Engineer。  
   Debug 只写 `debug.md`，不改代码。Review 只写 `review.md`，不改分析原文，也不改环境。  
   同一份失败分析默认只评一次。评审不通过就进入第 6 步，不在评审环节里自行重做分析。

5. **评审通过后，EDA Tools 编译、仿真并采集结果。**  
   评审通过且授权允许改验证代码、结论又要求改环境时，先由 Case Engineer 修改，再跑 `python <skill>/scripts/uvm_review.py <proj>/tb --strict`。静态评审未通过，不得进入仿真。  
   然后按 `run-and-evidence.md` 调用现有 `uvm_run.py`。  
   **仿真失败回到 Debug Engineer。** 若当前迭代已经达到授权中的上限，不再回到 Debug，改走第 8 步，停止原因记为达到迭代上限。  
   评审通过但结论是设计问题，或无需改代码、也无需再跑：不进入仿真，直接到第 6 步。

6. **评审不通过，或仿真通过后，由 Manager 判断是否满足任务目标。**  
   判定只引用已有证据：`[static]`、`[build]`、`[sim]`、`[cov]`、`[regress]`、vplan 行的结果列、waiver。  
   spec 已变但尚未再次 `CASELIST_APPROVED` 的行，即使回归全绿，也不得判目标达成。  
   `TOOL=none`、case 未跑、覆盖率未生成时，必须写「没有」，不得判通过。

7. **若还需补充验证，Spec Analyzer 做规格分析，Case Engineer 做用例开发，再回到自动协作。**  
   Spec Analyzer 只对照已批准 spec 与当前 vplan，指出缺口、未重批的过期行和规格疑问，不改 spec，不起草清单。  
   新 case 必须再次得到调用方的 `CASELIST_APPROVED`，并按 `vplan.md` §8 做变更传播。本 skill 不自行补这次批准。批准之前，Case Engineer 不得实现。  
   Case Engineer 只实现已批准项。改完环境后、再次进入 EDA 前，仍跑 `uvm_review.py`。

8. **停止并出报告。**  
   下列任一成立时，DV Manager 汇总结果、评估风险、写 `report.md`：  
   - 任务目标达成；  
   - 达到迭代上限；  
   - 判定为设计问题；  
   - 无法继续，包括无工具、命令未配置、无法复现且授权不允许继续。  
   报告不是签核。

9. **调用方确认结果并最终签核。**  
   调用方填写 `signoff.md`。调用方可以是人，也可以是上层 agent。本 skill、DV Manager 和 Review Engineer 都不能代签，也不自行补签核。缺签核时停下来向调用方要。  
   `TOOL=none` 只能签「无法继续」，不能签核为通过。

## 4. 迭代怎么计数

- 授权并完成计划后，迭代号从 1 开始。
- 一次迭代是一轮自动协作：从本轮入口做到 Manager 判定，或做到仿真失败后的去向决定。
- 仿真失败且迭代号小于上限：迭代号加 1，回到 Debug Engineer。
- Manager 判定还需补充验证且迭代号小于上限：迭代号加 1，进入 Spec Analyzer。
- 迭代号已经等于上限时，不再进入下一轮，走第 8 步。
- 上限以本次 `intake.md` 为准。未写时为 2。达到上限后不自动加轮。

## 5. 和六步工作流的关系

六步工作流仍是建环境的实现顺序：定架构、建骨架、写激励、建检查、收口、跑与收证。
DV 闭环决定何时调用其中哪一步。

- 新建环境且没有失败任务时，计划可以按六步推进。
- 已有失败任务时，从 Debug Engineer 进入，不要求先重做架构。
- 第 6 步「跑与收证」就是本流程的 EDA 步，命令和判据不另起一套。

## 6. 角色入口

| 角色 | 文档 |
| --- | --- |
| DV Manager | [roles/dv-manager.md](roles/dv-manager.md) |
| Debug Engineer | [roles/debug-engineer.md](roles/debug-engineer.md) |
| Review Engineer | [roles/review-engineer.md](roles/review-engineer.md) |
| Spec Analyzer | [roles/spec-analyzer.md](roles/spec-analyzer.md) |
| Case Engineer | [roles/case-engineer.md](roles/case-engineer.md) |
| EDA Tools | [roles/eda-tools.md](roles/eda-tools.md) |

需求授权、清单批准和最终签核由调用方给出。调用方可以是人，也可以是上层 agent。本 skill 及其角色不自行补这些批准；缺则停下来向调用方要，不默认已经批准。单次执行时，其余角色是同一代理的分步身份。独立评审靠「先有 `debug.md`，再另写 `review.md`」保证，不假设第二名真人。

## 7. 明确不做

- 不引入外部插件、hook、`.rat` 状态目录或新的流程脚本。
- 不使用 sequence library、`default_sequence`、`config_db` 通配 scope、单顶层默认值。
- 不把默认覆盖率百分比写进本流程。覆盖率目标仍由调用方按 coverpoint 给出。已经给出则沿用；没给出则停下来向调用方要。
- 不用哨兵字符串判定通过。
- Debug Engineer 不改 RTL，也不把 RTL 行号修复写成已完成根因。确认是 DUT 行为问题时，交给 `hdl-debug`。本仓库没有该 skill 时，记录里写明 RTL 根因未在本 skill 内完成。
