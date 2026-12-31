# architecture

# 测试平台架构（architecture）

覆盖主题：testbench 架构、双顶层、DUT-testbench 连接、加速约束。

架构决定了后面所有代码能不能复用、能不能上加速。**先定架构再写类**，不要边写边改层次。

---

## 1. 双顶层（Dual Top）：默认选择

```
        HDL top module                         HVL / TB top module
 ┌──────────────────────────────┐      ┌──────────────────────────────┐
 │ 时钟/复位 产生                │      │ initial run_test("xxx_test") │
 │ DUT 实例                     │      │  └─ uvm_test (build/connect) │
 │ 接口实例 (if / BFM)           │      │       └─ env → agent …       │
 │ initial: config_db::set(     │◄────►│  从 config_db 取虚接口/BFM    │
 │   null,"uvm_test_top",…)     │ 仅经  │                              │
 └──────────────────────────────┘ config_db └──────────────────────────┘
        可 map 到 emulator                    永远跑在 simulator 上
```

为什么默认这么切：

- **平台可移植性**：HDL top 是纯信号级、可综合/可映射，emulation 直接搬走；HVL top 是纯 OOP。
- **编译与运行优化**：两个域可以分开编译、分开优化。
- **多处理器仿真**、**VIP 复用**（同一 BFM 给不同项目的 HVL top 用）。
- 合规性：多个未实例化的 top module 在 (System)Verilog 里合法，就是隐式实例。

**连接纪律**：

- 接口句柄由 HDL top 的 `initial` 块 `set(null, "uvm_test_top", "bus_if", bus_if)`——**scope 限定到 **`uvm_test_top`，不要 `set(null, "*", ...)` 广播。
- test 取出来后**再分发进各 agent 的配置对象**；driver/monitor 自己 `get()` 是多余开销。
- 也可以把 BFM 注册放在 HVL top（用跨域全层次路径），但**二选一，不要两处都 set**——重复 set 会叠加出"到底用了哪个"的调试黑洞。

**什么时候单顶层够**：纯仿真、无加速计划、VIP 不被别的项目复用、团队只有一个人。此时仍保留「接口 → config\_db → test → agent cfg」这条链路，以后拆双顶层只改两个文件。

---

## 2. 块级 vs 集成级

| 维度 | Block-level | Integration-level |
| --- | --- | --- |
| 范围 | 一个 DUT（或一组紧耦合接口），如 SPI+APB | 多 block 互连（子系统/SoC 级） |
| 内容 | 完整 env：agent + scoreboard + coverage | **复用** block env + 跨 block 协调（virtual sequence、系统级 scoreboard） |
| 重复建设 | — | **禁止**在集成级重写 agent；只在缺少接口时补新 agent |
| 寄存器 | block env 内建 RAL（供 block 自测） | 顶层 env 建层次化 RAL（`pss_reg.spi` 这种子块句柄），**只在 top env 做 **`set_sequencer` |
| 典型错误 | env 里硬编码 test 才该管的策略 | 集成级 env 又建一遍 block 内部 agent，两份配置打架 |

判断是不是顶层 env 的标准写法（推荐做法）：

```systemverilog
if (cfg.spi_rm.get_parent() == null) begin   // 无父 → 它是顶层块
  cfg.spi_rm.APB_map.set_sequencer(m_apb_agent.m_sequencer, reg2apb);
end
```

---

## 3. DUT ↔ TB 连接方式

### 3.1 虚接口（主流，仿真 + 加速都可用）

```systemverilog
// HDL top
bus_if bus_if_0();                       // 接口实例
uvm_config_db#(virtual bus_if)::set(null, "uvm_test_top", "bus_if", bus_if_0);
```

```systemverilog
// test.build_phase
if (!uvm_config_db#(virtual bus_if)::get(this, "", "bus_if", cfg.bus_vif))
  `uvm_fatal("NOVIF", "bus_if not set by HDL top")
```

- **参数化接口**也是虚接口，但类型必须完全一致（宽度/参数），否则 `get()` 返回 0 且不报类型错——用 `uvm_fatal` 兜住。
- 一个接口实例可以给多个 agent（如 monitor 和 driver 共用同一 vif），但**driver 只写、monitor 只读**，别让 monitor 依赖 driver 的信号驱动顺序。

### 3.2 抽象-具体类（仅仿真）

```systemverilog
// 抽象类：只有方法模板，放在 package 里
class sfr_master_abstract;
  virtual task execute(sfr_seq_item item); endtask
endclass

// 具体类：定义在 BFM module 内部，可访问 module 作用域变量（省掉参数透传）
module sfr_master_bfm #(ADDR_WIDTH=8, DATA_WIDTH=8) (...);
  class sfr_master_concrete extends sfr_master_abstract;
    virtual task execute(sfr_seq_item item); /* 驱动引脚 */ endtask
  endclass
  sfr_master_concrete m_impl = new();
  initial uvm_config_db#(sfr_master_abstract)::set(null,"uvm_test_top","SFR_MASTER",m_impl);
endmodule
```

- 优点：把 **Verilog/VHDL 写的 BFM** 直接接进 UVM，参数化由 module 作用域天然解决。
- 代价：**不能上 emulation**（类不能在 emulator 里跑），且接口多一层间接，波形与事务对应关系变弱。
- 只用一种方式，别在同一 agent 里混用虚接口与抽象类。

---

## 4. 参数化

三种参数化要分清，混用是集成事故高发区：

| 类型 | 位置 | 用途 | 纪律 |
| --- | --- | --- | --- |
| **参数包** `test_params_pkg` | HDL top 与 HVL top 都 import | 地址宽度、超时、DUT 配置常量 | HDL top 可 wildcard import；`uvm_config_db` 用**显式** `import uvm_pkg::uvm_config_db` |
| **类型参数化**（`#(type T=...)`） | agent/env 类 | VIP 泛化（item 类型可变） | 必须配 `uvm_component_param_utils` 注册，否则 factory 不认 |
| **参数化 test** | test 层 | 同一 test 跑不同 DUT 配置 | 通过 `uvm_config_db` 传，不要用 `define` |

**一致性检查**：HDL top 与 HVL top 各自 import 的参数包必须来自同一份源码；两份拷贝是经典事故（一边改了宽度，另一边还在旧值）。

---

## 5. 加速友好（emulation-ready）的额外约束

覆盖主题：testbench 架构、双顶层、DUT-testbench 连接、加速约束。

| 约束 | 原因 | 做法 |
| --- | --- | --- |
| sequence 内无 `#delay` | emulator 上时间语义不同，且会毁掉复用 | 用 item 字段 + driver/BFM 翻译 |
| HDL 域不能有类 | emulator 只认可综合子集 | 抽象-具体类方案只用于纯仿真（ 已注明） |
| transactor 拆分（split transactor） | HVL 侧与 HDL 侧要分开映射 | proxy（跑在 simulator）+ BFM（可 map）成对，经 interface 通信 |
| 反向指针（back pointer） | BFM 要回调 proxy | 由 HDL top 把 BFM 句柄经 config\_db 交给 proxy |
| 定义清晰 API | 换平台只换实现 | BFM 的方法集固定成 abstract class / interface task |
| SV↔SystemC 互通 | 混合语言环境 | UVMC；转换层与 command API 单独封装，不散落在业务代码里 |

**判断**：如果项目三年内可能上 emulation/Palladium/Zebu，现在就把 driver 写成 proxy+BFM 两段；否则单段 driver 更简单。这是架构决策，属于 SKILL.md 的决策门。调用方已给出要不要 emulation/加速，或已指定单段还是 proxy+BFM，则沿用；未给出则停下来问调用方。

---

## 6. 架构自检（写完层次图先过这一遍）

- [ ] 有几个 top module？双顶层的话，跨域 `set` 只有一处。
- [ ] 每个 agent 是否有**独立配置类**，且只有**一次 **`set()`。
- [ ] env 里是否出现 `uvm_config_db::get` 多个层级重复取同一配置（应只在 agent 层取一次）。
- [ ] 块级 env 是否真的可被集成级 env 直接复用（无 test 专属逻辑）。
- [ ] RAL 的 `set_sequencer` 是否只在顶层 env 做。
- [ ] 是否有 DUT 内部信号被 scoreboard/coverage 直接层次引用（禁止）。
- [ ] 接口/BFM 的 `set()` 与 `get()` 类型完全匹配（参数化接口尤其）。
- [ ] 加速需求是否存在？存在则确认 sequence 无 `#delay`、无抽象-具体类、无 `$display` 依赖。
