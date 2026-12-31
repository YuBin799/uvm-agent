# 08\_coverage

# Coverage —— 实现规范

## 0. 一句话定位

Coverage 是**独立的事务订阅者**：它从 monitor 的 analysis port 收事务，在自己的 `write()` 里 `sample()` 一个 covergroup。它不产生激励、不做判决、不改变 DUT —— 只记录"验证到了什么"。

## 1. 三件东西要分开看

| 概念 | 是什么 | 放在哪 |
| --- | --- | --- |
| 采样点 | 事务级事件（一次完整读/写/传输），来自 monitor | monitor 的 `ap` |
| 收集器 | 一个 `uvm_subscriber #(T)` 或带 imp 的组件 | agent 内（单接口）或 env 内（跨接口） |
| 覆盖率模型 | covergroup（必须包在 class 里） | 收集器内部，构造函数里 `new()` |

> 分工：monitor 只发布事务，覆盖率由**另一个组件**订阅。不要为了省一个组件，在 monitor 里内联 `sample()`。

## 2. 放置策略

| 覆盖率类型 | 放哪 | 理由 |
| --- | --- | --- |
| 单接口协议覆盖率（读写比例、burst 长度、地址区间） | agent 内，由 `has_functional_coverage` 开关控制 | 随 agent 复用；块级/集成级都能用 |
| 跨接口 / 端到端（cross） | env 内，订阅多个 agent 的 `ap` | 只有 env 看得多个接口 |
| 寄存器访问覆盖率（读/写、地址、字段值） | RAL 模型内部（`uvm_reg`/`uvm_reg_block` 自带的机制） | 与寄存器模型同生命周期，可自动采样 |
| 时序/性能指标（延迟、带宽） | metric analyzer（`uvm_subscriber` 或 imp + `extract/check/report`） | 需要在后处理阶段汇总 |

## 3. 按阶段的实现步骤（单流：`uvm_subscriber`）

| 阶段 | 做什么 |
| --- | --- |
| 声明 | `class bus_coverage extends uvm_subscriber #(bus_item);` |
| `new` | covergroup 必须在这里 `new()`（SV LRM 要求） |
| `build_phase` | 通常为空（`analysis_export` 由基类提供）；若 bins 需要 cfg 参数，在这里取 cfg |
| `connect_phase` | 不由自己连；由 agent/env 把 `monitor.ap → this.analysis_export` |
| `write()` | 先判"这个事务该不该采"（如只采写、只采某地址区间），再 `cg.sample()` |
| `report_phase` | 输出命中率、`$get_coverage()`，便于回归汇总 |

## 4. 代码骨架

```systemverilog
class bus_coverage extends uvm_subscriber #(bus_item);
  `uvm_component_utils(bus_coverage)

  bus_agent_cfg m_cfg;
  bus_item      m_item;          // 采样时的"当前事务"（covergroup 只能看成员）

  covergroup cg_bus;
    option.per_instance = 1;     // 每实例独立统计
    option.name         = "cg_bus";

    cp_rnw  : coverpoint m_item.rnw;                    // coverpoint 必须打 label
    cp_addr : coverpoint m_item.addr[15:0] {
      bins low  = {[16'h0000 : 16'h0FFF]};
      bins mid  = {[16'h1000 : 16'h7FFF]};
      bins high = {[16'h8000 : 16'hFFFF]};
    }
    cp_len  : coverpoint m_item.len { bins b[] = {[0:15]}; }

    cx_rnw_addr : cross cp_rnw, cp_addr;                // cross 必须打 label
  endgroup

  function new(string name = "bus_coverage", uvm_component parent = null);
    super.new(name, parent);
    cg_bus = new();                                     // 只能在构造函数里 new
  endfunction

  function void build_phase(uvm_phase phase);
    if (!uvm_config_db #(bus_agent_cfg)::get(this, "", "bus_agent_cfg", m_cfg))
      `uvm_fatal("NOCFG", {"bus_agent_cfg missing for ", get_full_name()})
  endfunction

  // 唯一的分析入口：采样，不判决
  function void write(bus_item t);
    if (t.error) return;              // 错误事务单独统计，不污染正常覆盖率
    m_item = t;
    cg_bus.sample();                  // 只允许显式 sample()
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COV", $sformatf("bus coverage = %0.2f%%", cg_bus.get_coverage()), UVM_LOW)
  endfunction
endclass
```

> `uvm_subscriber` 已经把 `analysis_export` 和一个纯虚 `write()` 准备好了——继承它只需实现 `write()`，不要再自己声明 imp。

## 5. 多事务流：用 imp\_decl，不要用 FIFO

| 方案 | 写法 | 评价 |
| --- | --- | --- |
| `uvm_analysis_imp_decl(_BEFORE)` / `(_AFTER)` + `write_BEFORE()/write_AFTER()` | 直接在组件里实现多个 write | **推荐**：性能更好、内存更省 |
| 每条流一个 `uvm_tlm_analysis_fifo` + `run()` 里取 | 额外连接与线程 | 传统方案，多一次握手与存储 |

```systemverilog
`uvm_analysis_imp_decl(_REQ)
`uvm_analysis_imp_decl(_RSP)

class xact_coverage extends uvm_component;
  `uvm_component_utils(xact_coverage)

  uvm_analysis_imp_REQ #(bus_item, xact_coverage) req_export;
  uvm_analysis_imp_RSP #(bus_item, xact_coverage) rsp_export;

  bus_item m_req;
  covergroup cg_lat;
    cp_lat : coverpoint m_req.latency { bins b[] = {[0:255]}; }
  endgroup

  function new(string name = "xact_coverage", uvm_component parent = null);
    super.new(name, parent);
    req_export = new("req_export", this);      // imp 也要在 build/new 阶段建
    rsp_export = new("rsp_export", this);
    cg_lat = new();
  endfunction

  function void write_REQ(bus_item t);  m_req = t;  endfunction  // 非阻塞
  function void write_RSP(bus_item t);
    m_req.latency = t.ts - m_req.ts;     // 配对逻辑放这里（write 不能阻塞）
    cg_lat.sample();
  endfunction
endclass
```

> 约束：`write()` 必须是**非阻塞**函数。需要跨流同步时，把事务存进队列/关联数组，在 `run()` 里另起线程做配对。

## 6. 运行时开关与配置驱动

| 需求 | 做法 |
| --- | --- |
| 某 test 不要覆盖率 | `cfg.has_functional_coverage = 0`，agent 不创建收集器 |
| 只统计某地址窗口 | bins 的边界来自 `cfg` 变量，不写字面量 |
| 覆盖率模型运行时可裁剪（RAL） | `uvm_reg::include_coverage(UVM_CVR_*)` 在 test 里设，模型内 `build_coverage()/has_coverage()/set_coverage()` 决定建不建、采不采 |
| 覆盖率 wrapper 可变 | 把 covergroup 包在 class 里，就能"运行时决定是否构造这个 wrapper" |

```systemverilog
// RAL 覆盖率：test 侧总开关
uvm_reg::include_coverage("*", UVM_CVR_ALL);
// 或按类别：
// UVM_NO_COVERAGE / UVM_CVR_REG_BITS / UVM_CVR_ADDR_MAP / UVM_CVR_FIELD_VALS / UVM_CVR_ALL
```

## 7. 硬规则表

| 规则 | 违反后果 |
| --- | --- |
| covergroup 必须包在 class 里 | 无法扩展、无法运行时开关、无法按实例统计 |
| covergroup 只允许用 `sample()` 采样 | 用 `@(posedge clk)` 自动采样 → 采到半截事务，覆盖率虚高 |
| covergroup 的 `new()` 只能在构造函数 | 编译/仿真行为未定义，或采样前 `cg` 为 null |
| 每个 coverpoint、每个 cross 都要打 label | 回归报告里全是自动名，无法定位缺口 |
| 采样点在"事务级"，不在原始信号级 | 同一事务采多次或采到中间态，覆盖率不可信 |
| monitor 里不内联 `sample()` | 覆盖率与协议解析耦合，无法按 test 开关 |
| 覆盖率不做判决（不用覆盖率判 PASS/FAIL 的唯一） | 通过标准被数据量代替，功能错误被"采到了"掩盖 |
| 多流用 `uvm_analysis_imp_decl`，不用 per-stream FIFO | 性能与内存开销（前者少一个端口、少一份队列开销） |
| `write()` 必须非阻塞 | 阻塞会拖住 monitor 的采样循环，改变 DUT 时序 |
| bins 边界来自 cfg 变量 | 地址空间变化要改代码重编译 |

## 8. 典型错误 → 正确做法

| 症状 | 根因 | 正确做法 |
| --- | --- | --- |
| 覆盖率一上来就 100% | `@(posedge clk)` 自动采样 + 无事务语义 | 改成 `write()` 里 `sample()`，加"有效事务"判据 |
| 覆盖率始终 0 | 收集器建了但没连 `analysis_export`；或 `write()` 名不匹配 | 检查 agent/env 的 `connect`，多流必须实现 `write_SUFFIX` |
| 两个 agent 的覆盖率混在一起 | 两个 agent 的事务连到了同一个收集器实例，或统计被合并（`per_instance=0`） | 每个 agent 连自己的收集器实例，并在 covergroup 内 `option.per_instance = 1` |
| 回归无法比较覆盖缺口 | coverpoint 无 label | 全部打 label |
| 覆盖率涨了但 bug 没抓到 | 把覆盖率当成检查 | 覆盖率只度量"打到过"，检查仍靠 scoreboard |
| 覆盖率开关已关，仿真仍然变慢 | 收集器仍被创建、仍在 `sample()` | 用 cfg bit 控制 `create`，而不是只控制 `sample` |

## 9. 上下游契约

| 对端 | 契约内容 |
| --- | --- |
| monitor | 只提供事务；collector 不反向影响 monitor |
| agent / env | 负责连接 `analysis_export`；collector 不自己找上游 |
| test | 通过 cfg 决定是否建收集器；覆盖率目标由 test 的验收标准引用 |
| 回归 | `report_phase` 输出可被解析的覆盖率数字；文件名带 test 名 |

## 10. 签核清单

- [ ] covergroup 包在 class 内，`new()` 在构造函数，`option.per_instance = 1`
- [ ] 所有 coverpoint / cross 有 label
- [ ] 采样只在 `write()`/`write_SUFFIX()` 里显式 `sample()`
- [ ] 采样前有"有效事务"判据（复位、错误、非目标地址不采）
- [ ] 多流用 `uvm_analysis_imp_decl`，`write_*` 均为非阻塞
- [ ] 收集器的创建受 cfg bit 控制
- [ ] `report_phase` 打印 `get_coverage()`；覆盖率不参与 PASS/FAIL 判决
- [ ] `uvm_review.py` 0 error
