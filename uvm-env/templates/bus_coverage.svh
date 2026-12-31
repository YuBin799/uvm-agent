// bus_coverage.svh -- covergroup 包在类里 + 显式 sample()
class bus_coverage extends uvm_subscriber #(bus_item);
  `uvm_component_utils(bus_coverage)

  bus_item t;                          // 只在 write() 里赋句柄，不改内容

  covergroup cg_bus;
    option.per_instance = 1;                    // 每个实例独立统计

    cp_rnw : coverpoint t.rnw {
      bins rd = {1'b1};
      bins wr = {1'b0};
    }
    cp_region : coverpoint t.addr[31:28] {
      bins ctrl = {4'h0};                        // 控制寄存器区
      bins mem  = {[4'h1 : 4'h7]};
      bins high = {[4'h8 : 4'hF]};
    }
    cp_len : coverpoint t.delay {
      bins no_gap    = {0};
      bins short_gap = {[1:2]};
      bins long_gap  = {[3:3]};
    }
    x_rnw_region : cross cp_rnw, cp_region;      // 6 个有效组合，未裁剪也可控
  endgroup

  function new(string name = "bus_coverage", uvm_component parent = null);
    super.new(name, parent);
    cg_bus = new();                     // covergroup 必须在构造函数里 new（LRM 要求）
  endfunction

  function void write(bus_item tr);
    t = tr;
    cg_bus.sample();                    // 显式采样，不要 @(posedge clk) + iff
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COV", $sformatf("bus coverage = %0.2f%%", cg_bus.get_inst_coverage()), UVM_LOW)
  endfunction
endclass : bus_coverage
