# anti-patterns

# 反模式与评审清单（anti-patterns）

每条给出：**症状 → 为什么错 → 正确做法**。
第 6 节是可直接勾选的评审清单。

这份清单和 `scripts/uvm_review.py` 评审的是**环境代码**是否符合本 skill 的纪律。
DV 闭环里 Review Engineer 做的是**失败根因**的独立复核，见 [dv-flow.md](dv-flow.md)。
静态扫描通过，不能代替根因评审；根因评审通过，也不能代替 Case Engineer 改完环境后的 `uvm_review.py --strict`。

---

## 1. 配置与 factory

| 反模式 | 为什么错 | 正确做法 |
| --- | --- | --- |
| `uvm_field_*` + `super.build_phase()` | 隐式 auto-configuration；展开几百行不可读代码；与配置库同名会污染；compare 从 2 次调用变 45 次 | 手写 `do_copy/do_compare`；除自建基类外不调 `super.build_phase()` |
| `set_config_int/string/object` | 已废弃，行为与 config\_db 不一致 | `uvm_config_db#(T)` |
| `uvm_resource_db` | 行为怪异（正则匹配、最近优先、作用域模糊） | 同上 |
| 每个参数一条 `config_db` 条目 | 查找开销随条目数指数恶化 | 一个 agent 一个 cfg 类，一次 `set()` |
| driver/monitor 各自 `get()` | 重复昂贵查找 | agent 层取一次后下传 |
| `set(null, "*", ...)` 广播 vif | 谁都能取，作用域失控 | `set(null,"uvm_test_top",...)` |
| 构造函数加自定义参数 | factory 只传 name/parent，其它参数拿默认值，配置静默丢失 | 参数放 cfg 对象 |
| env/agent 内部做 override | test 的策略藏进环境，复用即坏 | override 只在 test.build\_phase 最前 |
| 用 `new()` 建组件 | 绕过 factory，无法替换 | `type_id::create()` |
| 未 import test 包 | `run_test` 找不到类 | top module `import xxx_pkg::*` |

## 2. 激励

| 反模式 | 为什么错 | 正确做法 |
| --- | --- | --- |
| `uvm_do`/`uvm_rand_send` 家族 | 隐式 create+randomize+仲裁，失败无法定位；18 个宏记不全 | `create → start_item → randomize → finish_item` |
| `default_sequence` / sequence library | 0 时刻隐式启动，objection 与顺序不可控 | test 里 `seq.start(sequencer)` |
| `pre_body()/post_body()` | 是否被调取决于 `call_pre_post` | 写进 `body()` 首尾 |
| sequence 里 `#delay` | 伤复用；emulation 非法 | item 的 `delay` 字段由 driver 解释 |
| sequence 里 `$display`/比对 | 检查散落进激励，覆盖率与判定无归属 | scoreboard |
| item 的输出字段设 `rand` | 浪费求解资源，语义混乱 | 只 `rand` 输入 |
| `randomize()` 不查返回值 | 约束冲突时静默用旧值 | `if (!req.randomize()) uvm_fatal` |
| 缺 `rsp.set_id_info(req)` | 响应错配到别的 sequence | 每次带响应都设 |
| 流水协议用串行驱动 | 带宽测不出、corner 压不到 | 多线程按 stage 驱动 |
| 用 priority 当同步手段 | 饿死低优先级、不可复现 | `lock()`/`grab()`+ 超时 |
| lock 不配对 | 挂死 | 所有退出路径都 unlock |

## 3. 检查

| 反模式 | 为什么错 | 正确做法 |
| --- | --- | --- |
| scoreboard 读 DUT 层次信号 | 与实现耦合，重构即失效；绕过协议 | 只接 monitor 的 analysis port |
| 参考模型照抄 RTL | 只证明"两份一样错" | 独立行为模型 / DPI / C 模型 |
| 预测与比较挤在一起 | 换模型/换策略要改同一段代码 | predictor + comparator 分离 |
| analysis 句柄传出后原地改 | 多 subscriber 互相污染 | MCOW：`clone()` |
| `write()` 里做重活 | 阻塞 monitor 采样、丢事务 | 入队，另起线程处理 |
| 只统计 mismatch 不统计 matches | 0 事务时"0 error"假通过 | `matches==0` 报错 |
| 比较不考虑乱序 | AXI/fabric 上假失败 | 按 id 分桶 |
| `check_phase` 后还报 error | 已过判定点，结论与日志矛盾 | 判定集中在 `check_phase` |

## 4. 结束与相位

| 反模式 | 为什么错 | 正确做法 |
| --- | --- | --- |
| driver/monitor 里 raise/drop objection | 每事务开销，仿真变慢 | `phase_ready_to_end()` |
| 自定义 phase | 极难调试，与复用冲突 | `fork/join`、`uvm_barrier`、`uvm_event` |
| phase jumping / phase domain | 书明确"暂时不要用" | 同上 |
| 自建 objection 对象 | objection 开销大、语义复杂 | 只用 phasing 内建 objection |
| `drain_time` 到处设 | 每个 phase 结束都多等 | 只在 top/test，能不用就不用 |
| objection 不写 description | 卡住时无线索 | 必填 |
| 只用 `UVM_ERROR==0` 判通过 | 可能什么都没跑 | error + 匹配数 + 覆盖率 + waiver |

## 5. 覆盖率与调试

| 反模式 | 为什么错 | 正确做法 |
| --- | --- | --- |
| 裸 covergroup（不在类里） | 无法运行时决定建不建、无法被 factory 替换 | 包进 `uvm_subscriber`/`uvm_object` |
| `@(posedge clk)` + `iff(valid)` | 每拍都采样，空转、语义误导 | 显式 `sample()` |
| 依赖 auto bins | 8bit=256 bin，cross=65536，慢且难读 | 设计 user bins |
| cross 不裁剪 | bin 爆炸 | `binsof() intersect` |
| 无 waiver 表的 100% | 未覆盖点无人认领 | waiver 表：理由+owner+date |
| assertion 触发条件不唯一（`req`） | 多重求值，误报+慢 | `$rose(req)` 或唯一状态 |
| 高频路径无条件 `uvm_info` | 日志爆炸、仿真变慢 | verbosity + `uvm_report_enabled()` |
| 用 catcher 静默 error | 真问题被吞 | 降级要留前缀并登记 waiver |

## 6. 评审清单（逐条勾）

本节用于环境静态评审。DV 任务中，Case Engineer 改完环境之后、EDA 之前执行 `uvm_review.py --strict`，并按本节核对未覆盖的人工项。

**架构**

- [ ] 双顶层，跨域 `set` 只有一处，scope 限定 `uvm_test_top`
- [ ] 块级 env 无 test 专属逻辑，可被集成级直接复用
- [ ] RAL `set_sequencer` 只在顶层 env
- [ ] 接口类型（含参数化）set/get 完全匹配

**组件与 config**

- [ ] 一类一文件，包名 `_pkg`，`.svh` 里无 import/include
- [ ] 全部类已 factory 注册；创建全走 `type_id::create`
- [ ] 每 agent 一个 cfg 类；`set` 一次、`get` 一次
- [ ] `get` 失败走 `uvm_fatal`，无静默默认值
- [ ] 构造函数只有 name/parent
- [ ] 无字段宏 / `set_config_*` / `resource_db` / callback / 自定义 phase

**激励**

- [ ] 只用 `start()` 与 `start_item/finish_item`，无 `uvm_do`
- [ ] 无 `pre_body/post_body`、无 `#delay`、无 `default_sequence`
- [ ] item 输出字段非 `rand`；`randomize` 返回值已检查
- [ ] use model（单向/双向/流水/乱序）与协议一致
- [ ] lock/grab 全路径配对，且有超时兜底
- [ ] virtual sequence 有 null 检查

**检查**

- [x] ~~scoreboard 只接 analysis port，无 DUT 层次引用~~
- [ ] predictor 独立于 RTL
- [ ] 跨端口句柄已 `clone()`（MCOW）
- [ ] `matches==0` 会报错；pending 残留会报错
- [ ] 乱序协议按 id 比较

**结束与覆盖率**

- [ ] objection 只在 test 耗时 phase；description 必填
- [ ] transactor/scoreboard 用 `phase_ready_to_end()`
- [ ] 有 timeout 与 max\_quit\_count
- [ ] `check_phase` 是唯一判定点
- [ ] covergroup 在类里、显式 `sample()`、bins 已设计、绑 spec 条款
- [ ] 覆盖率报告 + waiver 表（owner/date）

**可复现**

- [ ] 回归记录 test 名 / seed / plusargs / 工具版本
- [ ] 失败 case 可从日志重建命令行
