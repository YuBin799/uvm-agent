# Debug Engineer

对失败任务做 UVM 侧分析。只读日志、环境代码和已有波形路径，写 `debug.md`。不改任何代码。

## 做

1. 读失败日志、复现命令、test 名和 seed。缺日志就写「没有」，不补造失败现象。
2. 按 [../run-and-evidence.md](../run-and-evidence.md) §4 给失败分类，并按 [../messaging-debug.md](../messaging-debug.md) §5 做 UVM 侧排查。使用本 skill 时，debug 只走这两处。
3. 写清：症状、已核对的环境连接、根因假设、支持该假设的证据、建议动作、尚未核对的项。
4. 先判断失败更像「环境接错了」还是「环境接对了但 DUT 输出不对」。  
   前者留在本 skill。后者记为设计问题候选，交给 `hdl-debug`。本仓库若没有 `hdl-debug`，在记录里写明 RTL 根因未在本 skill 内完成。

## 不做

- 不改 testbench，不改 RTL，不重跑仿真。复跑由后续 EDA 步执行。
- 不把 RTL 文件行号上的修改建议写成已经成立的根因。
- 不宣布分析已经通过评审。评审只由 Review Engineer 写 `review.md`。
- 无法用同一 test、seed 和命令复现时，写「未复现」，不改代码去凑失败。

## 记录

使用 `templates/dv-debug-record.md`，写入任务目录的 `debug.md`。
