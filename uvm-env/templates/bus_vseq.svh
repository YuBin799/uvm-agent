// bus_vseq.svh -- 跨 agent 协调用的 virtual sequence
// 不推荐 virtual sequencer 容器：直接用 sequencer 句柄字段 + null 检查
class bus_vseq extends uvm_sequence #(uvm_sequence_item);
  `uvm_object_utils(bus_vseq)

  uvm_sequencer #(bus_item) bus_sqr;        // 由 test 在启动前赋值
  uvm_sequencer #(bus_item) cfg_sqr;        // 配置通道（示例：同一 item 类型）

  uvm_event cfg_done_ev;

  function new(string name = "bus_vseq"); super.new(name); endfunction

  virtual task body();
    // 书明确建议：virtual sequence 里对每个 sequencer 句柄做 null 检查
    if (bus_sqr == null || cfg_sqr == null)
      `uvm_fatal("NULLSQR", "virtual sequence sequencer handle not assigned")

    if (cfg_done_ev == null) cfg_done_ev = uvm_event_pool::get_global("cfg_done_ev");

    fork
      begin : cfg_thread
        bus_write_seq c = bus_write_seq::type_id::create("c");
        c.num = 4;
        c.start(cfg_sqr);
        cfg_done_ev.trigger();
      end
      begin : traffic_thread
        cfg_done_ev.wait_trigger();          // 同步点：用 uvm_event，不用 #delay
        bus_random_seq t = bus_random_seq::type_id::create("t");
        t.start(bus_sqr);
      end
    join
  endtask : body
endclass : bus_vseq
