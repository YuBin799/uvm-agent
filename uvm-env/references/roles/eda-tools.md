# EDA Tools

本角色只包装现有运行驱动，不新增仿真能力，不绑定具体仿真器。

判据和命令以 [../run-and-evidence.md](../run-and-evidence.md) 与 `scripts/uvm_run.py` 为准。

## 何时执行

仅在 [../dv-flow.md](../dv-flow.md) 允许进入仿真时执行：根因评审已通过，且若改过环境，则 `uvm_review.py --strict` 已通过。没有失败任务、Manager 计划直接跑已有环境时，也可以进入本步。

## 命令

使用仓库既定的编译和仿真命令：

```bash
python <skill>/scripts/uvm_run.py build   --cmd "<仓库既定编译命令>"
python <skill>/scripts/uvm_run.py run     --cmd "<仓库既定仿真命令>" --test <test> --seed <seed>
python <skill>/scripts/uvm_run.py check   --log build/uvm/logs/<test>_<seed>.log
python <skill>/scripts/uvm_run.py regress --cmd "<仿真命令>" --tests <tests> --seeds <seeds>
```

退出码：`0` 通过，`1` 失败，`2` 无工具或无命令。退出码 `2` 记为 `TOOL=none`，不得当通过。

## 结果怎么交回

- 通过：把命令、日志路径、test、seed 和 report summary 交给 DV Manager，进入目标判定。
- 失败：交回 Debug Engineer。若已达迭代上限，交回 DV Manager，走报告，不再分析后继续改。
- `TOOL=none`：交回 DV Manager，停止原因记为无法继续。

覆盖率报告若由仓库命令生成，记录报告路径。`uvm_run.py` 不解析覆盖率；报告不存在时写「没有」，不把 `UVM_ERROR=0` 单独写成覆盖率达标。

## 不做

- 不改通过判据，不寻找哨兵字符串。
- 不在仿真失败后直接改代码再跑。
- 不把编译通过写成 `[sim]`。
