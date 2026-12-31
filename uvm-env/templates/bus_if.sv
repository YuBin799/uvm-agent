// bus_if.sv -- DUT 与 TB 之间的接口（放 HDL 域）
// 只声明信号与 clocking block；不放 class、不放 UVM 代码
interface bus_if (input logic clk, input logic rst_n);

  logic        valid;
  logic        ready;
  logic        rnw;        // 1 = read
  logic [31:0] addr;
  logic [31:0] wdata;
  logic [31:0] rdata;
  logic        err;

  // TB 侧驱动/采样用时钟块：避免竞争，driver/monitor 只通过 clocking 访问
  clocking drv_cb @(posedge clk);
    default input #1step output #1;
    output valid, rnw, addr, wdata;
    input  ready, rdata, err;
  endclocking

  clocking mon_cb @(posedge clk);
    default input #1step;
    input valid, ready, rnw, addr, wdata, rdata, err;
  endclocking

  modport tb_drv  (clocking drv_cb, input clk, rst_n);
  modport tb_mon  (clocking mon_cb, input clk, rst_n);
  modport dut_side(input valid, ready, rnw, addr, wdata, output rdata, err);
endinterface : bus_if
