`timescale 1ns / 1ps

// Arty A7-35T top level: the SoC (ss_core.v) and the experiments on its IO port.
//   0x8300_0000  XADC monitor (xadc_mon.v): temperature, VCCINT, VCCAUX, VCCBRAM
//   0x8400_0000  TDC voltage sensor and heater (tdc.v)
//   0x8500_0000  AES-256 core under test (aes_victim.v), its start triggers an armed TDC trace
//   0x8600_0000  Keccak-f[1600] and the ML-DSA NTT unit under test (pqc_victim.v), the same trigger
//   0x8FF0_0000  ID
// Every experiment answers one cycle after the request (registered read data).
module ss_top #(
    parameter FIRMWARE_FILE = "boot.hex"
) (
    input  wire       CLK100MHZ,
    output wire [3:0] led,
    output wire       uart_rxd_out,
    input  wire       uart_txd_in
);
    wire clk = CLK100MHZ;

    // reset for 16 cycles after configuration
    reg [3:0] rst_cnt = 4'h0;
    reg       reset   = 1'b1;
    always @(posedge clk) begin
        if (rst_cnt != 4'hF) rst_cnt <= rst_cnt + 1'b1;
        reset <= (rst_cnt != 4'hF);
    end

    wire        io_valid, io_we;
    wire [27:0] io_addr;
    wire [31:0] io_wdata, cycles;
    wire [3:0]  io_wstrb;
    reg         io_ready = 1'b0;
    reg  [31:0] io_rdata;

    ss_core #(.FIRMWARE_FILE(FIRMWARE_FILE)) u_core (
        .clk (clk), .reset (reset), .led (led), .uart_tx (uart_rxd_out), .uart_rx (uart_txd_in),
        .cycles (cycles),
        .io_valid (io_valid), .io_we (io_we), .io_addr (io_addr), .io_wdata (io_wdata),
        .io_wstrb (io_wstrb), .io_ready (io_ready), .io_rdata (io_rdata));

    // ---------------- experiments ----------------
    wire [7:0]  dev = io_addr[27:20];      // 0x30: XADC, 0x40: TDC, 0x50: AES, 0x60: Keccak / NTT
    wire        wr  = io_valid && io_ready && io_we;   // a write takes effect once, at the handshake
    wire [31:0] xadc_q;
    xadc_mon u_xadc (.clk (clk), .reset (reset), .rd_reg (io_addr[4:2]), .rd_data (xadc_q));

    wire [31:0] tdc_q, aes_q, pqc_q;
    wire        tdc_locked, aes_trigger, pqc_trigger;
    aes_victim u_aes (.clk (clk), .reset (reset), .sel (wr && dev == 8'h50), .addr (io_addr[7:0]),
        .wdata (io_wdata), .rdata (aes_q), .trigger (aes_trigger));
    pqc_victim u_pqc (.clk (clk), .reset (reset), .sel (wr && dev == 8'h60), .addr (io_addr[12:0]),
        .wdata (io_wdata), .rdata (pqc_q), .trigger (pqc_trigger));

    tdc u_tdc (.clk_in (CLK100MHZ), .clk (clk), .reset (reset),
        .sel (wr && dev == 8'h40), .we (1'b1), .addr (io_addr[19:0]), .wdata (io_wdata),
        .ext_start (aes_trigger | pqc_trigger), .rdata (tdc_q), .locked (tdc_locked));

    // one-cycle answer: the read data of every device is registered on io_addr
    always @(posedge clk) io_ready <= io_valid && !io_ready;
    always @* begin
        case (dev)
            8'h30:   io_rdata = xadc_q;
            8'h40:   io_rdata = tdc_q;
            8'h50:   io_rdata = aes_q;
            8'h60:   io_rdata = pqc_q;
            8'hFF:   io_rdata = 32'h5353_0001;      // ID "SS", version 1 (0x8FF0_0000)
            default: io_rdata = 32'h0;
        endcase
    end
endmodule
