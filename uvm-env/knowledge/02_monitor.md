# 02\_monitor

# Monitor —— 实现规范

## 0. 一句话定位

Monitor 是**只读的协议观察者**：在管脚信号流里识别协议模式，把它还原成一个事务对象，然后通过 analysis port 广播出去。它观察，不改变；它发布，不判决。

## 1. 职责边界

| 必须做 | 绝不做 | 边界外 |
| --- | --- | --- |
| 只读采样 DUT 管脚，识别协议事件 | 驱动任何信号（连 `force/release` 都不行） | 驱动 → driver |
| 每个识别出的事务构造**独立**的事务对象 | 复用同一个对象却不 clone 就 `write()` | 存储/比对 → scoreboard |
| 通过 `analysis port` 广播事务 | 在 monitor 内做 PASS/FAIL 判决 | 判决 → scoreboard |
| 被动模式下照常工作 | 依赖 `active` 才启动 | active/passive → agent cfg |
| 采样动作对齐 UVM phasing（等 proxy 启动） | BFM 在 `time 0` 自启动 | 启动控制 → proxy 的 `run_phase` |
| 在 BFM 里做协议状态机 | 在 proxy 里直接碰管脚 | 管脚访问 → BFM |

## 2. 按阶段的实现步骤

| 阶段 | 做什么 |
| --- | --- |
| 声明 | `extends uvm_monitor`；一个 `uvm_analysis_port #(txn_type)`；一个 vif 句柄 |
| `new` | 仅 `name`/`parent` |
| `build_phase` | `ap = new("ap", this)`；从 cfg 取 vif；`m_bfm.proxy = this`（BFM 回调 proxy 的 `notify_transaction`） |
| `connect_phase` | 通常为空：ap 的下游由 agent/env 连（agent 直接把自己的 ap 指向 monitor 的 ap） |
| `run_phase` | 只做一件事：`m_bfm.run()` |
| BFM `run()` | `forever @(posedge clk)` 识别协议 → 组事务 → `proxy.notify_transaction(txn)` |

## 3. 代码骨架

```systemverilog
class bus_monitor extends uvm_monitor;
  `uvm_component_utils(bus_monitor)

  uvm_analysis_port #(bus_item) ap;     // 一个 monitor 一个 ap，命名用 _ap 后缀
  virtual bus_monitor_bfm       m_bfm;
  bus_agent_cfg                 m_cfg;

  function new(string name = "bus_monitor", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    ap = new("ap", this);
    if (!uvm_config_db #(bus_agent_cfg)::get(this, "", "bus_agent_cfg", m_cfg))
      `uvm_fatal("NOCFG", {"no bus_agent_cfg for ", get_full_name()})
    m_bfm = m_cfg.mon_bfm;              // vif 从 cfg 拿
    m_bfm.proxy = this;                 // 回调入口
  endfunction

  task run_phase(uvm_phase phase);
    m_bfm.run();                        // 不在 time 0 采样，等 phase 到这里
  endtask

  // 只被 BFM 调用：发布事务，不做任何判断
  function void notify_transaction(bus_item t);
    ap.write(t);
  endfunction
endclass
```

```systemverilog
interface bus_monitor_bfm (input logic clk, input logic rst_n, bus_if bus);
  bus_monitor proxy;

  task run();
    bus_item txn;
    forever @(posedge clk) begin
      if (bus.valid && bus.ready) begin
        txn = bus_item::type_id::create("txn");   // 每次循环新建：写出去的句柄必须指向独立对象
        txn.addr  = bus.addr;
        txn.wdata = bus.wdata;
        txn.rnw   = bus.rnw;
        txn.rdata = bus.rdata;
        txn.ts    = $realtime;                     // analysis 便利字段
        proxy.notify_transaction(txn);
      end
    end
  endtask
endinterface
```

> Copy-on-Write 两条合法路径：① 在循环内 `create` 新对象；② 循环外复用同一对象，但 `write()` 前 `clone()`，广播 clone 的句柄。**第三种（复用且不 clone）是错的**——所有订阅者最终看到的是最后一次的采样值。

## 4. 硬规则表

| 规则 | 违反后果 |
| --- | --- |
| monitor 对管脚只读，不得有任何赋值/force | 观察改变了被测行为，覆盖率与检查全部失真 |
| 一个 monitor 一个 analysis port | 下游要连多个源，连接关系不可读 |
| `write()` 出去的对象必须与下一次采样无关（新建或 clone） | scoreboard 收到 N 个相同事务，比较永远"通过" |
| 协议识别放 BFM 的 `run()`，proxy 只做发布 | 混在一起后 BFM 无法单独复用 |
| BFM 不自启动，由 proxy 在 `run_phase` 调 `run()` | 复位前采样，收到 X 或半截事务 |
| 被动模式照常实例化 monitor（只有 driver 可省） | 集成级 TB 丢掉全部观测能力 |
| monitor 不出 `uvm_error` 判 DUT 错 | 检查逻辑散落，无法做无序/多流比对 |
| monitor 不内联采样 covergroup | 采样点与协议解析耦合，无法按 test 开关覆盖率 |

## 5. 典型错误 → 正确做法

| 症状 | 根因 | 正确做法 |
| --- | --- | --- |
| scoreboard 报告"expected 1 got 1"但数据全同 | 复用对象未 clone（COW 违规） | 循环内 create，或 write 前 clone |
| 覆盖率总在复位阶段就涨 | BFM 自启动 | BFM 由 proxy 在 `run_phase` 启动 |
| 集成级 TB 没有事务 | monitor 也按 active 条件建了 | 只让 driver/sequencer 受 active 控制 |
| 事务时序戳全一样 | `$realtime` 在 `write()` 之后才取，或对象复用 | 在事务构造时取时间戳，构造即独立对象 |
| monitor 里出现 `if (data !== exp) uvm_error` | 检查写错地方 | 删掉，交给 scoreboard |

## 6. 上下游契约

| 对端 | 契约内容 |
| --- | --- |
| agent | monitor 恒被实例化；agent 的 `ap` 直接指向 `monitor.ap`，不再 new 一个 |
| coverage collector | 由 agent 在 `connect_phase` 把 `monitor.ap` 连到 `fcov.analysis_export` |
| scoreboard / predictor | 由 env 连接；monitor 不关心订阅者数量 |
| BFM | proxy 提供 `notify_transaction()` 作为唯一回调；BFM 不 `new` 组件、不碰 UVM 类层次 |

## 7. 签核清单

- [ ] 类在 agent package 内、单独文件
- [ ] 有且仅有一个 `uvm_analysis_port`，句柄名带 `_ap`
- [ ] `build_phase` 只做三件事：建 ap、取 cfg/vif、`m_bfm.proxy = this`
- [ ] `run_phase` 只有 `m_bfm.run()`
- [ ] BFM 里对管脚无任何赋值；`forever @(posedge clk)` + 协议条件
- [ ] 每次 `write()` 的事务对象与后续采样无别名关系
- [ ] 全文件无 `uvm_error`、无 covergroup、无 `#delay`
- [ ] `uvm_review.py` 0 error
