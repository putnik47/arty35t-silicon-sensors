`timescale 1ns / 1ps

// Two more devices under test of the sensor, the ML-DSA building blocks of github.com/putnik47/mldsa-fpga:
//   keccak/keccak_f1600.sv  the Keccak-f[1600] permutation of SHAKE / SHA3, one round per cycle, 24 cycles
//   ntt/poly_arith.sv       the ML-DSA polynomial unit (NTT, INTT, pointwise products), one butterfly per
//                           cycle: a forward NTT is 8 layers of 128 butterflies + 5 cycles of drain, 1 065 cycles
// As in aes_victim.v, a start first sends a trigger to the TDC, then starts the unit DELAY cycles later. A
// dummy start sends the same trigger and holds busy for as long as the unit would (24 or 1 064 cycles), but
// starts nothing: reference traces with the same CPU activity.
// Registers (byte offsets, CPU clock domain):
//   0x000..0x0C4  W: Keccak state in, word i = state bits 32i+31:32i (FIPS 202 byte order, little-endian)
//                 R: Keccak state out, the same layout
//   0x400..0x7FC  R/W: polynomial RAM A, coefficient i at 0x400 + 4i (bits 22:0); only while idle
//   0x800..0xBFC  R/W: polynomial RAM B, the same
//   0x1000        W: start: bit 0 Keccak, bit 1 polynomial unit, bit 2 dummy, bits 5:4 operation of the
//                 polynomial unit (0 NTT, 1 INTT, 2 pointwise product A*B)
//                 R: bit 0 busy
module pqc_victim #(
    parameter integer DELAY = 8
) (
    input  wire        clk,
    input  wire        reset,
    input  wire        sel,                // write strobe (one cycle) in this device's window
    input  wire [12:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    output wire        trigger             // one cycle, DELAY cycles before the unit starts
);
    localparam [10:0] NTT_BUSY = 11'd1064;      // cycles of busy of a forward NTT
    localparam [10:0] KEC_BUSY = 11'd24;

    reg  [1599:0] kin = 1600'h0;
    wire [1599:0] kout;
    wire          k_busy, k_done, p_busy, p_done;
    wire [22:0]   p_rdata;

    reg  [DELAY:0] pipe = 0;
    reg  [5:0]     cmd  = 6'h0;               // the start word, held until the unit starts
    reg  [10:0]    dcnt = 11'd0;              // dummy busy

    wire is_start = sel && addr == 13'h1000;
    wire go       = pipe[DELAY];

    always @(posedge clk) begin
        pipe <= {pipe[DELAY-1:0], is_start};
        if (is_start) cmd <= wdata[5:0];
        if (sel && addr < 13'h0C8) kin[32 * addr[7:2] +: 32] <= wdata;
        if (reset)                      dcnt <= 11'd0;
        else if (go && cmd[2])          dcnt <= cmd[1] ? NTT_BUSY : KEC_BUSY;
        else if (dcnt != 0)             dcnt <= dcnt - 1'b1;
    end
    assign trigger = pipe[0];

    keccak_f1600 u_keccak (.clk (clk), .rst (reset), .start (go && cmd[0] && !cmd[2]), .state_in (kin),
                           .state_out (kout), .busy (k_busy), .done (k_done));

    // the RAM port: addresses 0x400..0xBFC, bit 11 selects RAM B; read latency 1 cycle, the bus waits one
    wire p_win = addr[12] == 1'b0 && addr[11:10] != 2'b00;
    poly_arith u_poly (.clk (clk), .rst (reset), .start (go && cmd[1] && !cmd[2]), .op (cmd[5:4]),
                       .mac_first (1'b0), .mac_last (1'b0), .busy (p_busy), .done (p_done),
                       .ext_sel (addr[11]), .ext_we (sel && p_win), .ext_addr (addr[9:2]),
                       .ext_wdata (wdata[22:0]), .ext_rdata (p_rdata));

    wire busy = k_busy | p_busy | (dcnt != 0) | (|pipe);
    always @* begin
        if (addr < 13'h0C8)       rdata = kout[32 * addr[7:2] +: 32];
        else if (p_win)           rdata = {9'h0, p_rdata};
        else if (addr == 13'h1000) rdata = {31'h0, busy};
        else                      rdata = 32'h0;
    end
endmodule
