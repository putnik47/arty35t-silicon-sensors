# Synthesis, implementation and bitstream in non-project mode; reports go to reports/.
# Run from the repository root:  vivado -mode batch -source build.tcl
# Needs fw/boot.hex (make -C fw boot.hex), the BRAM init file.
set part xc7a35ticsg324-1L
file mkdir build reports
read_verilog -sv third_party/mldsa-fpga/aes/aes_sbox.sv third_party/mldsa-fpga/aes/aes_core.sv
read_verilog -sv third_party/mldsa-fpga/keccak/keccak_round.sv third_party/mldsa-fpga/keccak/keccak_f1600.sv
read_verilog -sv third_party/mldsa-fpga/ntt/tdp_ram.sv third_party/mldsa-fpga/ntt/poly_arith.sv
read_verilog third_party/vexriscv/VexRiscv.v rtl/simpleuart.v rtl/ss_core.v rtl/xadc_mon.v rtl/tdc.v rtl/aes_victim.v rtl/pqc_victim.v rtl/ss_top.v
read_mem fw/boot.hex
read_mem third_party/mldsa-fpga/ntt/zetas.mem
read_xdc constraints/arty.xdc
synth_design -top ss_top -part $part -generic FIRMWARE_FILE=boot.hex
source constraints/tdc_place.tcl
opt_design
place_design
phys_opt_design
route_design
report_utilization -file reports/utilization.txt
report_utilization -hierarchical -hierarchical_depth 3 -file reports/utilization_hier.txt
report_timing_summary -file reports/timing.txt
set wns [get_property SLACK [get_timing_paths -max_paths 1 -setup]]
write_bitstream -force build/ss_top.bit
puts "BUILD_OK: build/ss_top.bit, WNS $wns ns"
