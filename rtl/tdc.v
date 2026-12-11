`timescale 1ns / 1ps

// On-chip voltage sensor: a time-to-digital converter (TDC) on a carry chain, sampled at 200 MHz.
//
// A flip-flop toggles every cycle of clk_s (200 MHz). Each edge runs through NLUT LUTs and then through
// 32 CARRY4 (128 taps, about 15-25 ps each); the 128 taps are captured by flip-flops on clk_c, the same
// 200 MHz with a phase that the firmware moves in steps of 1/56 of the 1 GHz VCO period (17.9 ps, MMCM fine
// phase shift). With the phase set so that the edge is in the middle of the chain, the number of taps the
// edge has passed when it is captured follows the delay of the logic, and the delay follows the supply
// voltage: a lower VCCINT makes the logic slower and the count smaller. One 8-bit count per 5 ns.
//
// The chain and its capture flip-flops are placed by build.tcl (fixed slices), so that every build has the
// same sensor. The path from the toggling flip-flop to the capture flip-flops is not timed on purpose.
//
// Registers (byte offsets in the 1 MB window of the device, CPU clock domain):
//   0x00  W: start a trace of n 32-bit words (4 samples each, n <= 4096); R: bit 0 busy, bit 1 armed,
//         bits 28:16 words done
//   0x14  W: arm a trace of n words, started by the next ext_start (the device under test)
//   0x04  W: 1 = phase step up, 2 = phase step down; R: bit 31 step in progress, bits 15:0 phase (signed steps)
//   0x08  W/R: heater: bits 3:0 enable of the 4 groups, bit 4 = always on (otherwise only in the window)
//   0x0C  W/R: heater window start (samples after the start of the trace)
//   0x10  W/R: heater window end
//   0x20..0x2C  R: the 128 raw taps of the first sample of the last trace (tap 0 in bit 0 of 0x20)
//   0x10000 + 4 i  R: trace word i: samples 4i (bits 7:0) .. 4i+3 (bits 31:24)
module tdc #(
    parameter integer NLUT = 8,
    parameter integer HEAT = 512           // flip-flops per heater group
) (
    input  wire        clk_in,             // 100 MHz from the pin, to the MMCM
    input  wire        clk,                // CPU clock (100 MHz)
    input  wire        reset,
    input  wire        sel,                // request in this device's window
    input  wire        we,
    input  wire [19:0] addr,
    input  wire [31:0] wdata,
    input  wire        ext_start,          // one cycle (clk): starts an armed trace
    output reg  [31:0] rdata,
    output wire        locked
);
    // ---------------- clocks: clk_s launches, clk_c captures (moving phase) ----------------
    wire fb, fb_buf, s_unbuf, c_unbuf, clk_s, clk_c;
    reg  psen = 1'b0, psincdec = 1'b0;
    wire psdone;
    MMCME2_ADV #(
        .CLKIN1_PERIOD (10.0), .DIVCLK_DIVIDE (1), .CLKFBOUT_MULT_F (10.0),   // VCO 1 GHz
        .CLKOUT0_DIVIDE_F (5.0),                                              // clk_s 200 MHz
        .CLKOUT1_DIVIDE (5), .CLKOUT1_USE_FINE_PS ("TRUE"),                   // clk_c 200 MHz, moving phase
        .COMPENSATION ("ZHOLD")
    ) u_mmcm (
        .CLKIN1 (clk_in), .CLKIN2 (1'b0), .CLKINSEL (1'b1), .CLKFBIN (fb_buf), .CLKFBOUT (fb),
        .CLKOUT0 (s_unbuf), .CLKOUT1 (c_unbuf),
        .CLKOUT0B (), .CLKOUT1B (), .CLKOUT2 (), .CLKOUT2B (), .CLKOUT3 (), .CLKOUT3B (),
        .CLKOUT4 (), .CLKOUT5 (), .CLKOUT6 (), .CLKFBOUTB (),
        .PSCLK (clk), .PSEN (psen), .PSINCDEC (psincdec), .PSDONE (psdone),
        .DCLK (1'b0), .DEN (1'b0), .DWE (1'b0), .DADDR (7'h0), .DI (16'h0), .DO (), .DRDY (),
        .PWRDWN (1'b0), .RST (reset), .LOCKED (locked), .CLKINSTOPPED (), .CLKFBSTOPPED ());
    BUFG u_bfb (.I (fb), .O (fb_buf));
    BUFG u_bs  (.I (s_unbuf), .O (clk_s));
    BUFG u_bc  (.I (c_unbuf), .O (clk_c));

    // ---------------- delay line ----------------
    (* DONT_TOUCH = "true" *) reg launch = 1'b0;
    always @(posedge clk_s) launch <= ~launch;

    wire [NLUT:0] ld;
    assign ld[0] = launch;
    genvar g;
    generate
        for (g = 0; g < NLUT; g = g + 1) begin : g_lut
            (* DONT_TOUCH = "true" *) LUT1 #(.INIT (2'b10)) u_buf (.I0 (ld[g]), .O (ld[g + 1]));
        end
    endgenerate

    wire [127:0] taps;
    wire [32:0]  cy;
    assign cy[0] = 1'b0;
    generate
        for (g = 0; g < 32; g = g + 1) begin : g_carry
            wire [3:0] co;
            // S = 1111: every stage propagates its carry input; the first stage takes the edge on CYINIT
            (* DONT_TOUCH = "true" *) CARRY4 u_c4 (
                .CI (g == 0 ? 1'b0 : cy[g]), .CYINIT (g == 0 ? ld[NLUT] : 1'b0),
                .DI (4'b0000), .S (4'b1111), .CO (co), .O ());
            assign cy[g + 1] = co[3];
            assign taps[4 * g +: 4] = co;
        end
    endgenerate

    wire [127:0] cap;
    generate
        for (g = 0; g < 128; g = g + 1) begin : g_cap
            (* DONT_TOUCH = "true" *) FDRE #(.INIT (1'b0)) u_ff (
                .C (clk_c), .CE (1'b1), .R (1'b0), .D (taps[g]), .Q (cap[g]));
        end
    endgenerate

    // ---------------- count: taps the new edge has reached (equal to tap 0), pipelined ----------------
    reg  [127:0] c0;
    reg  [2:0]   s1 [0:31];
    reg  [4:0]   s2 [0:7];
    reg  [6:0]   s3 [0:1];
    reg  [7:0]   cnt;
    integer k;
    always @(posedge clk_c) begin
        c0 <= cap ^ {128{~cap[0]}};
        for (k = 0; k < 32; k = k + 1) s1[k] <= c0[4*k] + c0[4*k+1] + c0[4*k+2] + c0[4*k+3];
        for (k = 0; k < 8; k = k + 1)  s2[k] <= s1[4*k] + s1[4*k+1] + s1[4*k+2] + s1[4*k+3];
        for (k = 0; k < 2; k = k + 1)  s3[k] <= s2[4*k] + s2[4*k+1] + s2[4*k+2] + s2[4*k+3];
        cnt <= (s3[0] + s3[1] > 255) ? 8'd255 : s3[0] + s3[1];
    end

    // ---------------- registers (clk) ----------------
    reg  [12:0] n_words = 13'd0;
    reg         start_tgl = 1'b0;
    reg  [4:0]  heat_cfg = 5'h0;
    reg  [15:0] heat_on = 16'h0, heat_off = 16'h0;
    reg  signed [15:0] phase = 16'sd0;
    reg         ps_busy = 1'b0;
    reg         armed = 1'b0;

    always @(posedge clk) begin
        psen <= 1'b0;
        if (psdone) ps_busy <= 1'b0;
        if (ext_start && armed) begin start_tgl <= ~start_tgl; armed <= 1'b0; end
        if (sel && we) case (addr[7:0])
            8'h00: begin n_words <= (wdata[12:0] > 13'd4096) ? 13'd4096 : wdata[12:0]; start_tgl <= ~start_tgl; end
            8'h04: if (!ps_busy && locked && (wdata[1:0] == 2'd1 || wdata[1:0] == 2'd2)) begin
                       psen <= 1'b1; psincdec <= (wdata[1:0] == 2'd1); ps_busy <= 1'b1;
                       phase <= phase + ((wdata[1:0] == 2'd1) ? 16'sd1 : -16'sd1);
                   end
            8'h14: begin n_words <= (wdata[12:0] > 13'd4096) ? 13'd4096 : wdata[12:0]; armed <= 1'b1; end
            8'h08: heat_cfg <= wdata[4:0];
            8'h0C: heat_on  <= wdata[15:0];
            8'h10: heat_off <= wdata[15:0];
            default: ;
        endcase
    end

    // ---------------- trace (clk_c): 4 samples per word into a dual-clock RAM ----------------
    (* ASYNC_REG = "TRUE" *) reg [2:0] st_s = 3'b0;      // start toggle into clk_c
    reg  [12:0] c_n = 13'd0, c_w = 13'd0;
    reg  [15:0] c_idx = 16'd0;
    reg         c_busy = 1'b0;
    reg  [1:0]  c_b = 2'd0;
    reg  [31:0] c_word = 32'h0;
    reg         c_we = 1'b0;
    reg  [11:0] c_wa = 12'd0;
    reg  [127:0] raw_first = 128'h0;
    reg  [31:0] trace [0:4095];
    always @(posedge clk_c) begin
        st_s <= {st_s[1:0], start_tgl};
        c_we <= 1'b0;
        if (st_s[2] != st_s[1]) begin
            c_n <= n_words; c_w <= 13'd0; c_idx <= 16'd0; c_b <= 2'd0; c_busy <= (n_words != 0);
            raw_first <= cap;
        end else if (c_busy) begin
            c_word[8 * c_b +: 8] <= cnt;
            c_idx <= c_idx + 1'b1;
            c_b   <= c_b + 1'b1;
            if (c_b == 2'd3) begin
                c_we <= 1'b1; c_wa <= c_w[11:0];
                c_w  <= c_w + 1'b1;
                if (c_w + 1'b1 == c_n) c_busy <= 1'b0;
            end
        end
        if (c_we) trace[c_wa] <= c_word;
    end
    wire c_heat_window = c_busy && (c_idx >= heat_on) && (c_idx < heat_off);

    // ---------------- heater (clk_s): 4 groups of HEAT toggling flip-flops ----------------
    (* ASYNC_REG = "TRUE" *) reg [1:0] hw_s = 2'b0;
    always @(posedge clk_s) hw_s <= {hw_s[0], c_heat_window};
    wire [3:0] heat_en = heat_cfg[3:0] & {4{heat_cfg[4] | hw_s[1]}};
    generate
        for (g = 0; g < 4; g = g + 1) begin : g_heat
            (* ASYNC_REG = "TRUE" *) reg en_s = 1'b0;
            (* DONT_TOUCH = "true" *) reg [HEAT-1:0] h = {HEAT{1'b0}};
            always @(posedge clk_s) begin
                en_s <= heat_en[g];
                h <= en_s ? ~h : {HEAT{1'b0}};
            end
        end
    endgenerate

    // ---------------- read (clk) ----------------
    (* ASYNC_REG = "TRUE" *) reg [1:0] busy_s = 2'b0;
    (* ASYNC_REG = "TRUE" *) reg [12:0] w_s1 = 13'd0, w_s2 = 13'd0;
    always @(posedge clk) begin
        busy_s <= {busy_s[0], c_busy};
        w_s1 <= c_w; w_s2 <= w_s1;              // progress only, read when the trace is done
    end
    reg [31:0] tq;
    always @(posedge clk) tq <= trace[addr[13:2]];
    always @* begin
        if (addr[16]) rdata = tq;
        else case (addr[7:0])
            8'h00: rdata = {3'b0, w_s2, 14'h0, armed, busy_s[1]};
            8'h04: rdata = {ps_busy, 15'h0, phase};
            8'h08: rdata = {27'h0, heat_cfg};
            8'h0C: rdata = {16'h0, heat_on};
            8'h10: rdata = {16'h0, heat_off};
            8'h20: rdata = raw_first[31:0];
            8'h24: rdata = raw_first[63:32];
            8'h28: rdata = raw_first[95:64];
            8'h2C: rdata = raw_first[127:96];
            default: rdata = 32'h0;
        endcase
    end
endmodule
