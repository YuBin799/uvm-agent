# 05\_sequence

# Sequence —— 实现规范

## 0. 一句话定位

Sequence 是**激励内容本身**——用对象的方式描述"要发什么"。它只能通过 sequencer 消耗时间来发 item，不能自己占时间，也不能直接读 testbench 里的资源。

## 1. 三层结构（先定层，再写类）

| 层 | 名字 | 职责 | 放在哪 |
| --- | --- | --- | --- |
| 底 | API sequence | 最小原子动作：一次读、一次写、等中断 | agent package 内，随 agent 发布 |
| 中 | worker sequence | 用多个 API 序列完成一件事（如"配置一次 DMA 传输"） | test/env 的 sequence 库 |
| 顶 | virtual sequence | 在各 agent 的 sequencer 之间编排顺序与并发 | test 层 |

> 判据：如果一个 sequence 里出现了"另一个接口的 sequencer"，它就该是 virtual 层；如果一个 sequence 只在一个 sequencer 上跑，它就该是 worker 或 API 层。

## 2. Sequence Item 的设计（先想清楚 driver 要什么）

| 字段类别 | 内容 | rand? |
| --- | --- | --- |
| 控制 | 读写方向、burst 长度、size | 是 |
| 载荷 | addr、wdata | 是 |
| 配置 | 模式切换、错误注入开关 | 是（受约束） |
| 分析 | 时间戳、校验和、序号 | 否（driver/collection 填） |
| 响应 | rdata、error/status | **否** |

规则：

- **请求字段 **`rand`**，响应字段不 **`rand`——既省随机化开销，也防止响应数据被二次随机化污染。
- item 自带"默认合法"约束（对齐、范围），sequence 里用**inline constraint 追加**，不要为每个 test 改 item 类。
- `do_copy/do_compare/do_print/convert2string` **手写**，不用 `uvm_field_*` 宏。

```systemverilog
class bus_item extends uvm_sequence_item;
  // 请求：rand
  rand bit [31:0] addr;
  rand bit [31:0] wdata;
  rand bit        rnw;
  rand int        delay;
  // 响应：非 rand
  bit [31:0]      rdata;
  bit             error;
  real            ts;

  `uvm_object_utils(bus_item)

  function new(string name = "bus_item");
    super.new(name);
  endfunction

  // 基线约束：保证"默认发出来的都是合法事务"
  constraint c_align  { addr[1:0] == 2'b00; }
  constraint c_delay  { delay inside {[0:3]}; }

  function string convert2string();
    return $sformatf("%s a=%08h d=%08h err=%0b", rnw ? "RD" : "WR", addr, wdata, error);
  endfunction
endclass
```

## 3. API sequence（最低层，只做一件事）

```systemverilog
class bus_write_seq extends uvm_sequence #(bus_item);
  `uvm_object_utils(bus_write_seq)

  bit [31:0]      addr;       // 由调用者赋值：API sequence 不自身随机化
  bit [31:0]      data;
  bit [31:0]      rdata;      // 从 driver 回传

  function new(string name = "bus_write_seq");
    super.new(name);
  endfunction

  task body();
    bus_item req = bus_item::type_id::create("req");
    start_item(req);                              // 不带参数、不传 sequencer
    if (!req.randomize() with { addr == local::addr; wdata == local::data; rnw == 1'b0; })
      `uvm_fatal("RAND", "randomize failed")
    finish_item(req);                             // 之后 driver 的 item_done 才解除阻塞
    rdata = req.rdata;                            // 同一句柄，响应已写回
  endtask
endclass
```

要点：

| 用法 | 正确 | 错误 |
| --- | --- | --- |
| 发一个 item | `start_item(req)` → `randomize() with {}` → `finish_item(req)` | `uvm_do(req)` / `uvm_rand_send(req)` |
| 想反复发同类 item | 循环内 `create` 新 item，或 `clone` 后 `start_item` | 复用同一 item 连续 `finish_item` 但忘了重新随机化 |
| 需要响应 | 半握手：直接读同一个 item 的响应字段；全握手：`get_response(rsp)` | 用了 `get(req)/put(rsp)` 却没 `get_response` → 悬挂 |
| 指定目标 sequencer | `seq.start(sqr)` | 在 sequence 内 `uvm_config_db` 设 `default_sequence` |

## 4. 时间与并发（最容易写错的地方）

| 规则 | 说明 |
| --- | --- |
| sequence 不得显式消耗时间（`#delay`、`repeat(n) @(posedge clk)` 都不行） | 唯一合法的时间消耗来自"发 item 并被 driver 消费"；否则无法接硬件加速 |
| 必须等两个并行分支都完成才能结束 `body()` | 用 `fork … join`；`join_any` 会提前返回并让未完成序列被 disable |
| 禁止 `fork … join_any` + `disable fork` | 未完成的 sequence 线程被杀死 → sequencer 握手被破坏 → **sequencer 永久锁死** |
| 禁止用 `fork … join_none` 来"退出 body" | `start()` 在 body 真正开始与 sequencer 通信前就返回，后续时序全部错位 |
| 想在后台常驻，就在更高层控制线程里 `fork … join_none` | 后台化属于"调度者"的职责，不属于被调度的 sequence |

```systemverilog
// 正确的并行：等全部结束
fork
  seq_a.start(p_sequencer.a_sqr);
  seq_b.start(p_sequencer.b_sqr);
join            // 不要 join_any / disable fork

// 需要"永远在跑"的背景激励：在 test 层做，不在 seq body 里做
fork
  forever begin
    bg_seq.start(m_env.m_bus_agent.m_sequencer);
  end
join_none
```

## 5. 配置与复用

| 需求 | 做法 |
| --- | --- |
| sequence 拿参数（不靠全局变量） | `uvm_config_db #(T)::get(null, get_full_name(), "名词", cfg)`，默认 scope 用自身全名 |
| 同一 sequence 的不同实例用不同配置 | 给不同实例名，set 时路径细化到 `"agent1.sequencer.error*"` |
| 换一个 sequence 行为而**不改 test** | factory 按类型/实例 override sequence |
| 临时改变约束 | inline constraint（`randomize() with {}`） |
| 提供给别人复用的激励 | 每个 agent 自带一组 API 序列，并对 driver 行为做文档说明 |

## 6. Virtual sequence（推荐的形态）

```systemverilog
class bus_vseq_base extends uvm_sequence #(uvm_sequence_item);
  `uvm_object_utils(bus_vseq_base)

  bus_sequencer  bus;        // 由 test 的 set_seqs() 注入，不走 p_sequencer
  gpio_sequencer gpio;

  function new(string name = "bus_vseq_base");
    super.new(name);
  endfunction

  task body();
    if (bus  == null) `uvm_fatal(get_full_name(), "bus sequencer null: check config")
    if (gpio == null) `uvm_fatal(get_full_name(), "gpio sequencer null: check config")
  endtask
endclass

class smoke_vseq extends bus_vseq_base;
  `uvm_object_utils(smoke_vseq)

  task body();
    super.body();                              // 先完成 null 检查与句柄赋值
    repeat (10) begin
      bus_write_seq w = bus_write_seq::type_id::create("w");
      w.start(bus);                            // 子序列在子 sequencer 上 start
      gpio_read_seq g = gpio_read_seq::type_id::create("g");
      g.start(gpio);
    end
  endtask
endclass
```

```systemverilog
// test 侧：创建、注入句柄、启动
task smoke_test::run_phase(uvm_phase phase);
  smoke_vseq vseq = smoke_vseq::type_id::create("vseq");
  vseq.bus  = m_env.m_bus_agent.m_sequencer;
  vseq.gpio = m_env.m_gpio_agent.m_sequencer;
  phase.raise_objection(this, "smoke started");
  vseq.start(null);                 // 句柄已注入，不需要虚拟 sequencer
  phase.drop_objection(this, "smoke done");
endtask
```

## 7. 硬规则表

| 规则 | 违反后果 |
| --- | --- |
| 不用 `uvm_do` / `uvm_rand_send` / `uvm_send` 系列 | 宏内嵌 start\_item/randomize/finish，出错无法定位，也无法加自己的约束 |
| 不用 `pre_body()` / `post_body()` | 是否被调用取决于 `call_pre_post`，条件性行为不可推理 |
| 不用 `default_sequence` / sequence library | 启动关系隐式，无法并行编排、无法按 test 替换 |
| sequence 内不出现 `#delay` | 无法与 driver 的实际握手对齐；加速/仿真行为不一致 |
| `fork join_any` + `disable fork` 禁用 | sequencer 锁死，整个 test 挂住 |
| 不用 `join_none` 结束 `body()` | `start()` 提前返回，objection 提前 drop，事务被截断 |
| 不改 item 的响应字段 | driver 返回的数据被覆盖，检查失效 |
| 不在 sequence 里 `uvm_config_db::set` 全局资源 | 与 test 的配置优先级打架，结果依赖执行顺序 |
| virtual sequence 必须做 sequencer 空句柄检查 | 被动 agent 场景下 test 直接崩在 null handle |

## 8. 典型错误 → 正确做法

| 症状 | 根因 | 正确做法 |
| --- | --- | --- |
| 跑到一半整个仿真挂住、无任何报错 | `fork/join_any + disable fork` 杀死未完成序列 | 改 `join`；后台化放 test 层 |
| 最后一个事务没被驱动就结束 | objection 提前 drop / `join_none` 提前返回 | `join` 后再 drop；objection 包住整个 `start()` |
| 同一 test 第二次运行结果不同 | 复用了全局 item 或 sequencer 状态 | 每次 `create` 新 item；不在 sequence 里存跨次状态 |
| 改了 item 类导致所有 test 行为变化 | 约束写在 item 里而不是 inline | 基线约束留 item，场景约束写 `randomize() with {}` |
| 换了 agent 就编不过 | sequence 里 `$cast` 到具体 sequencer 类型 | 用 `uvm_sequence #(uvm_sequence_item)` + 显式句柄成员 |
| 被动模式下 test 崩 | vseq 未判 null | `body()` 开头逐一判 null 并 `uvm_fatal` |

## 9. 上下游契约

| 对端 | 契约内容 |
| --- | --- |
| driver | 必须已知 driver 的握手模型（半/全握手）才能写 sequence；API 序列随 agent 发布并文档化 driver 行为 |
| sequencer | 通过 `start()` 提交；不假设仲裁顺序；`lock/grab` 成对 |
| test | test 负责 create + 注入句柄 + raise/drop objection；sequence 自己不管结束 |
| coverage | sequence 不采样覆盖率；覆盖率订阅 monitor 的事务流 |

## 10. 签核清单

- [ ] item 的请求字段是 `rand`、响应字段不是 `rand`；有基线约束
- [ ] item 手写 `do_copy/do_compare/convert2string`，无 `uvm_field_*`
- [ ] 全部 `start_item/finish_item` 成对，`randomize` 返回值有检查
- [ ] 无 `uvm_do`、无 `pre/post_body`、无 `#delay`、无 `default_sequence`
- [ ] 并行只用 `fork … join`；后台线程只在 test/env 层 `join_none`
- [ ] 每层职责清楚（API 只做一件事、worker 只用一个接口、virtual 才跨接口）
- [ ] virtual sequence 的每个 sequencer 句柄都有 null 检查
- [ ] `uvm_review.py` 0 error
