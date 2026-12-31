// bus_scoreboard.svh -- predictor + comparator 分离
// predictor：产生期望事务（独立于 RTL 的行为模型）
// comparator：顺序/乱序比较，只统计与报错，不做业务判断
class bus_predictor extends uvm_component;
  `uvm_component_utils(bus_predictor)

  uvm_analysis_imp #(bus_item, bus_predictor) imp;   // 接 monitor
  uvm_analysis_port #(bus_item)               ap;    // 期望事务出口

  protected bit [31:0] mem[bit [31:0]];              // 简化参考模型：地址→数据

  function new(string name = "bus_predictor", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    // 直接继承 UVM 基类：不调 super.build_phase()（会触发 auto-configuration）
    imp = new("imp", this);
    ap  = new("ap", this);
  endfunction

  function void write(bus_item t);
    bus_item e;
    $cast(e, t.clone());                    // MCOW：必须 clone，不能改原对象
    if (t.rnw == 1'b0) begin
      e.rdata = 32'h0; e.err = 1'b0;
      mem[t.addr] = t.wdata;
    end else begin
      e.rdata = mem.exists(t.addr) ? mem[t.addr] : 32'h0;
      e.err   = 1'b0;
    end
    ap.write(e);
  endfunction : write
endclass : bus_predictor

class bus_comparator extends uvm_component;
  `uvm_component_utils(bus_comparator)

  uvm_analysis_imp_before #(bus_item, bus_comparator) before_export;
  uvm_analysis_imp_after  #(bus_item, bus_comparator) after_export;

  protected bus_item     m_before[$];
  protected bus_item     m_after[$];
  int unsigned           m_matches, m_mismatches;

  function new(string name = "bus_comparator", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    // 直接继承 UVM 基类：不调 super.build_phase()（会触发 auto-configuration）
    before_export = new("before_export", this);
    after_export  = new("after_export",  this);
  endfunction

  function void write_before(bus_item t); m_before.push_back(t); if (m_after.size())  proc(); endfunction
  function void write_after (bus_item t); m_after.push_back(t);  if (m_before.size()) proc(); endfunction

  protected function void proc();
    bus_item e = m_before.pop_front();
    bus_item a = m_after.pop_front();
    if (!e.compare(a)) begin
      m_mismatches++;
      if (m_mismatches <= 10)               // 只报前 10 条，避免洪水
        `uvm_error("SB_MISMATCH",
                   $sformatf("#%0d expected %s got %s",
                             m_mismatches, e.convert2string(), a.convert2string()))
    end else begin
      m_matches++;
    end
  endfunction : proc

  function void check_phase(uvm_phase phase);
    if (m_before.size() != 0 || m_after.size() != 0)
      `uvm_error("SB_PENDING", $sformatf("unmatched: expected=%0d actual=%0d",
                                         m_before.size(), m_after.size()))
    if (m_matches == 0)
      `uvm_error("SB_EMPTY", "no transaction compared: check monitor/ap connections")
  endfunction : check_phase

  function void report_phase(uvm_phase phase);
    `uvm_info("SB", $sformatf("matches=%0d mismatches=%0d", m_matches, m_mismatches), UVM_LOW)
  endfunction
endclass : bus_comparator
