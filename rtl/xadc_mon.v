`timescale 1ns / 1ps

// XADC in its default mode (UG480): the sequencer converts the on-chip sensors continuously, with the
// calibration applied. This module reads the results over the DRP in a loop and keeps the latest values:
//   reg 0  die temperature      T = code * 503.975 / 4096 - 273.15 degrees C
//   reg 1  VCCINT               V = code * 3 / 4096
//   reg 2  VCCAUX               V = code * 3 / 4096
//   reg 3  VCCBRAM              V = code * 3 / 4096
//   reg 4  VCCINT maximum since configuration (XADC register 21h)
//   reg 5  VCCINT minimum since configuration (XADC register 25h)
//   reg 6  number of DRP reads (a value that changes shows the loop runs)
//   reg 7  DRP requests sent again after no answer for 4096 cycles
// Codes are the 12-bit results (DO[15:4]). One conversion takes about 26 ADCCLK cycles (1 us at 25 MHz),
// so this is a slow monitor: the fast voltage sensor is the TDC.
module xadc_mon (
    input  wire        clk,               // 100 MHz, also the DRP clock
    input  wire        reset,
    input  wire [2:0]  rd_reg,
    output reg  [31:0] rd_data
);
    localparam integer N = 6;
    reg  [6:0]  addr_rom [0:N-1];
    initial begin
        addr_rom[0] = 7'h00; addr_rom[1] = 7'h01; addr_rom[2] = 7'h02;
        addr_rom[3] = 7'h06; addr_rom[4] = 7'h21; addr_rom[5] = 7'h25;
    end

    reg  [2:0]  idx   = 3'd0;
    reg         den   = 1'b0;
    reg         busy  = 1'b0;
    wire        drdy;
    wire [15:0] dout;
    reg  [11:0] val [0:N-1];
    reg  [31:0] reads = 32'h0, retries = 32'h0;
    reg  [11:0] wait_cnt = 12'h0;         // a request lost (e.g. right after reset) is sent again
    integer i;
    initial for (i = 0; i < N; i = i + 1) val[i] = 12'h0;

    always @(posedge clk) begin
        den <= 1'b0;
        if (reset) begin
            busy <= 1'b0; idx <= 3'd0;
        end else if (!busy) begin
            den  <= 1'b1;
            busy <= 1'b1;
            wait_cnt <= 12'h0;
        end else if (!drdy) begin
            wait_cnt <= wait_cnt + 1'b1;
            if (&wait_cnt) begin busy <= 1'b0; retries <= retries + 1'b1; end
        end else begin
            val[idx] <= dout[15:4];
            reads    <= reads + 1'b1;
            idx      <= (idx == N - 1) ? 3'd0 : idx + 1'b1;
            busy     <= 1'b0;
        end
    end

    always @(posedge clk)
        rd_data <= (rd_reg < N) ? {20'h0, val[rd_reg]} : (rd_reg == 3'd6) ? reads : retries;

    XADC #(
        .INIT_40 (16'h0000),              // no averaging
        .INIT_41 (16'h0000),              // SEQ = 0000: default mode (all on-chip sensors, calibrated)
        .INIT_42 (16'h0400),              // ADCCLK = DCLK / 4 = 25 MHz
        .SIM_MONITOR_FILE ("xadc_sim.txt")
    ) u_xadc (
        .DCLK (clk), .RESET (reset),
        .DADDR (addr_rom[idx]), .DEN (den), .DWE (1'b0), .DI (16'h0), .DO (dout), .DRDY (drdy),
        .CONVST (1'b0), .CONVSTCLK (1'b0),
        .VP (1'b0), .VN (1'b0), .VAUXP (16'h0), .VAUXN (16'h0),
        .ALM (), .OT (), .BUSY (), .CHANNEL (), .EOC (), .EOS (),
        .JTAGBUSY (), .JTAGLOCKED (), .JTAGMODIFIED (), .MUXADDR ());
endmodule
