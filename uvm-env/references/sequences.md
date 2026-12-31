# sequences

# Sequence 与驱动（sequences）

覆盖主题：sequence item、事务方法、sequence API、sequencer、激励生成、override、virtual/layered sequence、sequence library、use model、仲裁、中断。

---

## 0. 硬规矩

1. **只用两种启动方式**：`seq.start(sequencer)`（sequence 级）、`start_item()/finish_item()`（item 级）。
2. **禁用 **`uvm_do`** 家族 18 个宏**（`uvm_do`、`uvm_do_on`、`uvm_do_with`、`uvm_rand_send*`、`uvm_send`、`uvm_create`…）。它们把「create → 随机 → 仲裁 → 发送」压成一行，出错时你不知道错在哪一步。
3. **禁用 sequence library / **`default_sequence`。启动时刻与 objection 全隐式，无法控制顺序。
4. **禁用 **`pre_body()/post_body()`：是否被调用取决于调用方式（`start()` 的 `call_pre_post` 参数）。把这段逻辑写到 `body()` 开头/结尾。
5. **sequence 内不写 **`#delay`：伤复用、emulation 下非法。定时交给 driver 的 BFM 或 virtual sequence 的同步机制。
6. `body()`** 里不做检查**（不 `$display` 比对结果）；检查在 scoreboard。

---

## 1. Sequence item

```systemverilog
class bus_seq_item extends uvm_sequence_item;
  `uvm_object_utils(bus_seq_item)

  // ---- 输入（rand）：由 sequence 决定 ----
  rand bit [31:0] addr;
  rand bit [31:0] wdata;
  rand bit        rnw;         // 1=read
  rand int unsigned delay;     // 空闲周期数（由 driver 解释，不是 #delay）

  // ---- 输出（非 rand）：由 driver 回填 ----
  bit [31:0] rdata;
  bit        err;
  bit        last;

  constraint c_addr { addr[1:0] == 2'b00; }        // 对齐：用位选，不用 %4
  constraint c_delay { delay inside {[0:3]}; }     // 用 inside，不用 dist

  function new(string name = "bus_seq_item"); super.new(name); endfunction

  virtual function void do_copy(uvm_object rhs);
    bus_seq_item r;
    if (!$cast(r, rhs)) `uvm_fatal("CAST", "do_copy type mismatch")
    super.do_copy(rhs);
    addr = r.addr; wdata = r.wdata; rnw = r.rnw; delay = r.delay;
    rdata = r.rdata; err = r.err; last = r.last;
  endfunction

  virtual function bit do_compare(uvm_object rhs, uvm_comparer comparer);
    bus_seq_item r;
    if (!$cast(r, rhs)) return 0;
    return ((addr == r.addr) && (wdata == r.wdata) && (rnw == r.rnw)
            && (rdata == r.rdata) && (err == r.err));
  endfunction

  virtual function string convert2string();
    return $sformatf("%s addr=%h wdata=%h rdata=%h err=%0b",
                     rnw ? "RD" : "WR", addr, wdata, rdata, err);
  endfunction
endclass
```

要点：

- **输入 **`rand`**、输出不 **`rand`：输出变量参与随机化只浪费资源，还会让 `randomize()` 语义混乱。
- `do_copy/do_compare/do_print/do_pack/do_unpack` **手写**，不要字段宏（宏展开几百行、还会误读配置库）。
- `do_compare` **不用** `uvm_comparer` 策略类，直接返回 0/1；需要细节就在里面 `uvm_info`。
- 事务间的"延迟"用**字段**（`delay`）表达，由 driver 翻译成时钟周期；不要在 sequence 里 `#`。
- `compare` 的语义不一定等于"全等"：例如 rdata 在写事务里是 don't-care，就在 `do_compare` 里条件跳过——这是设计决定，写注释。

---

## 2. 序列 API 骨架

```systemverilog
class bus_write_seq extends uvm_sequence #(bus_seq_item);
  `uvm_object_utils(bus_write_seq)
  rand int unsigned num = 8;
  bit [31:0] base = 32'h0100_0000;

  function new(string name = "bus_write_seq"); super.new(name); endfunction

  virtual task body();
    bus_seq_item req;
    repeat (num) begin
      req = bus_seq_item::type_id::create("req");   // 用 factory 建
      start_item(req);                              // 仲裁；阻塞到拿到 sequencer 授权
      if (!req.randomize() with { rnw == 0; addr inside {[base:base+32'h3C]}; })
        `uvm_fatal("RAND", "randomize failed")
      finish_item(req);                             // 送到 driver，等 item_done
    end
  endtask
  // 对应 vplan: AXI-WR-04 "连续 8 笔单拍写"
endclass
```

- `randomize()` 返回值**必须检查**：返回 0 说明约束冲突，报错退出，不要继续发默认值。
- 每个 sequence 类注释里标 [vplan](vplan.md)** 的 **`ID`** / spec 条款号**，否则覆盖率无法追溯，孤儿（有 sequence 无 case 认领）也无从发现。
- 需要响应时：`finish_item(req); get_response(rsp);`（双向 use model）。
- 需要覆写行为：`bus_write_seq::type_id::set_type_override(...)` 或 **继承 + 改 constraint**，不要改原类。

---

## 3. 四种 sequence-driver use model

选错模型 = 吞吐上不去 或 时序对不上。先判断协议属于哪一种。

### 3.1 单向无流水（Unidirectional Non-Pipelined）

数据只从 sequence → DUT，无响应回传。例：PCM/ADPCM 音频链路。

```systemverilog
// driver
task run_phase(uvm_phase phase);
  forever begin
    seq_item_port.get_next_item(req);
    m_bfm.drive(req);          // BFM 负责握手，sequence 看不到
    seq_item_port.item_done();
  end
endtask
```

### 3.2 双向无流水（Bidirectional Non-Pipelined）

一问一答，请求与响应**严格串行**。例：APB。

```systemverilog
// driver：先建好 rsp 句柄，驱动后回填，再 item_done
task run_phase(uvm_phase phase);
  bus_seq_item rsp;
  forever begin
    seq_item_port.get_next_item(req);
    rsp = bus_seq_item::type_id::create("rsp");
    rsp.set_id_info(req);                 // 关键：id/sequence_id 要对应
    m_bfm.drive(req, rsp);                // BFM 内部 clone + 填 rdata/err
    seq_item_port.item_done(rsp);         // 传 rsp → sequence 侧 get_response 拿到
  end
endtask
```

```systemverilog
// sequence
start_item(req);
void'(req.randomize() with { rnw == 1; });
finish_item(req);
get_response(rsp);                        // rsp 指向 driver 填好的对象
```

**关键细节**：`item_done(rsp)` 带参数时 sequence 才能 `get_response()`；`set_id_info()` 漏掉会出现"响应跑到别的 sequence 去了"。

### 3.3 流水（Pipelined）

请求与上一笔的响应重叠。例：AHB（地址相 + 数据相）。

driver 要**多线程 + 队列**：

```systemverilog
// driver 结构：一拍取 item，流水线推进，按 stage 回响应
task run_phase(uvm_phase phase);
  fork
    get_items();     // 只负责 get_next_item + item_done（尽早释放 sequencer）
    drive_stage0();  // 地址相
    drive_stage1();  // 数据相，完成后 put_response
  join
endtask
```

- **及时 **`item_done()`：早释放 sequencer，流水线才填得满。
- sequence 侧要有**独立的请求线程与响应线程**（`fork ... join_none`），否则流水线一深就退化。
- 别把流水协议写成 3.2 的串行版：功能能过，但带宽测不出来、corner 压不到——这是最常见的"假验证"。

### 3.4 乱序流水（Out-of-Order Pipelined）

响应顺序与请求无关（AXI/OCP/fabric）。需要 **id + 队列 + 重排**：

- driver 维护 `id → 待响应队列`；
- 响应可能晚于后续请求返回；
- scoreboard 侧必须**按 id 分组比较**，不能假设顺序（见 `analysis-coverage.md §4`）。

| use model | driver 线程 | sequence 结构 | 典型协议 |
| --- | --- | --- | --- |
| 单向 | 1 | 只发不收 | PCM、单向链路 |
| 双向无流水 | 1 | 发→收 | APB、简单 CSR 总线 |
| 流水 | 多（按 stage） | 请求/响应双线程 | AHB |
| 乱序流水 | 多 + id 队列 | 请求/响应双线程 + 标签 | AXI、OCP |

---

## 4. 仲裁、优先级、lock/grab

```systemverilog
// 仲裁算法（默认 FIFO；加权/随机按需）
m_sequencer.set_arbitration(UVM_SEQ_ARB_WEIGHTED);
```

| 机制 | 用法 | 风险 |
| --- | --- | --- |
| `set_arbitration()` | FIFO（默认）/ WEIGHTED / RANDOM | 改算法会改变复现性，必须固定 seed 记录 |
| `uvm_sequence_priority` / `start(..., priority=N)` | 高优先级先跑 | 高优先级 sequence 长时间占用会饿死低优先级 |
| `lock()` | 独占 sequencer：等当前仲裁结束后取得，期间其它 sequence 拿不到授权 | 忘记 unlock 直接死锁；嵌套 lock 计数要配对 |
| `grab()` | 立即取得授权，不等当前 item 完成 | 用于中断/紧急序列；滥用会产生不可复现的时序 |

纪律：

- lock/grab **必须** `try...finally` 式配对（SV 没有 finally，就保证每个退出路径都 unlock）；超时用 `uvm_top.set_timeout` 兜底。
- 需要"原子多拍"（如 burst 不被插入）用 `lock()`，不要靠 priority 猜。
- 优先级只用于 **延迟敏感** 的序列（中断、心跳），不用于"我想先跑"。

---

## 5. Slave / responder 序列

DUT 是 master、TB 要当 slave 时（如存储器模型、响应侧）：

```systemverilog
// sequence 侧：阻塞等请求，处理，回响应
forever begin
  seq_item_port.get(req);            // 或 get_next_item
  rsp = make_response(req);          // 依协议生成
  seq_item_port.put(rsp);
end
```

- slave 序列一般**常驻**（在 test 里 `fork ... join_none` 启动，随 phase 结束）。
- 不要用"slave 序列里再启动 driver"这种反结构；slave 是 sequencer 上的 sequence，不是组件。
- 存储器模型建议做成 `uvm_reg`** backdoor 或独立的 memory model + analysis port**，而不是硬编码在 slave sequence 里（可复用性差）。

---

## 6. 等待信号 / 中断 / 停止 / 分层

| 需求 | 做法 | 备注 |
| --- | --- | --- |
| 等 DUT 某个信号 | `wait_for_signal()` 形式的 task：`@(posedge vif.sig)` 或轮询采样 | 放在 virtual sequence 或 test 里；不要在 item 层做协议等待 |
| 中断 | 高优先级 sequence + `grab()`，或在 test 里 `fork` 出中断线程 | 中断序列必须可重入、可停止 |
| 停止 | `seq.kill()` / `sequencer.stop_sequences()` | 停止后要清 sequencer 队列，否则残留 item 会串到下一个 case |
| 分层 sequence | 父 sequence 内 `child.start(p_sequencer)` 串行 / `fork` 并行 | 父 sequence 负责顺序，不负责内容 |
| 多个 agent 协调 | **virtual sequence** + 各 sequencer 句柄 | 下 |

### virtual sequence（推荐写法）

```systemverilog
class sys_vseq extends uvm_sequence;
  `uvm_object_utils(sys_vseq)
  `uvm_declare_p_sequencer(sys_virtual_sequencer)   // 或直接用句柄

  bus_sequencer  bus_sqr;
  cfg_sequencer  cfg_sqr;

  virtual task body();
    if (bus_sqr == null || cfg_sqr == null)
      `uvm_fatal("NULLSQR", "virtual sequencer handle not assigned")   // 书明确建议这个 null 检查

    fork
      begin : cfg_first
        bus_cfg_seq s = bus_cfg_seq::type_id::create("s");
        s.start(cfg_sqr);
      end
      begin : traffic
        wait (cfg_done.triggered);       // 用 uvm_event 做同步点
        bus_traffic_seq t = bus_traffic_seq::type_id::create("t");
        t.start(bus_sqr);
      end
    join
  endtask
endclass
```

**Virtual sequencer 本身不推荐**：它只是个放句柄的容器，增加层次、增加 null 风险，而 UVM 1.2 起 sequence 可以直接持有 sequencer 句柄。新代码用 `uvm_sequence` + 句柄字段；已有环境保留 virtual sequencer 时，**必须**加 null 检查。

---

## 7. 覆写、参数化、复用

- 覆写 sequence：`my_seq::type_id::set_type_override(derived_seq::get_type())`，或 `seq = derived::type_id::create()` 后赋给基类句柄。
- 改 constraint：继承 + `constraint c_addr { ... }` 同名覆盖，**不要**用 `constraint_mode(0)` 关掉再补（状态条件写进 constraint 比关掉再补更高性能）。
- 参数化 item 的 agent 必须用 `uvm_component_param_utils` / `uvm_object_param_utils`。
- 复用同一个 sequence 跑不同协议参数：把参数放 `cfg`，sequence 从 `p_sequencer.cfg` 取，**不要**用 `define`。

---

## 8. 反模式

| 反模式 | 症状 | 替代 |
| --- | --- | --- |
| `uvm_do(req)` 一行流 | 随机失败/仲裁异常时无法定位 | 显式四步 |
| `default_sequence` | 仿真 0 时刻自动跑，objection 不受控 | test 里 `start()` |
| sequence 里 `#100` | 复用即坏、emulation 不合法 | item 的 `delay` 字段由 driver 解释 |
| sequence 里 `$display`/比对 | 检查散落在激励里 | scoreboard |
| `set_id_info` 缺失 | 响应错配 | `rsp.set_id_info(req)` |
| driver 里 `raise_objection` | 仿真变慢、相位卡住 | `phase_ready_to_end()` |
| 流水协议写成串行 | 带宽/ corner 覆盖不到 | §3.3 多线程 |
| 忘记 unlock | 仿真挂死 | 配对 + 超时 |
