// reg2bus_adapter.svh -- RAL adapter
// 只做字段映射：不依赖 VIP API，不做地址重定位，不碰时序
class reg2bus_adapter extends uvm_reg_adapter;
  `uvm_object_utils(reg2bus_adapter)

  function new(string name = "reg2bus_adapter");
    super.new(name);
    supports_byte_enable = 1'b0;
    provides_responses   = 1'b1;      // driver 会回 rsp → adapter 才能拿到读数据
  endfunction

  virtual function uvm_sequence_item reg2bus(const ref uvm_reg_bus_op rw);
    bus_item t = bus_item::type_id::create("t");
    t.rnw   = (rw.kind == UVM_READ);
    t.addr  = rw.addr;
    t.wdata = rw.data;
    return t;
  endfunction : reg2bus

  virtual function void bus2reg(uvm_sequence_item bus_item, ref uvm_reg_bus_op rw);
    bus_item t;
    if (!$cast(t, bus_item)) begin
      `uvm_fatal("ADAPTER", "bus2reg: unexpected item type")
      return;
    end
    rw.kind   = t.rnw ? UVM_READ : UVM_WRITE;
    rw.addr   = t.addr;
    rw.data   = t.rnw ? t.rdata : t.wdata;
    rw.status = t.err ? UVM_NOT_OK : UVM_IS_OK;   // 漏掉这行：RAL 认为写成功，镜像从此漂移
  endfunction : bus2reg
endclass : reg2bus_adapter
