# 01\_driver

# Driver —— 实现规范

## 0. 一句话定位

Driver 是**事务域和管脚域之间唯一的翻译层**：从 sequencer 拉一个 `sequence_item`，用虚拟接口把它变成管脚上的时序；需要响应时，把响应写回同一个 item（或 put 一个 rsp）。它是 agent 的一部分，不是独立组件。

## 1. 职责边界

| 必须做 | 绝不做 | 边界外（属于谁） |
| --- | --- | --- |
| 拉 item、驱动管脚、完成握手 | 决定"发什么"（属于 sequence） | 激励内容 → sequence |
| 把管脚响应写回 item | 判断"对不对"（属于 scoreboard） | 判决 → scoreboard / checker |
| 在 `run_phase` 启动 BFM 的 `run()` | `raise_objection` / `drop_objection` | 结束控制 → test |
| 从**自己的 cfg 对象**取 vif | 直接 `uvm_config_db::get` 取 vif | vif 分发 → test 取、agent 赋 |
| 被动模式下保持静默/三态 | 被建出来却仍在驱动 | active/passive 决策 → agent cfg |

## 2. 按阶段的实现步骤

| 阶段 | 做什么 |
| --- | --- |
| 声明 | `class xxx_driver extends uvm_driver #(req_item, rsp_item)`；响应类型默认等于请求类型 |
| `new` | 只有 `name`、`parent` 两个参数，函数体只调 `super.new()` |
| `build_phase` | 从 cfg 对象拿 vif 句柄（`m_cfg.drv_bfm`）；cfg 为 null 时先 `config_db::get` 自己的 cfg，取不到就 `uvm_fatal` |
| `connect_phase` | **不写**。连接由 agent 在 `connect_phase` 做：`m_driver.seq_item_port.connect(m_sequencer.seq_item_export)` |
| `run_phase` | `forever` 里 `get_next_item(req)` → 调 BFM（`m_bfm.drive(req)`）→ `item_done()` |
| 收尾 | 不写 `extract/check/report`；有统计需求放 scoreboard |

## 3. 代码骨架

```systemverilog
// driver proxy：只做"取 item / 交给 BFM / 回握手"三件事
class bus_driver extends uvm_driver #(bus_item);
  `uvm_component_utils(bus_driver)

  virtual bus_driver_bfm m_bfm;     // BFM 句柄，由 agent 在 connect 阶段赋值
  bus_agent_cfg          m_cfg;

  function new(string name = "bus_driver", uvm_component parent = null);
    super.new(name, parent);        // 不带其它参数
  endfunction

  function void build_phase(uvm_phase phase);
    if (m_cfg == null)
      if (!uvm_config_db #(bus_agent_cfg)::get(this, "", "bus_agent_cfg", m_cfg))
        `uvm_fatal("NOCFG", {"no bus_agent_cfg for ", get_full_name()})
    // 注意：vif 不从 config_db 取，等 agent 在 connect 阶段赋给 m_bfm
  endfunction

  task run_phase(uvm_phase phase);
    bus_item req;
    forever begin
      seq_item_port.get_next_item(req);   // 半握手：必须配一次 item_done()
      m_bfm.drive(req);                   // BFM 做完管脚时序，并把响应字段写回 req
      seq_item_port.item_done();          // 完成握手，不传参
    end
  endtask
endclass
```

```systemverilog
// BFM：不自启动，run() 由 proxy 在 run_phase 调用
interface bus_driver_bfm (input logic clk, input logic rst_n, bus_if bus);
  bus_driver proxy;

  task drive(bus_item req);
    @(posedge clk);
    bus.valid <= 1'b1;
    bus.addr  <= req.addr;
    bus.wdata <= req.wdata;
    do @(posedge clk); while (!bus.ready);
    bus.valid <= 1'b0;
    req.rdata  = bus.rdata;   // 响应写回同一个 item 句柄
    req.error  = bus.resp[1];
  endtask
endinterface
```

## 4. 两种 driver API 模型（选一个，别混）

| 模型 | driver 侧 | sequence 侧 | 评价 |
| --- | --- | --- | --- |
| 半握手（推荐） | `get_next_item(req)` … `item_done()` | `start_item(item)` … `finish_item(item)` | **首选**，driver 与 sequence 职责干净分离；响应通过同一 item 句柄回传 |
| 全握手 | `get(req)` … `put(rsp)` | `finish_item()` 后必须 `get_response(rsp)` | 可用但更复杂，且 sequence 作者必须记得处理响应 |

> 选型规则：单向协议（只发不收）用半握手即可，sequence 无需 `get_response`；需要乱序响应才考虑全握手 + 独立 `rsp` 通道——否则 sequence 无法把响应和请求对上。

## 5. 硬规则表

| 规则 | 违反后果 |
| --- | --- |
| driver 与 sequencer 是 1:1 连接，不能多 driver 挂一个 sequencer | 仲裁语义崩溃、item 丢/重 |
| 连接写在 agent 的 `connect_phase`，且只在 `active` 时连 | 被动 agent 连出空句柄 → 空指针崩溃 |
| vif 由 agent 从 cfg 赋给 driver proxy/BFM，driver 自己不去查配置空间 | 组件不可复用（换层次就失效），且每次事务多一次查表 |
| BFM 不得自启动，必须等 proxy 在 `run_phase` 触发 | 复位前就开始驱动，RTL 未就绪即被灌数据 |
| 被动模式：driver 不实例化，或所有输出保持 `'z` | 两个 driver 同时驱动同一组管脚 |
| driver 里不 raise/drop objection | 结束条件被激励细节绑架，测试提前结束或永挂 |
| driver 里不 `randomize`、不改 item 的请求字段语义 | 随机化应在 sequence 发生；driver 改了会让 sequence 看到的数据与发出的不一致 |
| 不用 `uvm_do` 系列宏；不用 `p_sequencer` 访问配置 | 宏展开不可调试；`p_sequencer` 在 driver 里无意义 |
| 只从 cfg 取参数（延时、错误注入开关等），不写死字面量 | 换模式要改代码重编译 |

## 6. 典型错误 → 正确做法

| 症状 | 根因 | 正确做法 |
| --- | --- | --- |
| 仿真卡死在第一个事务 | driver 连续两次 `get_next_item` 没有 `item_done`，或 sequence `finish_item` 后 driver 没回 | 严格成对；`item_done()` 不带参数 |
| driver 里 `#10` 调时序 | 用绝对延时替代时钟同步 | BFM 内用 `@(posedge clk)` / `do…while(!ready)` 同步 |
| 换了 test 就 "no cfg found" | 用 `"*"` 或写死路径 set | `set(this, "m_agent*", ...)`，`get(this, "", ...)` 并检查返回值 |
| 被动 agent 仍在驱动 | 只关了 sequencer，没关 driver BFM | 按 `cfg.active` 决定是否 create driver，或在 BFM 输出 `'z` |
| driver 报 "transaction mismatch" | driver 里做了检查 | 检查移到 scoreboard |

## 7. 上下游契约

| 对端 | 契约内容 |
| --- | --- |
| sequence | 每个 item 恰好一次 `item_done`；`item_done` 前不改 item 的**请求**字段；响应字段在 `item_done` 前写完 |
| sequencer | 只通过 `seq_item_port` 交互；仲裁由 sequencer 负责，driver 不关心哪个 sequence 拿到授权 |
| agent | 由 agent 建、由 agent 连、由 agent 赋 vif；driver 不感知 agent 之外的结构 |
| DUT | 只经 BFM 接口；BFM 内部才允许碰管脚 |

## 8. 签核清单

- [ ] 类在 agent 的 package 里，单独 `.svh` 文件，无 `import`/`include`
- [ ] 构造函数只有 `name`/`parent`，且无 `uvm_field_*`
- [ ] `build_phase` 里 cfg 取不到会 `uvm_fatal`，vif 来自 cfg 而非 config\_db
- [ ] `connect_phase` 为空（连接在 agent）
- [ ] `run_phase` 为 `forever get_next_item → BFM → item_done`
- [ ] 无 objection、无 `uvm_error` 判决、无 `randomize`、无 `#delay`
- [ ] 被动模式下不实例化或输出高阻
- [ ] `uvm_review.py` 对该文件 0 error
