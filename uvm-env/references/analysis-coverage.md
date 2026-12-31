# analysis-coverage

# Analysis、Scoreboard 与覆盖率（analysis-coverage）

覆盖主题：analysis port / analysis connections / predictor / scoreboard / metric analyzer / 后处理阶段 / 覆盖率。

---

## 1. Analysis 端口三件套

| 角色 | 类 | 谁用 |
| --- | --- | --- |
| `uvm_analysis_port #(T)` | 广播端（1→N） | monitor、predictor、coverage collector |
| `uvm_analysis_export #(T)` | 中继 | 组件把内部 imp 暴露出去 |
| `uvm_analysis_imp #(T, IMP)` | 终端（实现 `write()`） | scoreboard、coverage、subscriber |

```systemverilog
// monitor：只广播，不判断
uvm_analysis_port #(bus_seq_item) ap;
function void build_phase(uvm_phase phase);
  ap = new("ap", this);
endfunction
task observe();
  forever begin
    @(posedge vif.clk);
    if (vif.valid && vif.ready) begin
      bus_seq_item t = bus_seq_item::type_id::create("t");
      t.addr = vif.addr; t.rdata = vif.rdata; t.rnw = vif.rnw;
      ap.write(t);                      // 1→N 广播，不关心谁接
    end
  end
endtask
```

- `connect()` 在 `connect_phase`：`mon.ap.connect(sb.imp)`。可以在同一 `ap` 上挂多个 subscriber（scoreboard + coverage + logger）。
- **MCOW（Manual Copy On Write）**：句柄一旦跨过 TLM 1.0 端口，**不得再修改**。要改就 `clone()` 一份。SV 没有 `const`，这是唯一防线；违反会让多个 subscriber 互相污染（典型症状：coverage 统计到的值和 scoreboard 比到的值不一样）。
- analysis 连接是**零时间**的：`write()` 立即在 publisher 的进程上下文里执行。**不要在 **`write()`** 里做耗时操作**（长循环、`#delay`、`wait`），会拖慢 monitor 采样甚至丢事务。重活放 `run_phase` 里另起线程处理队列。

---

## 2. Predictor：期望值的来源

```systemverilog
class bus_predictor extends uvm_component;
  `uvm_component_utils(bus_predictor)
  uvm_analysis_imp #(bus_seq_item, bus_predictor) imp;
  uvm_analysis_port #(bus_seq_item) ap;      // 期望事务出口

  function void write(bus_seq_item t);
    bus_seq_item exp;
    $cast(exp, t.clone());                   // MCOW
    case (t.rnw)
      0: begin exp.rdata = 0; exp.err = 0; end                 // 写：无 rdata
      1: exp.rdata = mem.read(t.addr);          exp.err = 0;   // 读：查参考模型
    endcase
    ap.write(exp);
  endfunction
endclass
```

原则：

- 预测模型**独立于 RTL**：行为级直译 spec、或用 DPI 接 C/C++/Python 参考模型。**照抄 RTL 的 SV 模型不算**——它只能证明"两份代码一样错"。
- 预测模型可以当 **proxy DUT**：RTL 还没好时先拿它驱动环境开发，这是书明确推荐的并行开发手段。
- 预测与比较**拆两个组件**：predictor 只产期望值，comparator 只做比较。这样换模型/换比较策略互不影响。
- 简单场景可以合并（predictor 内直接比），但要在文件头注明"合并版，换模型需改动 comparator"。

---

## 3. Scoreboard：分离预测与比较

### 3.1 结构

```
monitor.ap ──► predictor ──► comparator.before_export（期望）
monitor.ap ─────────────────► comparator.after_export （实际）
                                    │
                                    ├─ mismatch → uvm_error（含 first divergence 上下文）
                                    └─ 统计 matches/mismatches → check_phase 判定
```

### 3.2 顺序比较器（in-order）

```systemverilog
class bus_comparator extends uvm_component;
  `uvm_component_utils(bus_comparator)
  uvm_analysis_imp_before #(bus_seq_item, bus_comparator) before_export;
  uvm_analysis_imp_after  #(bus_seq_item, bus_comparator) after_export;

  protected bus_seq_item m_before[$];       // 期望队列
  protected bus_seq_item m_after[$];        // 实际队列
  int unsigned m_matches, m_mismatches;

  function void build_phase(uvm_phase phase);
    before_export = new("before_export", this);
    after_export  = new("after_export",  this);
  endfunction

  function void write_before(bus_seq_item t); m_before.push_back(t); if (m_after.size())  proc(); endfunction
  function void write_after (bus_seq_item t); m_after.push_back(t);  if (m_before.size()) proc(); endfunction

  protected function void proc();
    bus_seq_item e = m_before.pop_front();
    bus_seq_item a = m_after.pop_front();
    if (!e.compare(a)) begin
      m_mismatches++;
      `uvm_error("SB_MISMATCH", $sformatf("expected %s got %s", e.convert2string(), a.convert2string()))
    end else m_matches++;
  endfunction

  function void check_phase(uvm_phase phase);
    if (m_before.size() || m_after.size())
      `uvm_error("SB_PENDING", $sformatf("unmatched: expected=%0d actual=%0d",
                                         m_before.size(), m_after.size()))
    if (m_matches == 0)
      `uvm_error("SB_EMPTY", "no transaction compared - check monitor connections")
  endfunction
endclass
```

### 3.3 乱序比较器（out-of-order）

- 按 **id/标签** 分桶：`protected bus_seq_item m_pending[bit[3:0]]`，或用 `uvm_queue` 的关联数组。
- 每个桶内再按序比较；桶超时未配对 → 报 `SB_TIMEOUT`。
- 不要"全表扫描找匹配"：复杂度 O(n²)，大流量下仿真直接塌。

### 3.4 比较纪律

- `compare()` 失败要报 **期望值、实际值、事务序号、发生时刻**，以及能在日志里定位的第一条差异（first divergence）——别让 500 条 mismatch 淹没第一条。
- `m_matches == 0` 必须报错：这是"连错了/没连/没采样"的典型症状，比 mismatch 更危险（看起来 0 error）。
- 有 pending 残留也要在 `check_phase` 报错——说明事务被吞了。
- scoreboard **只从 analysis port 拿数据**，禁止层次引用 DUT 内部信号（重构即失效，且把 DUT 实现细节泄露进检查器）。

---

## 4. Metric Analyzer

统计类组件（吞吐、延迟、队列深度分布），与 scoreboard **分离**：

```systemverilog
class bus_metric extends uvm_subscriber #(bus_seq_item);
  `uvm_component_utils(bus_metric)
  real  m_latency_sum; int unsigned m_n;
  function void write(bus_seq_item t);
    m_latency_sum += t.latency; m_n++;      // 只累计，不做判定
  endfunction
  function void report_phase(uvm_phase phase);
    `uvm_info("METRIC", $sformatf("avg latency = %0.2f (%0d txns)",
                                  m_n ? m_latency_sum/m_n : 0.0, m_n), UVM_LOW)
  endfunction
endclass
```

指标不参与 pass/fail，除非 [vplan](vplan.md) 明确规定了性能门限（那就写成断言或 check\_phase 判定，而不是"看一眼日志"）。

---

## 5. Post-run phases

| phase | 做什么 |
| --- | --- |
| `extract_phase` | 从各组件取统计量，汇总到测试报告对象 |
| `check_phase` | **唯一**的最终判定点：mismatch==0、无 pending、覆盖率达标、waiver 已评审 |
| `report_phase` | 打印哨兵（`end-of-test.md §4`），写 CSV/日志 |

- 判定结果**只由 **`check_phase`** 产生**，`report_phase` 只负责呈现——避免"报告里说通过但 error 计数是 3"。
- `check_phase` 之后不允许再有 `uvm_error`（UVM 会在 report 之后汇总，此时报错已不可挽回）。

---

## 6. 覆盖率

### 6.1 形态

```systemverilog
class bus_coverage extends uvm_subscriber #(bus_seq_item);
  `uvm_component_utils(bus_coverage)
  covergroup cg_bus;
    option.per_instance = 1;
    cp_rnw : coverpoint t.rnw { bins rd = {1}; bins wr = {0}; }
    cp_len : coverpoint t.len { bins b1 = {1}; bins b4 = {4}; bins b16 = {16}; }
    cp_addr: coverpoint t.addr[15:12] { bins low = {[0:3]}; bins hi = {[12:15]}; }
    x_rnw_len : cross cp_rnw, cp_len;
  endgroup

  bus_seq_item t;
  function new(string name, uvm_component parent);
    super.new(name, parent);
    cg_bus = new();                 // covergroup 必须在构造函数里 new（LRM 要求）
  endfunction

  function void write(bus_seq_item tr);
    t = tr;                         // 只赋句柄，不改内容
    cg_bus.sample();
  endfunction
endclass
```

### 6.2 纪律

- **covergroup 必须包在类里**（`uvm_subscriber` 或普通 `uvm_object`）。裸 covergroup 无法在运行时决定建不建、也无法被 factory 替换。
- **显式 **`sample()`，不要 `covergroup ... @(posedge clk)` + `iff(valid)`。后者每拍都采样（即使无效），既浪费又语义误导。
- **bins 要设计**，不要指望 auto bins：8 bit coverpoint 默认就是 256 bin，cross 直接 65536。用有意义的分段（zero / min\_zone / max / medium）把 bin 数压到几十，既快又好读。
- **cross 要裁剪**：`cross` 前先想清楚哪些组合无意义，用 `binsof() intersect` 排除。
- 每个 coverpoint 注释里写 **spec 条款号 / **[vplan](vplan.md)** 的 **`ID`。
- **覆盖率数字必须配 waiver 表**：未覆盖 bin 逐条写理由 + owner + date。没有 waiver 的 100% 与没有覆盖率报告一样不可采信。
- 覆盖率目标来自 [vplan](vplan.md)，不是"跑到 100%"——100% 的覆盖模型也可能是错的。

### 6.3 随机与覆盖的关系

- 每个 random sequence 必须**绑定**一组 coverpoint（它打算覆盖什么）。
- 跑完先看 **coverage gap**，再补 directed sequence 堵 corner；不要"随机跑一晚上"就宣称充分。
- 随机失败的 seed 必须记录并可回放（`+ntb_random_seed` 或工具等价机制），否则不可复现的失败等于没发现。
