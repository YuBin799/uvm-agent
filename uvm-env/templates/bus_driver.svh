// bus_driver.svh -- 双向无流水 driver
// 只做三件事：取 item、驱动 BFM、回 item_done/rsp
// 不做检查、不做 objection、不读 DUT 内部
class bus_driver extends uvm_driver #(bus_item);
  `uvm_component_utils(bus_driver)

  protected bus_cfg        m_cfg;
  protected virtual bus_if m_vif;

  function new(string name = "bus_driver", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  function void set_cfg(bus_cfg cfg);
    if (cfg == null) `uvm_fatal("NOCFG", "driver got null cfg")
    m_cfg = cfg;
    m_vif = cfg.vif;
  endfunction

  task run_phase(uvm_phase phase);
    bus_item rsp;
    forever begin
      seq_item_port.get_next_item(req);
      rsp = bus_item::type_id::create("rsp");
      rsp.set_id_info(req);              // 缺这一步：响应会错配到别的 sequence
      drive_one(req, rsp);
      seq_item_port.item_done(rsp);      // 带参数 → sequence 侧才能 get_response()
    end
  endtask : run_phase

  // 引脚级驱动：只经 clocking block 访问接口，握手细节不泄漏给 sequence
  protected task drive_one(bus_item req, bus_item rsp);
    repeat (req.delay) @(m_vif.drv_cb);

    m_vif.drv_cb.rnw   <= req.rnw;
    m_vif.drv_cb.addr  <= req.addr;
    m_vif.drv_cb.wdata <= req.wdata;
    m_vif.drv_cb.valid <= 1'b1;

    // 等 ready，带超时（防 DUT 不响应导致挂死）
    fork : wait_ready
      @(m_vif.drv_cb iff (m_vif.drv_cb.ready === 1'b1));
      begin
        #(m_cfg.resp_timeout_ns * 1ns);
        `uvm_error("DRV_TIMEOUT", $sformatf("no ready for %s", req.convert2string()))
      end
    join_any
    disable fork;

    // 采样响应（在同一个 clocking 事件上，保证与驱动同拍语义）
    if (req.rnw) rsp.rdata = m_vif.drv_cb.rdata;
    rsp.err = m_vif.drv_cb.err;
    rsp.rid = req.id;

    m_vif.drv_cb.valid <= 1'b0;

    // 错误注入：开关来自 cfg，默认关，日志可回放
    if (m_cfg.err_inject_en && ($urandom_range(0, 99) < 5)) rsp.err = 1'b1;
  endtask : drive_one
endclass : bus_driver
