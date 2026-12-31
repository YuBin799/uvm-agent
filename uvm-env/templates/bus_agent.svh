// bus_agent.svh -- 封装 driver/sequencer/monitor + 一份 cfg
// active：建 driver+sequencer；passive：只建 monitor
class bus_agent extends uvm_agent;
  `uvm_component_utils(bus_agent)

  bus_driver    m_driver;
  uvm_sequencer #(bus_item) m_sequencer;
  bus_monitor   m_monitor;
  bus_cfg       m_cfg;

  function new(string name = "bus_agent", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    // 直接继承 UVM 基类：不调 super.build_phase()（会触发 auto-configuration）
    // 只在 agent 层 get 一次
    if (!uvm_config_db#(bus_cfg)::get(this, "", "cfg", m_cfg))
      `uvm_fatal("NOCFG", {"bus_cfg not found for ", get_full_name()})

    m_monitor = bus_monitor::type_id::create("m_monitor", this);
    m_monitor.set_cfg(m_cfg);

    if (m_cfg.is_active == UVM_ACTIVE) begin
      m_driver    = bus_driver::type_id::create("m_driver", this);
      m_sequencer = uvm_sequencer#(bus_item)::type_id::create("m_sequencer", this);
      m_driver.set_cfg(m_cfg);
    end
  endfunction : build_phase

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    if (m_cfg.is_active == UVM_ACTIVE)
      m_driver.seq_item_port.connect(m_sequencer.seq_item_export);
  endfunction : connect_phase
endclass : bus_agent
