# messaging-debug

# 消息与调试（messaging-debug）

覆盖主题：消息系统、内建调试、verbosity、命令行处理。

---

## 1. 消息宏

| 宏 | 用途 | 纪律 |
| --- | --- | --- |
| ``uvm_info(ID, MSG, VERB)` | 正常信息 | 默认 `UVM_MEDIUM`；每事务打印用 `UVM_HIGH` 或更高 |
| ``uvm_warning` | 可疑但可继续 | 不要用 warning 替代 error |
| ``uvm_error` | 检查失败 | 必须带 `ID`，便于 report catcher / 过滤 |
| ``uvm_fatal` | 环境不可继续（配置缺失、cast 失败） | 只在"继续跑没有意义"时用 |

- 用宏而不是 `uvm_report_info()` 直接调用：宏会**先判断是否被过滤**再做字符串拼接（省性能），并自动附文件名行号。
- `ID` 用**组件名或检查名**（`"SB_MISMATCH"`、`"ADAPTER"`），不要用 `"ERROR"` 这种泛化 ID。
- 高频路径（每拍采样、每事务）**禁止**无条件 ` `uvm_info`；用 `if (uvm_report_enabled(UVM_HIGH))` 包住重字符串构造。

---

## 2. Report catcher

```systemverilog
class err_demote_catcher extends uvm_report_catcher;
  `uvm_object_utils(err_demote_catcher)
  function new(string name = "err_demote_catcher"); super.new(name); endfunction

  virtual function action_e catch();
    if (get_id() == "KNOWN_RTL_ISSUE" && get_severity() == UVM_ERROR) begin
      set_severity(UVM_WARNING);
      set_message($sformatf("[demoted] %s", get_message()));
    end
    return THROW;                 // THROW=继续传给下一个 catcher；CAUGHT=就此交给 server
  endfunction
endclass

// 注册（在 test 的 build_phase 或 end_of_elaboration_phase）
err_demote_catcher c = new("c");
uvm_report_cb::add(null, c);      // null = 全局；也可挂到某个组件
```

- 用途：**降级已知问题**、改写消息内容、按 id 收集统计。
- **不要**用 catcher 把真 error 静默掉——降级必须留 `[demoted]` 前缀 + 在 waiver 表登记。
- 多个 catcher 按注册顺序执行；`catch()` 里不能有耗时操作。

---

## 3. Verbosity

| 级别 | 用途 |
| --- | --- |
| `UVM_NONE` | 只在 fatal 时 |
| `UVM_LOW` | 关键里程碑（build 完成、test 开始/结束、哨兵） |
| `UVM_MEDIUM` | 事务级摘要（默认） |
| `UVM_HIGH` | 每事务细节 |
| `UVM_FULL` / `UVM_DEBUG` | 逐拍、逐字段 |

- 默认 verbosity 由 `+UVM_VERBOSITY=UVM_LOW` 之类控制；**代码里不要硬编码 **`UVM_HIGH`** 打印每拍信息**，否则回归日志爆炸。
- 定向调试时按组件设：`uvm_top.set_report_verbosity_level_hier(UVM_HIGH)` 或只对某组件设，缩小范围。

---

## 4. 内建 plusargs

| plusarg | 作用 | 典型用途 |
| --- | --- | --- |
| `+UVM_TESTNAME=xxx` | 指定要跑的 test | 回归脚本 |
| `+UVM_VERBOSITY=UVM_HIGH` | 全局 verbosity | 单 case 调试 |
| `+UVM_TIMEOUT=<time>,<OVERRIDE>` | phase 超时 | 防挂死 |
| `+UVM_MAX_QUIT_COUNT=N,NO_OVERRIDE` | error 达 N 条后退出 | 回归省时间 |
| `+UVM_PHASE_TRACE` | 打印 phase 开始/结束 | 卡相位 |
| `+UVM_OBJECTION_TRACE` | 打印 objection raise/drop 来源 | 谁没 drop |
| `+UVM_CONFIG_DB_TRACE` | 打印 config\_db 的 set/get | 配置取不到 |
| `+UVM_RESOURCE_DB_TRACE` | 打印 resource\_db（老代码） | 兼容老环境 |
| `+UVM_CB_TRACE_ON` | 打印 callback 注册 | 排查 callback 顺序 |

这些是 **Accellera 实现的调试特性**，不在 IEEE 1800.2 LRM 里，但 1.1a\~1.2 都支持。换仿真器前确认支持情况。

---

## 5. UVM 侧排查顺序（与 `hdl-debug` 分工）

使用本 skill 时，debug 只走本节；DV 闭环里再走 Debug Engineer。本 skill 做"UVM 环境自身"的定位。DUT 行为/波形/时序根因可交 `hdl-debug`。本仓库没有该 skill 时，写明 RTL 根因未在本 skill 内完成。

| 症状 | 先查 | 再看 |
| --- | --- | --- |
| 环境没建起来 / `run_test` 找不到 test | top module 是否 `import` 了 test 包；包是否被编译 | `+UVM_CONFIG_DB_TRACE`；`create()` 是否用了 `new` |
| 某组件 `config_db::get` 失败 | set 的 scope 与 get 的 scope 是否匹配（层次名拼写、`uvm_test_top` 前缀） | `+UVM_CONFIG_DB_TRACE` 看 set 的路径 |
| 仿真 0 时刻就结束 | 没有任何 objection；test 是否真的启动了 sequence | `+UVM_OBJECTION_TRACE` |
| 仿真挂死不结束 | 谁 raise 了没 drop；`fork...join` 里是否等一个永不到来的事件 | `+UVM_PHASE_TRACE` + `+UVM_OBJECTION_TRACE` |
| scoreboard 一笔没比 | monitor 的 `ap` 是否 `connect`；`connect_phase` 是否执行；monitor 采样条件是否永假 | 在 `write()` 里打一条 `UVM_HIGH` |
| mismatch 洪水 | 第一个 mismatch 是哪个；期望值来源是否正确（predictor 接错？） | 用 first divergence 定位，别逐条看 |
| 覆盖率一直是 0 | covergroup 是否在构造函数里 `new`；`sample()` 是否被调；是否被 `option.per_instance` 影响 | 打印 `cg.get_inst_coverage()` |
| 换 seed 就挂 | 是否有未初始化句柄、顺序依赖、`#0` 延迟 | `+ntb_random_seed` 复现 |

**边界**：确认是"环境接错了"→ 本 skill；确认是"环境接对了但 DUT 输出不对"→ `hdl-debug`。

DV 闭环中的 Debug Engineer 只使用本节和 [run-and-evidence.md](run-and-evidence.md) §4。它不改 RTL，也不把 RTL 修改建议写成已完成的根因。DUT 行为、波形和时序根因仍交 `hdl-debug`。本仓库没有该 skill 时，任务报告写明 RTL 根因未在本 skill 内完成。

---

## 6. 日志与可复现

- 每次回归记录：**test 名、seed、plusargs 全集、UVM 版本、仿真器版本、覆盖率目标**。
- 失败 case 必须能从日志重建命令行；只写"XX test 挂了"不算报告。
- 哨兵行（`UVM ALL CHECKS PASSED ...`）由脚本 grep，人工看日志不算证据。
