`timescale 1ns / 1ps

// The device under test of the sensor: the AES-256 core of github.com/putnik47/mldsa-fpga (aes/aes_core.sv,
// one round per cycle, 14 cycles per block), behind CPU registers. A start first sends a trigger to the TDC
// (so that an armed trace begins), then starts the core DELAY cycles later, so that the trace begins a little
// before the encryption.
// Registers (byte offsets, CPU clock domain):
//   0x00..0x1C  W: key, word 0 = key bits 255:224 (FIPS 197 byte order)
//   0x20..0x2C  W: plaintext, word 0 = bits 127:96
//   0x30        W: start; bit 1 set = dummy start (trigger and busy time as usual, but the core is not started,
//               for reference traces with the same CPU activity)
//   0x40..0x4C  R: ciphertext, word 0 = bits 127:96
//   0x50        R: bit 0 busy
module aes_victim #(
    parameter integer DELAY = 8
) (
    input  wire        clk,
    input  wire        reset,
    input  wire        sel,                // write strobe (one cycle) in this device's window
    input  wire [7:0]  addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    output wire        trigger             // one cycle, DELAY cycles before the core starts
);
    reg  [255:0] key = 256'h0;
    reg  [127:0] din = 128'h0;
    reg  [DELAY:0] pipe = 0;
    reg          dummy = 1'b0;
    reg  [3:0]   dcnt = 4'd0;                     // dummy busy: the same 14 cycles as the core
    wire         busy, done;
    wire [127:0] dout;

    always @(posedge clk) begin
        pipe <= {pipe[DELAY-1:0], sel && addr == 8'h30};
        if (sel && addr == 8'h30) dummy <= wdata[1];
        if (pipe[DELAY] && dummy) dcnt <= 4'd14;
        else if (dcnt != 0)       dcnt <= dcnt - 1'b1;
        if (sel && addr < 8'h20) key[255 - 32 * addr[4:2] -: 32] <= wdata;
        if (sel && addr >= 8'h20 && addr < 8'h30) din[127 - 32 * addr[3:2] -: 32] <= wdata;
    end
    assign trigger = pipe[0];

    aes_core u_aes (.clk (clk), .rst (reset), .key (key), .din (din), .start (pipe[DELAY] && !dummy),
                    .busy (busy), .done (done), .dout (dout));

    always @* begin
        if (addr >= 8'h40 && addr < 8'h50) rdata = dout[127 - 32 * addr[3:2] -: 32];
        else if (addr == 8'h50)            rdata = {31'h0, busy | (dcnt != 0) | (|pipe)};
        else                               rdata = 32'h0;
    end
endmodule
