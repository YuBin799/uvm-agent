# end-of-test

# 结束判据与 objection（end-of-test）

覆盖主题：结束判据与 objection 机制、phase\_ready\_to\_end、transactor 的相位策略。

---

## 1. 语义

- 一个耗时 phase 结束的条件：**该 phase 上的 objection 计数归零**。
- 所有耗时 phase 结束 → 进入 cleanup phase（extract/check/report）→ 仿真结束。
- `raise_objection(obj, description, count=1)` / `drop_objection(...)`：按层次向上传播，归零时触发 `all_dropped()` 与可选 `drain_time`。

**铁律**：objection 只在 **test 的耗时 phase** 里 raise/drop，因为只有 test 知道"激励全发完且处理完了"。

---

## 2. test 的标准写法

```systemverilog
class bus_base_test extends uvm_test;
  `uvm_component_utils(bus_base_test)

  task reset_phase(uvm_phase phase);
    phase.raise_objection(this, "reset sequence running");
    reset_seq.start(m_env.bus_agent.m_sequencer);
    phase.drop_objection(this, "reset sequence done");
  endtask

  task configure_phase(uvm_phase phase);
    phase.raise_objection(this, "config sequence running");
    cfg_seq.start(m_env.cfg_agent.m_sequencer);
    phase.drop_objection(this, "config sequence done");
  endtask

  task main_phase(uvm_phase phase);
    phase.raise_objection(this, "main traffic running");
    fork
      traffic_seq.start(m_env.bus_agent.m_sequencer);
      resp_seq.start(m_env.slave_agent.m_sequencer);   // 常驻 responder
    join_any
    disable fork;                                     // 收尾：停掉常驻线程
    phase.drop_objection(this, "main traffic done");
  endtask
endclass
```

细节：

- **description 必填**：调试 objection 卡住时，日志里的描述是唯一线索。
- `count` 用默认值 1，除非有明确的多资源计数需求。
- **不要**在 driver/monitor 里 raise/drop：每事务一次的开销会让仿真显著变慢。
- 常驻线程（responder、monitor 里的 forever）**不收 objection**；收尾用 `disable fork` / `kill()` 显式停掉。

---

## 3. `phase_ready_to_end()`：延后结束而不逐事务 objection

transactor 与端到端 scoreboard 需要"所有激励发完后，我还差几拍/还差几笔没比完"——

```systemverilog
function void phase_ready_to_end(uvm_phase phase);
  if (!is_ok_to_end()) begin
    phase.raise_objection(this, "not yet ready to end phase");
    fork begin
      wait_for_ok_end();                       // 等内部队列排空 / 最后一笔比对完成
      phase.drop_objection(this, "ok to end phase");
    end join_none
  end
endfunction
```

- `fork ... join_none` 是关键：不能阻塞 `phase_ready_to_end()` 本身。
- 另有 **object-to-all / object-to-one** 两种 phasing policy 在 transactor/scoreboard 中的用法；默认配置下用上面的写法即可。
- `is_ok_to_end()` 判据要**具体**：`m_pending.size()==0 && !m_inflight`，不要写 `return 1` 敷衍。

**drain\_****time**：只在 `uvm_top` 或顶层 test 上设，且尽量不用。它会让所有 phase 结束都多等一截，是性能税。

---

## 4. 结束哨兵（不许只看 UVM\_ERROR==0）

`report_phase` 打印固定字符串，供脚本/CI 判定：

```
UVM ALL CHECKS PASSED (errors=0, mismatches=0, coverage=98.7%, waivers=reviewed)
```

失败时：

```
UVM CHECK FAILED: errors=2, pending=3, coverage=91.3% (target=98%), unwaived_bins=7
```

实现要点：

- **errors**：用 `uvm_report_server::get_server().get_severity_count(UVM_ERROR)` + `UVM_FATAL`，不要自己数 `uvm_error` 出现次数。
- **mismatches / pending**：来自 comparator 的统计与残留队列。
- **coverage**：从 covergroup 的 `get_coverage()` 或工具导出的覆盖率数据库读，**不要**手填。
- **waivers**：waiver 表文件存在且已评审（有 owner/date），否则哨兵不成立。
- `UVM_ERROR==0` 但 `m_matches==0`（一笔都没比）**必须判失败**——这是最危险的假通过。

| 判据 | 单独是否足够 |
| --- | --- |
| `UVM_ERROR == 0` | 否（可能什么都没跑） |
| coverage 达目标 | 否（可能比对器没接） |
| 两者都满足但无 waiver 表 | 否（未覆盖点没人认领） |
| 三者 + 哨兵行 | 是（`[sim]+[cov]`） |

---

## 5. 超时与防挂死

- `uvm_top.set_timeout(10ms, 0)` 或命令行 `+UVM_TIMEOUT=1000000,NO_OVERRIDE`。
- `set_report_max_quit_count(N)`（或 `+UVM_MAX_QUIT_COUNT=N`）限制 error 刷屏并让仿真尽快退出。
- 回归脚本侧再加一层 wall-clock 超时（kill 仿真进程），因为 objection 卡死时 UVM 自己的 timeout 未必触发。
- 相位卡住排查顺序：`+UVM_PHASE_TRACE` → `+UVM_OBJECTION_TRACE` → 找谁 raise 了没 drop（见 `messaging-debug.md §5`）。
