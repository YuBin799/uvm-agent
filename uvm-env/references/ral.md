# ral

# 寄存器抽象层（ral）

覆盖主题：寄存器模型结构、复杂地址映射、寄存器描述、adapter、集成与寄存器覆盖率。

---

## 1. 结构

```
uvm_reg_block (top)          ← 一个 DUT 或子系统
 ├─ uvm_reg_block (sub)      ← 子块（层次化时）
 │   ├─ uvm_reg_map          ← 总线视角：地址 + adapter + sequencer
 │   │    └─ uvm_reg         ← 寄存器
 │   │         └─ uvm_reg_field  ← 字段（RO/RW/W1C…，复位值）
```

- **block**：层次容器；一个 block 可以有多个 map（如 APB 侧 + AXI 侧看到同一组寄存器，不同地址）。
- **map**：`add_reg()` / `add_submap()` 建立地址视图；**adapter 与 sequencer 绑定在 map 上**。
- **reg/field**：`configure()` 的参数决定访问属性与复位值，**必须与 spec 逐位一致**——这是交付物"软件寄存器手册"的来源，不一致是业界代价最高的经典事故之一。

```systemverilog
class bus_reg_block extends uvm_reg_block;
  `uvm_object_utils(bus_reg_block)
  rand uvm_reg      ctrl;
  rand uvm_reg      status;
  rand uvm_reg_field ctrl_en;
  rand uvm_reg_field status_busy;

  function new(string name = "bus_reg_block"); super.new(name, UVM_NO_COVERAGE); endfunction

  virtual function void build();
    default_map = create_map("default_map", 'h0, 4, UVM_LITTLE_ENDIAN);   // base, n_bytes, endian

    ctrl = uvm_reg::type_id::create("ctrl");
    ctrl.configure(this, 32, 0, "RW", 0, 32'h0, 1, 1, 0);
    ctrl_en = uvm_reg_field::type_id::create("ctrl_en");
    ctrl_en.configure(ctrl, 1, 0, "RW", 0, 1'b0, 1, 1, 1);   // 1 bit @ bit0, 可复位, 有复位值

    status = uvm_reg::type_id::create("status");
    status.configure(this, 32, 4, "RO", 0, 32'h0, 1, 1, 0);
    status_busy = uvm_reg_field::type_id::create("status_busy");
    status_busy.configure(status, 1, 0, "RO", 0, 1'b0, 1, 1, 1);

    default_map.add_reg(ctrl,   'h0, "RW");
    default_map.add_reg(status, 'h4, "RO");
    lock_model();                       // 建完必须锁，之后才能 set_sequencer / 随机化
  endfunction
endclass
```

字段属性速查（`configure` 的 `access`）：`RW` / `RO` / `WO` / `W1C` / `W1S` / `RC` / `RS` / `WRC` / `WRS`…（W1C=写 1 清零、RC=读清零）。**属性写错的后果**是镜像与 RTL 慢慢漂移，最后只能靠 backdoor 对比才发现。

---

## 2. Adapter

```systemverilog
class reg2bus_adapter extends uvm_reg_adapter;
  `uvm_object_utils(reg2bus_adapter)

  function new(string name = "reg2bus_adapter"); super.new(name); supports_byte_enable = 0; endfunction

  virtual function uvm_sequence_item reg2bus(const ref uvm_reg_bus_op rw);
    bus_seq_item t = bus_seq_item::type_id::create("t");
    t.rnw   = (rw.kind == UVM_READ);
    t.addr  = rw.addr;
    t.wdata = rw.data;
    return t;
  endfunction

  virtual function void bus2reg(uvm_sequence_item bus_item, ref uvm_reg_bus_op rw);
    bus_seq_item t;
    if (!$cast(t, bus_item)) begin
      `uvm_fatal("ADAPTER", "bus2reg: unexpected item type")
      return;
    end
    rw.kind = t.rnw ? UVM_READ : UVM_WRITE;
    rw.addr = t.addr;
    rw.data = t.rnw ? t.rdata : t.wdata;
    rw.status = t.err ? UVM_NOT_OK : UVM_IS_OK;
  endfunction
endclass
```

纪律：

- adapter **只依赖 seq\_****item 的字段**，不依赖具体 VIP 的 API——否则换 VIP 就要重写 RAL。
- `reg2bus` 里做**协议字段映射**（地址/数据/读写方向/字节使能），不做地址重定位（map 已经处理）。
- `bus2reg` 必须正确设置 `status`：`err` 没映射成 `UVM_NOT_OK`，RAL 会认为写成功了，镜像从此错到底。
- 时序/握手细节留在 BFM/driver，adapter 保持纯转换。

---

## 3. 集成（标准四步）

```systemverilog
class bus_env extends uvm_env;
  `uvm_component_utils(bus_env)

  bus_agent        m_agent;
  bus_reg_block    m_rm;
  reg2bus_adapter  m_adapter;
  uvm_reg_predictor #(bus_seq_item) m_predictor;

  function void build_phase(uvm_phase phase);
    m_agent = bus_agent::type_id::create("m_agent", this);
    if (!uvm_config_db#(bus_reg_block)::get(this, "", "rm", m_rm))
      `uvm_fatal("NORAL", "register model not set")
    m_adapter   = reg2bus_adapter::type_id::create("m_adapter");
    m_predictor = uvm_reg_predictor#(bus_seq_item)::type_id::create("m_predictor", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    // (1) 序列侧分层：register sequence → sequencer，经 adapter 转 bus item
    if (m_rm.get_parent() == null)                       // 只在顶层 env 做
      m_rm.default_map.set_sequencer(m_agent.m_sequencer, m_adapter);

    // (2) 分析侧：monitor 的观测 → predictor → 更新镜像（explicit prediction）
    m_predictor.map     = m_rm.default_map;
    m_predictor.adapter = m_adapter;
    m_agent.m_monitor.ap.connect(m_predictor.bus_in);
  endfunction
endclass
```

### explicit vs implicit prediction

| 模式 | 谁更新镜像 | 需要 predictor | 适用 |
| --- | --- | --- | --- |
| **implicit**（默认） | RAL 自己发起的读写完成后自动更新 | 否 | 只由 RAL 访问寄存器 |
| **explicit** | 由 `uvm_reg_predictor` 从总线观测更新 | 是 | 有**其它 master / 其它 sequence 直接访问总线**、或要覆盖 DUT 内部自修改的寄存器 |

- 只要有第二个访问者（另一个 agent、DUT 自更新、backdoor 之外的路径），**必须**上 explicit prediction，否则镜像只反映 RAL 自己干的事。
- `uvm_reg_predictor` 是现成组件，**不需要派生**；只需 map + adapter + `bus_in` 连接。
- `set_sequencer()` **每个 map 只做一次**，且在顶层 env；block env 里做会导致上层集成时 sequencer 被覆盖。

---

## 4. Backdoor

```systemverilog
// 建 model 时给 HDL 路径
ctrl.add_hdl_path_slice("u_dut.u_regs.ctrl_q", -1, 32);

// 或整块
add_hdl_path("u_dut.u_regs");

// 使用
m_rm.ctrl.write(bl, 32'h1, UVM_BACKDOOR);   // deposit，不走总线、不耗时
void'(m_rm.ctrl.mirror(status, UVM_CHECK, UVM_BACKDOOR));  // 期望值对比
```

用途：**初始化**（省掉几百拍的总线写）、**最终一致性核对**（跑完对比 RTL 与镜像）、**skip 掉不可访问的地址**。

纪律：

- backdoor 读到的值**不能当功能证据**（绕过协议），只能当"状态一致性"证据；`[sim]` 结论仍要靠 frontdoor 路径。
- HDL 路径写错时 `UVM_BACKDOOR` 会报 `UVM_FATAL` 或静默失败（取决于实现）——**必须**在 smoke test 里先做一次 backdoor 读写验证路径正确。
- 加速（emulation）下 backdoor 行为不同，别把关键检查建在 backdoor 上。

---

## 5. 内建序列

| 序列 | 作用 | 用法 |
| --- | --- | --- |
| `uvm_reg_hw_reset_seq` | 复位值检查（所有寄存器 == spec 复位值） | `csr_seq.model = m_rm; csr_seq.start(null);` |
| `uvm_reg_bit_bash_seq` | 逐位写 1/0 检查 RW 位可写、RO 位不可写 | 同上，耗时较长，放 nightly |
| `uvm_reg_access_seq` | frontdoor 与 backdoor 一致性 | 需要 HDL 路径 |
| `uvm_reg_mem_walk_seq` | 存储器 walking 1/0 | memory 类 |
| `uvm_reg_mem_shared_access_seq` | 多 map 共享存储器访问 | 多端口存储器 |

这些序列直接用，**不要**自己重写"复位值检查"——库的实现已经处理了 RO/WO/W1C 等特殊属性。

---

## 6. "Quirky" 寄存器

| 类型 | 处理 |
| --- | --- |
| 读清 / 写清（RC/W1C） | 用正确 `access` 属性；`mirror()` 期望值要考虑副作用 |
| 只读但硬件会改（状态/计数器） | 不参与 bit\_bash；覆盖率单独建模；比较用 backdoor 快照 |
| 影子寄存器（写 A 生效到 B） | 自定义 `uvm_reg` 的 `do_write/do_predict`，或写专门的 sequence |
| 间接寻址（index + data） | 自定义 `uvm_reg_block` 的访问方法，或写 API sequence 封装；**不要**用地址乘法硬凑 |
| 保留位读到非 0 | `uvm_reg_field` 里标 reserved，`do_compare` 时 mask 掉 |

原则：**先建模再验证**。为了"让 mirror 对上"而改 access 属性是自欺——改的是模型，不是 DUT。

---

## 7. 寄存器级检查与覆盖

- **寄存器级 scoreboard**：把每次 RAL 访问的期望值与 monitor 观测值配对，语义上等价于一个专用 comparator；可用 `uvm_reg_predictor` + 自定义 subscriber 实现。
- **寄存器覆盖率**：`uvm_reg::include_coverage("*", UVM_CVR_ALL)`，得到 address/access/field-value 三类 covergroup；再补业务语义 coverpoint（如"先配 A 再配 B 的顺序"）。
- RAL 覆盖率只证明"访问到了"，不证明"DUT 行为对"——行为仍靠 frontdoor 读回值 + scoreboard。

---

## 8. 生成 RAL

- 从 **IP-XACT / CSV / SystemRDL** 生成（工具：ralgen 等），**不要手抄 Excel**。
- 生成物纳入版本管理；spec 变更 → 重新生成 → diff 审查（diff 就是评审材料）。
- 生成脚本与 spec 源文件放同一目录，附 `README` 说明生成命令与工具版本。

---

## 9. 常见事故

| 症状 | 根因 | 修法 |
| --- | --- | --- |
| `mirror` 一直 mismatch，但总线波形正常 | access 属性或复位值写错 | 逐位核对 spec；先用 `hw_reset_seq` 卡住复位值 |
| 读回来的数据对，写不进去 | adapter `bus2reg` 没映射 `err` / 方向 | 检查 `status`、`kind` |
| 换 env 后 RAL 不工作 | block env 里做了 `set_sequencer`，被上层覆盖 | 只在顶层 env 做 |
| 多 master 场景镜像滞后 | 用了 implicit prediction | 上 `uvm_reg_predictor` |
| bit\_bash 大量失败但功能正常 | RO/W1C 属性未建模 | 修属性，不要加 waiver |
