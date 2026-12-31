// bus_test.svh -- test 基类 + 具体 test
// test 负责：override、建 cfg、取 vif、建 env、启动 sequence、控制 objection
// 结束判据：error==0 且 matches>0 且 coverage 达标（此处只断言前两项）
class bus_base_test extends uvm_test;
  `uvm_component_utils(bus_base_test)

  bus_env m_env;
  bus_cfg m_cfg;

  function new(string name = "bus_base_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    // 1) factory override 必须在建对象之前
    // bus_driver::type_id::set_type_override(err_driver::get_type());

    // 不调 super.build_phase()：直接继承 uvm_test 时它会触发 auto-configuration
    // 只有在派生自"自建基类"时才需要 super.build_phase(phase)

    // 2) 配置对象
    m_cfg = bus_cfg::type_id::create("m_cfg");
    if (!uvm_config_db#(virtual bus_if)::get(this, "", "bus_vif", m_cfg.vif))
      `uvm_fatal("NOVIF", "bus_vif not set by HDL top")
    m_cfg.is_active = UVM_ACTIVE;
    configure_cfg(m_cfg);                  // virtual 钩子，子 test 覆盖

    // 3) 一次 set，交给 env
    uvm_config_db#(bus_cfg)::set(this, "m_env*", "cfg", m_cfg);

    // 4) 建下一层
    m_env = bus_env::type_id::create("m_env", this);

    `uvm_info("BUILD", $sformatf("%s cfg: %s", get_type_name(), m_cfg.convert2string()), UVM_LOW)
  endfunction : build_phase

  virtual function void configure_cfg(bus_cfg cfg);
    // 子 test 覆盖此方法定制配置，避免复制 build_phase
  endfunction

  // ---- 耗时 phase：objection 只在这里 raise/drop ----
  task reset_phase(uvm_phase phase);
    phase.raise_objection(this, "reset sequence running");
    // reset_seq.start(m_env.m_agent.m_sequencer);
    phase.drop_objection(this, "reset sequence done");
  endtask

  task main_phase(uvm_phase phase);
    phase.raise_objection(this, "main traffic running");
    run_main_sequences();
    phase.drop_objection(this, "main traffic done");
  endtask

  virtual task run_main_sequences();
    bus_write_seq s = bus_write_seq::type_id::create("s");
    s.start(m_env.m_agent.m_sequencer);
  endtask

  function void check_phase(uvm_phase phase);
    if (m_env.m_comparator.m_matches == 0)
      `uvm_error("NO_MATCH", "no transaction compared - environment is not effective")
  endfunction

  function void report_phase(uvm_phase phase);
    uvm_report_server srv = uvm_report_server::get_server();
    int n_err = srv.get_severity_count(UVM_ERROR) + srv.get_severity_count(UVM_FATAL);
    if (n_err == 0 && m_env.m_comparator.m_matches > 0)
      `uvm_info("SENTINEL", $sformatf("UVM ALL CHECKS PASSED (errors=0, matches=%0d)",
                                      m_env.m_comparator.m_matches), UVM_LOW)
    else
      `uvm_info("SENTINEL", $sformatf("UVM CHECK FAILED: errors=%0d, matches=%0d, mismatches=%0d",
                                      n_err, m_env.m_comparator.m_matches,
                                      m_env.m_comparator.m_mismatches), UVM_LOW)
  endfunction : report_phase
endclass : bus_base_test

// ---- 具体 test：只写差异 ----
class bus_smoke_test extends bus_base_test;
  `uvm_component_utils(bus_smoke_test)
  function new(string name = "bus_smoke_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  virtual function void configure_cfg(bus_cfg cfg);
    cfg.max_burst     = 4;
    cfg.err_inject_en = 1'b0;
  endfunction

  virtual task run_main_sequences();
    bus_write_seq s = bus_write_seq::type_id::create("s");
    s.num = 4;
    s.start(m_env.m_agent.m_sequencer);
  endtask
endclass : bus_smoke_test
