// bus_monitor.svh -- 只观察，只广播
// 无 driver 依赖、无比较、无 objection；MCOW：每拍新建 item 再 write
class bus_monitor extends uvm_component;
  `uvm_component_utils(bus_monitor)

  uvm_analysis_port #(bus_item) ap;

  protected bus_cfg        m_cfg;
  protected virtual bus_if m_vif;

  function new(string name = "bus_monitor", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  function void set_cfg(bus_cfg cfg);
    if (cfg == null) `uvm_fatal("NOCFG", "monitor got null cfg")
    m_cfg = cfg;
    m_vif = cfg.vif;
  endfunction

  function void build_phase(uvm_phase phase);
    // 直接继承 uvm_component：不调 super.build_phase()
    ap = new("ap", this);
  endfunction

  task run_phase(uvm_phase phase);
    bus_item t;
    forever begin
      @(m_vif.mon_cb);
      // 只在握手成功拍采样，避免空转与无效事务
      if (m_vif.mon_cb.valid === 1'b1 && m_vif.mon_cb.ready === 1'b1) begin
        t = bus_item::type_id::create("t");
        t.rnw   = m_vif.mon_cb.rnw;
        t.addr  = m_vif.mon_cb.addr;
        t.wdata = m_vif.mon_cb.wdata;
        t.rdata = m_vif.mon_cb.rdata;
        t.err   = m_vif.mon_cb.err;
        ap.write(t);                     // 1→N 广播；订阅者不得修改此对象
      end
    end
  endtask : run_phase
endclass : bus_monitor
