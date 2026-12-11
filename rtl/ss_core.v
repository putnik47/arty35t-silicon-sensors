`timescale 1ns / 1ps

// Small SoC for the silicon sensor experiments: VexRiscv + 128 KB BRAM + UART + GPIO + cycle counter, and an
// IO port to the experiments (sensors, victims) in ss_top.v. No DDR3 and no accelerators, so the builds are
// quick and most of the die is free for the structures under test.
//
// CPU: VexRiscv "standard" (RV32IM, 4 KB I-cache and D-cache, Wishbone), the same core and bus structure as
// github.com/putnik47/mldsa-fpga (board/rtl/board_core.v). Byte addresses with bit 31 set are uncached IO.
//
// Memory map (CPU clock 100 MHz):
//   0x0000_0000  BRAM 128 KB: 0x0000 UART boot loader (fw/boot.c, in the bitstream), 0x1000 application,
//                stack below 0x2_0000 (port A: iBus, port B: dBus)
//   0x8200_0000  GPIO -> LEDs
//   0x8200_0004  UART divider, 0x8200_0008 UART data (115200 baud)
//   0x8200_000C  cycle counter
//   0x8300_0000 .. 0x8FFF_FFFF  experiment port (ss_top.v): io_addr = byte address without bit 31
//   other IO addresses read as 0
module ss_core #(
    parameter FIRMWARE_FILE = "boot.hex",
    parameter integer MEM_WORDS = 32768
) (
    input  wire         clk,
    input  wire         reset,
    output wire [3:0]   led,
    output wire         uart_tx,
    input  wire         uart_rx,
    output wire [31:0]  cycles,

    // experiment port: one request per access, held until io_ready
    output wire         io_valid,
    output wire         io_we,
    output wire [27:0]  io_addr,          // byte address 0x300_0000 .. 0xFFF_FFFF
    output wire [31:0]  io_wdata,
    output wire [3:0]   io_wstrb,
    input  wire         io_ready,
    input  wire [31:0]  io_rdata
);
    localparam integer AW = $clog2(MEM_WORDS);

    // ---------------- CPU ----------------
    wire        i_cyc, i_stb, i_we;
    wire [29:0] i_adr;
    wire [31:0] i_dat_w;
    wire [3:0]  i_sel;
    wire [2:0]  i_cti;
    wire [1:0]  i_bte;
    wire        i_ack;
    wire [31:0] i_dat_r;

    wire        d_cyc, d_stb, d_we;
    wire [29:0] d_adr;
    wire [31:0] d_dat_w;
    wire [3:0]  d_sel;
    wire [2:0]  d_cti;
    wire [1:0]  d_bte;
    wire        d_ack;
    reg  [31:0] d_dat_r;

    VexRiscv u_cpu (
        .externalResetVector    (32'h0000_0000),
        .timerInterrupt         (1'b0),
        .softwareInterrupt      (1'b0),
        .externalInterruptArray (32'h0),
        .iBusWishbone_CYC (i_cyc), .iBusWishbone_STB (i_stb), .iBusWishbone_ACK (i_ack),
        .iBusWishbone_WE  (i_we),  .iBusWishbone_ADR (i_adr), .iBusWishbone_DAT_MISO (i_dat_r),
        .iBusWishbone_DAT_MOSI (i_dat_w), .iBusWishbone_SEL (i_sel), .iBusWishbone_ERR (1'b0),
        .iBusWishbone_CTI (i_cti), .iBusWishbone_BTE (i_bte),
        .dBusWishbone_CYC (d_cyc), .dBusWishbone_STB (d_stb), .dBusWishbone_ACK (d_ack),
        .dBusWishbone_WE  (d_we),  .dBusWishbone_ADR (d_adr), .dBusWishbone_DAT_MISO (d_dat_r),
        .dBusWishbone_DAT_MOSI (d_dat_w), .dBusWishbone_SEL (d_sel), .dBusWishbone_ERR (1'b0),
        .dBusWishbone_CTI (d_cti), .dBusWishbone_BTE (d_bte),
        .clk (clk), .reset (reset));

    wire d_io  = d_adr[29];
    wire d_ram = !d_io;

    // ---------------- BRAM: port A = iBus, port B = dBus ----------------
    reg [31:0] mem [0:MEM_WORDS-1];
    initial if (FIRMWARE_FILE != "") $readmemh(FIRMWARE_FILE, mem);

    reg [31:0] mem_qa, mem_qb;
    reg        i_ram_ack = 1'b0, d_ram_ack = 1'b0;
    wire i_ram_req = i_cyc && i_stb && !i_ram_ack;
    wire d_ram_req = d_cyc && d_stb && d_ram && !d_ram_ack;
    wire [3:0] b_we = (d_ram_req && d_we) ? d_sel : 4'b0;

    always @(posedge clk) begin
        mem_qa    <= mem[i_adr[AW-1:0]];
        i_ram_ack <= i_ram_req && !reset;
    end
    integer b;
    always @(posedge clk) begin
        for (b = 0; b < 4; b = b + 1)
            if (b_we[b]) mem[d_adr[AW-1:0]][b*8 +: 8] <= d_dat_w[b*8 +: 8];
        mem_qb    <= mem[d_adr[AW-1:0]];
        d_ram_ack <= d_ram_req && !reset;
    end
    assign i_ack   = i_ram_ack;
    assign i_dat_r = mem_qa;

    // ---------------- IO ----------------
    wire [31:0] io_byte  = {1'b0, d_adr[28:0], 2'b00};
    wire        io_req   = d_cyc && d_stb && d_io;
    wire [3:0]  io_wsel  = d_we ? d_sel : 4'b0;

    // GPIO, UART, cycle counter: 0x0200_0000..0x0200_000F
    wire        loc_sel = io_req && (io_byte[31:4] == 28'h020_0000);
    wire [1:0]  loc_reg = io_byte[3:2];
    reg         loc_ack = 1'b0;
    reg  [31:0] loc_q   = 32'h0;
    wire        loc_req = loc_sel && !loc_ack;

    reg  [31:0] gpio_reg  = 32'h0;
    reg  [31:0] cycle_cnt = 32'h0;
    always @(posedge clk) cycle_cnt <= cycle_cnt + 1'b1;
    assign led    = gpio_reg[3:0];
    assign cycles = cycle_cnt;

    wire [31:0] uart_div_do, uart_dat_do;
    wire        uart_dat_wait;
    wire        uart_dat_we = loc_req && loc_reg == 2'd2 &&  d_we && d_sel[0];
    wire        uart_dat_re = loc_req && loc_reg == 2'd2 && !d_we;

    simpleuart #(.DEFAULT_DIV(868)) u_uart (     // 100 MHz / 115200
        .clk (clk), .resetn (!reset), .ser_tx (uart_tx), .ser_rx (uart_rx),
        .reg_div_we ((loc_req && loc_reg == 2'd1 && d_we) ? d_sel : 4'b0),
        .reg_div_di (d_dat_w), .reg_div_do (uart_div_do),
        .reg_dat_we (uart_dat_we), .reg_dat_re (uart_dat_re),
        .reg_dat_di (d_dat_w), .reg_dat_do (uart_dat_do), .reg_dat_wait (uart_dat_wait));

    always @(posedge clk) begin
        loc_ack <= 1'b0;
        if (reset) gpio_reg <= 32'h0;
        else if (loc_req) case (loc_reg)
            2'd0: begin
                if (d_we) for (b = 0; b < 4; b = b + 1)
                    if (d_sel[b]) gpio_reg[b*8 +: 8] <= d_dat_w[b*8 +: 8];
                loc_q <= gpio_reg; loc_ack <= 1'b1;
            end
            2'd1: begin loc_q <= uart_div_do; loc_ack <= 1'b1; end
            2'd2: if (!(uart_dat_we && uart_dat_wait)) begin loc_q <= uart_dat_do; loc_ack <= 1'b1; end
            2'd3: begin loc_q <= cycle_cnt; loc_ack <= 1'b1; end
        endcase
    end

    // experiment port: 0x0300_0000..0x0FFF_FFFF
    wire exp_sel = io_req && (io_byte[31:24] >= 8'h03) && (io_byte[31:28] == 4'h0);
    reg  exp_done = 1'b0;                         // one cycle after io_ready, so a request is not repeated
    always @(posedge clk) exp_done <= io_valid && io_ready;
    assign io_valid = exp_sel && !exp_done;
    assign io_we    = d_we;
    assign io_addr  = io_byte[27:0];
    assign io_wdata = d_dat_w;
    assign io_wstrb = io_wsel;
    reg        exp_ack = 1'b0;
    reg [31:0] exp_q   = 32'h0;
    always @(posedge clk) begin
        exp_ack <= io_valid && io_ready;
        if (io_valid && io_ready) exp_q <= io_rdata;
    end

    // IO addresses with no device answer 0 instead of hanging the core
    reg nul_ack = 1'b0;
    always @(posedge clk)
        nul_ack <= io_req && !loc_sel && !exp_sel && !nul_ack;

    // ---------------- dBus response ----------------
    assign d_ack = d_ram_ack || loc_ack || exp_ack || nul_ack;
    always @* begin
        if      (loc_ack) d_dat_r = loc_q;
        else if (exp_ack) d_dat_r = exp_q;
        else if (nul_ack) d_dat_r = 32'h0;
        else              d_dat_r = mem_qb;
    end
endmodule
