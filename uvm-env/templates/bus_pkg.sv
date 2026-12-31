// -----------------------------------------------------------------------------
// bus_pkg.sv -- 聚合包
//   规则：一类一文件（.svh）；.svh 内不写 import/include；
//         同一个类只能被一个包 include；包名以 _pkg 结尾
// -----------------------------------------------------------------------------
`include "uvm_macros.svh"

package bus_pkg;
  import uvm_pkg::*;
  import bus_params_pkg::*;          // 参数包（与 HDL top 共享同一份源码）

  // 事务与配置
  `include "bus_item.svh"
  `include "bus_cfg.svh"

  // 组件
  `include "bus_driver.svh"
  `include "bus_monitor.svh"
  `include "bus_agent.svh"

  // 激励
  `include "bus_seq.svh"
  `include "bus_vseq.svh"

  // 检查与覆盖
  `include "bus_scoreboard.svh"
  `include "bus_coverage.svh"

  // 环境与测试
  `include "bus_env.svh"
  `include "bus_test.svh"

  // 寄存器层适配器
  `include "reg2bus_adapter.svh"
endpackage : bus_pkg
