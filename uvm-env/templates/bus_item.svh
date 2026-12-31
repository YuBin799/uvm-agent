// bus_item.svh -- sequence item
// 输入字段 rand（由 sequence 决定），输出字段非 rand（由 driver 回填）
class bus_item extends uvm_sequence_item;
  `uvm_object_utils(bus_item)

  // ---- 输入 ----
  rand bit [31:0]     addr;
  rand bit [31:0]     wdata;
  rand bit            rnw;          // 1 = read
  rand int unsigned   delay;        // 空闲周期数；由 driver 解释，sequence 里不写 #
  rand bit [3:0]      id;           // 乱序协议用；非乱序可删

  // ---- 输出 ----
  bit [31:0] rdata;
  bit        err;
  bit [3:0]  rid;

  // ---- 统计用（不参与 compare）----
  time         ts;                    // 事务起始时刻，由 monitor 打点
  int unsigned latency;               // 派生量：由 coverage / metric 计算

  constraint c_addr_align { addr[1:0] == 2'b00; }        // 位选，不用 %4
  constraint c_delay      { delay inside {[0:3]}; }      // inside，不用 dist

  function new(string name = "bus_item");
    super.new(name);
  endfunction

  virtual function void do_copy(uvm_object rhs);
    bus_item r;
    if (!$cast(r, rhs)) `uvm_fatal("CAST", "do_copy: type mismatch")
    super.do_copy(rhs);
    addr = r.addr; wdata = r.wdata; rnw = r.rnw; delay = r.delay; id = r.id;
    rdata = r.rdata; err = r.err; rid = r.rid;
    ts = r.ts; latency = r.latency;
  endfunction : do_copy

  virtual function bit do_compare(uvm_object rhs, uvm_comparer comparer);
    bus_item r;
    if (!$cast(r, rhs)) return 0;
    // 写事务不比较 rdata；读事务必须比较
    if (rnw == 1'b0) return ((addr == r.addr) && (wdata == r.wdata) && (err == r.err));
    return ((addr == r.addr) && (rdata == r.rdata) && (err == r.err));
  endfunction : do_compare

  virtual function string convert2string();
    return $sformatf("%s id=%0h addr=%h wdata=%h rdata=%h err=%0b%s",
                     rnw ? "RD" : "WR", id, addr, wdata, rdata, err,
                     (delay != 0) ? $sformatf(" delay=%0d", delay) : "");
  endfunction : convert2string
endclass : bus_item
