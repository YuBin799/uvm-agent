// -----------------------------------------------------------------------------
// tb_top_dual.sv -- 双顶层骨架
//   top_hdl : 时钟/复位/DUT/接口/BFM，可 map 到 emulator
//   top_hvl : 只放 run_test()，永远跑在 simulator
// 两个域只经 uvm_config_db 连接；set 的 scope 限定到 uvm_test_top
// -----------------------------------------------------------------------------
`timescale 1ns/1ps

// ------------------------------ HDL top --------------------------------------
module top_hdl;
  import bus_params_pkg::*;                 // 参数包：wildcard import 合适
  import uvm_pkg::uvm_config_db;            // 只用到 config_db，显式 import

  logic clk;
  logic rst_n;

  // 时钟/复位（真实项目里通常由 clock/reset 模块或顶层生成）
  initial clk = 1'b0;
  always #5 clk = ~clk;
  initial begin
    rst_n = 1'b0;
    repeat (10) @(posedge clk);
    rst_n = 1'b1;
  end

  // 接口实例
  bus_if bus_if_0 (.clk(clk), .rst_n(rst_n));

  // DUT
  bus_dut u_dut (
    .clk   (clk),
    .rst_n (rst_n),
    .valid (bus_if_0.valid),
    .ready (bus_if_0.ready),
    .rnw   (bus_if_0.rnw),
    .addr  (bus_if_0.addr),
    .wdata (bus_if_0.wdata),
    .rdata (bus_if_0.rdata),
    .err   (bus_if_0.err)
  );

  initial begin
    // 只 set 到 uvm_test_top，不做通配广播
    uvm_config_db#(virtual bus_if)::set(null, "uvm_test_top", "bus_vif", bus_if_0);
  end
endmodule : top_hdl

// ------------------------------ HVL top --------------------------------------
module top_hvl;
  import uvm_pkg::*;
  `include "uvm_macros.svh"
  import bus_pkg::*;                        // 必须 import 测试包，否则 run_test 找不到类

  initial begin
    // +UVM_TESTNAME 优先；第二个参数是默认 test
    run_test("bus_smoke_test");
  end
endmodule : top_hvl
