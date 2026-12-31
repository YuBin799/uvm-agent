# components

# 组件、factory、phasing、配置与包组织（components）

覆盖主题：UVM 基础、factory、phasing、driver/monitor/agent、config\_db、包组织、构建流程。

---

## 1. 职责边界（唯一的分工表）

| 组件 | 只做 | 绝不做 |
| --- | --- | --- |
| `uvm_driver` | 从 sequencer 取 item，按协议驱动接口，回 `item_done()` / `put_response()` | 检查数据、`raise_objection`、产生随机、读 DUT 内部 |
| `uvm_monitor` | 观察接口，还原成 item，`analysis_port.write()` 广播 | 驱动任何信号、比较、过滤（过滤交给 subscriber） |
| `uvm_sequencer` | 仲裁 sequence，转发 item | 业务逻辑、协议知识 |
| `uvm_agent` | 封装 driver/sequencer/monitor + 一份 cfg | 跨 agent 协调 |
| `uvm_env` | 组合 agent / scoreboard / coverage / RAL | 启动 sequence（test 的事） |
| `uvm_test` | factory override、建配置、取 vif、建 env、在耗时 phase 启动 sequence、控制 objection | 实现协议细节 |
| `uvm_scoreboard` | 预测（predictor）+ 比较（comparator） | 驱动、采样引脚 |

混职责是环境后期无法维护的头号原因。写之前先把这张表贴在文件头注释里。

---

## 2. Factory

```systemverilog
class bus_driver extends uvm_driver #(bus_seq_item);
  `uvm_component_utils(bus_driver)          // 组件：必须注册
  function new(string name = "bus_driver", uvm_component parent = null);
    super.new(name, parent);
  endfunction
endclass
```

纪律：

- **所有** `uvm_object`/`uvm_component` 子类都要注册（`_utils` 或 `_param_utils`）。`uvm_sequencer` 也要用 factory 建。
- 创建一律 `type_id::create("name", this)`，**不要 **`new()`。注册本身零运行时开销，走 factory 才有类型替换能力。
- override 只在 **test 的 **`build_phase`** 最前面**做，且**在目标对象构造之前**：
  ```systemverilog
  function void build_phase(uvm_phase phase);
    bus_driver::type_id::set_type_override(err_driver::get_type());   // 全局
    // 或按实例：set_inst_override_by_type("env.agent.driver", ...)
    super.build_phase(phase);
  endfunction
  ```
- **禁止**在 env/agent 内部 override——那等于把 test 的策略藏进环境，复用即坏。
- 构造函数**只允许** `name`/`parent` 两个参数；多余参数 factory 传不进去（默认值静默生效，等于配置丢失）。构造函数里只做 `super.new()` 和本类 covergroup 的 `new()`；**其他对象一律在 **`build_phase`** 建**。
- 装饰/横切需求用**派生 + override**，不用 callback（callback 注册繁琐、执行顺序不可控、有内存开销）。

---

## 3. Phasing

```
build (top→down) → connect (bottom→up) → run (bottom→up, 耗时的) → extract/check/report (bottom→up)
```

| phase | 允许 | 禁止 |
| --- | --- | --- |
| `build_phase` | override、`config_db::get`、`create` 子组件、组装下级 cfg | 随机化、驱动信号、`#delay`、启动 sequence |
| `connect_phase` | TLM `connect()`、把 vif/cfg 句柄赋给子组件、RAL `set_sequencer` | 创建组件（层次已定） |
| `run_phase` / reset/configure/main/shutdown | 启动 sequence、驱动、采样、比较 | 结构变更 |
| `extract_phase` | 从 scoreboard 取统计量 | — |
| `check_phase` | **最终判定**（mismatch 数、覆盖率、waiver） | 再驱动 |
| `report_phase` | 打印哨兵、写报告 | 改判定结果 |

- **不要用自定义 phase**。需要同步点就用 `fork/join`、`uvm_barrier`、`uvm_event`。
- `reset/configure/main/shutdown` 在**未来 UVM 版本会被移除**；书建议用 sequence 的串行/并行 + barrier 表达同步。新环境优先只写 `run_phase` + `fork/join`；老环境沿用四段式但要写清每段职责。
- transactor 用 `run_phase`（不是 `main_phase`），否则将来迁移到子相位会痛。
- test 用四段式 phase 表达「复位 → 配置 → 主流量 → 收尾读状态」是允许且推荐的。两者不冲突：**transactor 走 **`run_phase`**，test 走分段 phase**。

---

## 4. 配置：一个 agent 一个 cfg 类

```systemverilog
class bus_agent_cfg extends uvm_object;
  `uvm_object_utils(bus_agent_cfg)
  virtual bus_if vif;
  uvm_active_passive_enum is_active = UVM_ACTIVE;
  int unsigned max_burst = 16;
  bit          err_inject_en = 0;     // 注入开关：默认关
  function new(string name = "bus_agent_cfg"); super.new(name); endfunction
endclass
```

- **一次 **`set()`：`uvm_config_db#(bus_agent_cfg)::set(this, "env.agent*", "cfg", cfg);`
- **一次 **`get()`：只在 agent 层取，然后把 `cfg` 句柄（和 `cfg.vif`）赋给 driver/monitor。driver/monitor 里再 `get()` 是纯开销。
- `get()` 失败 → ` `uvm_fatal`。**禁止**静默用默认值继续跑（会产生"环境跑完了但什么都没测"的假通过）。
- **禁用**：`set/get_config_int|string|object`（废弃）、`uvm_resource_db`（行为怪异）、把 int/string 直接塞配置库（命名空间碰撞）。
- 频繁变化的运行时信息（如 credit 状态）**走 TLM 或直接句柄赋值**，不要轮询配置库。
- 低频信息（RAL 句柄、vif）用 `config_db` 完全正当。
- 配置类里可以放 `virtual interface`——这是**唯一**合法持有 vif 的位置。

---

## 5. 包与文件组织

```
bus_agent/
  bus_pkg.sv              // 聚合包，唯一 `include` 入口
  bus_item.svh
  bus_cfg.svh
  bus_driver.svh
  bus_monitor.svh
  bus_agent.svh
  bus_api_seq.svh
  reg2bus_adapter.svh
```

```systemverilog
// bus_pkg.sv
`include "uvm_macros.svh"
package bus_pkg;
  import uvm_pkg::*;
  import bus_params_pkg::*;
  `include "bus_item.svh"
  `include "bus_cfg.svh"
  `include "bus_driver.svh"
  `include "bus_monitor.svh"
  `include "bus_agent.svh"
  `include "bus_api_seq.svh"
  `include "reg2bus_adapter.svh"
endpackage : bus_pkg
```

规则：

- **一个类一个文件**，文件名 = `<class>.svh`；包名以 `_pkg` 结尾。
- `.svh` 里**不写 import / 不写 include**（否则等于在包作用域里重复 import，浪费编译时间且可能产生重复类型）。
- **同一个类只能被一个包 include**。被两个作用域 include 就是**两个不同类型**——factory、`$cast`、`config_db#(T)` 全部失配。
- 不往 `$unit` 放代码；不用 `include` 到处拼装类。
- top module 必须 `import` 测试包，否则 `run_test("xxx")` 找不到类（最常见的低级错误）。
- 抽象-具体类是唯一例外：具体类必须定义在 module 内（需要 module 作用域），见 `architecture.md §3.2`。

---

## 6. 命名

| 前缀/后缀 | 含义 |
| --- | --- |
| `_t` | typedef 出来的类型 |
| `_e` | 枚举类型 / 枚举变量 |
| `_h` | 类句柄 |
| `_m` | protected 成员 |
| `_cfg` | 配置对象句柄 |
| `_ap` | analysis port 句柄 |
| `_group` | covergroup 句柄 |
| `ap`/`imp`/`export` | TLM 端口按用途后缀 |

- 死规矩：**句柄名 = 实例名字符串 = 层次路径末段**。`bus_driver m_driver` 就 `create("m_driver")` 不行——要 `create("driver")` 且句柄叫 `m_driver`，这样日志里 `env.agent.driver` 与代码对得上。书的原则是「handle 名与字符串名一致，极大方便调试」。
- 缩进 2-3 空格，不用 tab；一行一句；长表达式加括号并折行（约 80 列）。
- 方法/类/包用 `endfunction: name` / `endclass: name` / `endpackage: name` 闭合（强制编译器帮你抓剪切粘贴错误）。
