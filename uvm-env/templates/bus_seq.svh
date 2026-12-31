// bus_seq.svh -- directed + random sequence 骨架
// 每个 sequence 注释里标 vPlan 场景号，便于覆盖率追溯
class bus_base_seq extends uvm_sequence #(bus_item);
  `uvm_object_utils(bus_base_seq)
  function new(string name = "bus_base_seq"); super.new(name); endfunction

  // 公共发送封装：显式 create → start_item → randomize → finish_item
  protected task automatic send_item(bit [31:0] a, bit [31:0] d, bit is_read);
    bus_item it = bus_item::type_id::create("it");
    start_item(it);
    if (!it.randomize() with { addr == a; wdata == d; rnw == is_read; })
      `uvm_fatal("RAND", "randomize failed")
    finish_item(it);
    get_response(rsp);                          // 需要响应时；无响应协议删掉这行
    if (rsp.err) `uvm_warning("BUS_ERR", $sformatf("err on %s", rsp.convert2string()))
  endtask
endclass

// vPlan SC-03：连续 8 笔单拍写
class bus_write_seq extends bus_base_seq;
  `uvm_object_utils(bus_write_seq)
  rand int unsigned num = 8;
  bit [31:0] base = 32'h0100_0000;

  function new(string name = "bus_write_seq"); super.new(name); endfunction

  virtual task body();
    repeat (num) begin
      bus_item req = bus_item::type_id::create("req");
      start_item(req);
      if (!req.randomize() with { rnw == 0; addr inside {[base : base + 32'h3C]}; })
        `uvm_fatal("RAND", "randomize failed")
      finish_item(req);
      get_response(rsp);
    end
  endtask : body
endclass : bus_write_seq

// vPlan SC-04：随机读写混合，绑定 coverage（rnw × len × addr_region）
class bus_random_seq extends bus_base_seq;
  `uvm_object_utils(bus_random_seq)
  rand int unsigned num = 200;
  constraint c_num { num inside {[100:400]}; }

  function new(string name = "bus_random_seq"); super.new(name); endfunction

  virtual task body();
    repeat (num) begin
      bus_item req = bus_item::type_id::create("req");
      start_item(req);
      if (!req.randomize()) `uvm_fatal("RAND", "randomize failed")
      finish_item(req);
      get_response(rsp);
    end
  endtask : body
endclass : bus_random_seq
