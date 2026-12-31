// bus_cfg.svh -- 每个 agent 一个配置类
// test 里 set 一次，agent 层 get 一次，然后句柄下传给 driver/monitor
class bus_cfg extends uvm_object;
  `uvm_object_utils(bus_cfg)

  virtual bus_if          vif;                 // 唯一合法的 vif 持有位置
  uvm_active_passive_enum is_active = UVM_ACTIVE;
  int unsigned            max_burst = 16;
  bit                     err_inject_en = 1'b0;   // 错误注入默认关闭
  bit                     cov_en = 1'b1;          // 覆盖率收集开关
  int unsigned            resp_timeout_ns = 1000;

  function new(string name = "bus_cfg");
    super.new(name);
  endfunction

  virtual function string convert2string();
    return $sformatf("is_active=%s max_burst=%0d err_inject=%0b",
                     is_active.name(), max_burst, err_inject_en);
  endfunction
endclass : bus_cfg
