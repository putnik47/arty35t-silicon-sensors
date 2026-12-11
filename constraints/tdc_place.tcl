# Fixed placement of the TDC (rtl/tdc.v), applied after synthesis by build.tcl, so that every build has
# the same sensor: the toggling flip-flop, the LUT delay line and the 32 CARRY4 with their capture flip-flops
# in one column of slices inside one clock region (SLICE_X36Y51..Y91).
set X 36
set Y0 51
set_property LOC SLICE_X${X}Y${Y0} [get_cells u_tdc/launch_reg]
set_property BEL AFF [get_cells u_tdc/launch_reg]
set nlut [llength [get_cells -hier -filter {NAME =~ u_tdc/g_lut[*].u_buf}]]
for {set i 0} {$i < $nlut} {incr i} {
    set c [get_cells "u_tdc/g_lut[$i].u_buf"]
    set_property LOC SLICE_X${X}Y[expr {$Y0 + 1 + $i}] $c
    set_property BEL A6LUT $c
}
set yc [expr {$Y0 + 1 + $nlut}]
set bels {AFF BFF CFF DFF}
for {set g 0} {$g < 32} {incr g} {
    set site SLICE_X${X}Y[expr {$yc + $g}]
    set_property LOC $site [get_cells "u_tdc/g_carry[$g].u_c4"]
    for {set b 0} {$b < 4} {incr b} {
        set c [get_cells "u_tdc/g_cap[[expr {4 * $g + $b}]].u_ff"]
        set_property LOC $site $c
        set_property BEL [lindex $bels $b] $c
    }
}
# the delay line is measured, not timed
set_false_path -from [get_cells u_tdc/launch_reg] -to [get_cells -hier -filter {NAME =~ u_tdc/g_cap[*].u_ff}]
# the CPU clock, the launch clock and the moving capture clock: every crossing goes through synchronisers
# or is static while it is read
set_clock_groups -asynchronous \
    -group [get_clocks -of_objects [get_ports CLK100MHZ]] \
    -group [get_clocks -of_objects [get_pins u_tdc/u_mmcm/CLKOUT0]] \
    -group [get_clocks -of_objects [get_pins u_tdc/u_mmcm/CLKOUT1]]
puts "TDC placed: launch X${X}Y${Y0}, $nlut LUTs, CARRY4 X${X}Y${yc}..Y[expr {$yc + 31}]"
