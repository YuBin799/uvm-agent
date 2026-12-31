// bus_env.svh -- 组合 agent / 检查 / 覆盖 / RAL
class bus_env extends uvm_env;
  `uvm_component_utils(bus_env)

  bus_agent      m_agent;
  bus_predictor  m_predictor;
  bus_comparator m_comparator;
  bus_coverage   m_coverage;
  bus_cfg        m_cfg;

  function new(string name = "bus_env", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    // 直接继承 UVM 基类：不调 super.build_phase()（会触发 auto-configuration）

    if (!uvm_config_db#(bus_cfg)::get(this, "", "cfg", m_cfg))
      `uvm_fatal("NOCFG", "bus_env: cfg not found")

    m_agent      = bus_agent::type_id::create("m_agent", this);
    m_predictor  = bus_predictor::type_id::create("m_predictor", this);
    m_comparator = bus_comparator::type_id::create("m_comparator", this);

    // agent 内部自己 get cfg；env 把同一句柄再 set 一份给它，保持单点配置
    uvm_config_db#(bus_cfg)::set(this, "m_agent", "cfg", m_cfg);

    // 覆盖率按开关创建（不在类里 new 就完全不进覆盖率数据库）
    if (m_cfg.cov_en) m_coverage = bus_coverage::type_id::create("m_coverage", this);
  endfunction : build_phase

  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);

    // monitor → predictor（产生期望）
    m_agent.m_monitor.ap.connect(m_predictor.imp);
    // predictor 的期望 → comparator.before；monitor 的实际 → comparator.after
    m_predictor.ap.connect(m_comparator.before_export);
    m_agent.m_monitor.ap.connect(m_comparator.after_export);

    if (m_coverage != null) m_agent.m_monitor.ap.connect(m_coverage.analysis_export);

    // RAL：只在顶层 env 做 set_sequencer
    // if (m_rm != null && m_rm.get_parent() == null)
    //   m_rm.default_map.set_sequencer(m_agent.m_sequencer, m_adapter);
  endfunction : connect_phase
endclass : bus_env
