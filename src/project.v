/*
 * SPDX-License-Identifier: Apache-2.0
 *
 * Top level: programmable protocol emulator (docs/isa.md, ISA v0).
 *
 *   ui[0..2]  LOAD_CS_N, LOAD_SCK, LOAD_MOSI   host port (pe_host)
 *   ui[3]     RUN
 *   ui[4..7]  IN0..IN3
 *   uo[0]     LOAD_MISO
 *   uo[1]     STATUS
 *   uo[2..7]  OUT0..OUT5
 *   uio       IO0..IO7
 */

`default_nettype none

module tt_um_rylanmalarchick_protoemu (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);

  // Two-flip-flop synchronizers for RUN, IN0..IN3, and IO0..IO7 (S = 2).
  reg [12:0] sync1, sync2;
  always @(posedge clk) begin
    if (!rst_n) begin
      sync1 <= 13'd0;
      sync2 <= 13'd0;
    end else begin
      sync1 <= {uio_in, ui_in[7:3]};
      sync2 <= sync1;
    end
  end
  wire        run    = sync2[0];
  wire [11:0] in_lvl = sync2[12:1];   // IN0..IN3, IO0..IO7

  // core
  wire        c_own, c_ren, c_wen;
  wire [8:0]  c_addr;
  wire [15:0] c_wdata;
  wire [15:0] mem_rdata;
  wire [13:0] out_lvl;
  wire [7:0]  io_oe;
  wire        fin_empty, fin_full, fin_push, fin_pop;
  wire [15:0] fin_head, fin_data;
  wire        fout_empty, fout_full, fout_push, fout_pop;
  wire [15:0] fout_head, fout_data;
  wire [2:0]  fin_count, fout_count;
  wire        running, halted;
  wire [5:0]  flags;
  wire [8:0]  pc;

  pe_core core (
      .clk(clk), .rst_n(rst_n), .run(run), .in_lvl(in_lvl),
      .out_lvl(out_lvl), .io_oe(io_oe),
      .mem_own(c_own), .mem_ren(c_ren), .mem_wen(c_wen), .mem_addr(c_addr),
      .mem_wdata(c_wdata), .mem_rdata(mem_rdata),
      .fin_empty(fin_empty), .fin_head(fin_head), .fin_pop(fin_pop),
      .fout_full(fout_full), .fout_push(fout_push), .fout_data(fout_data),
      .running(running), .halted(halted), .flags(flags), .pc_out(pc)
  );

  // host port
  wire        h_ren, h_wen;
  wire [8:0]  h_addr;
  wire [15:0] h_wdata;
  wire        miso;

  pe_host host (
      .clk(clk), .rst_n(rst_n),
      .cs_n_pin(ui_in[0]), .sck_pin(ui_in[1]), .mosi_pin(ui_in[2]),
      .miso(miso),
      .mem_free(~c_own), .mem_ren(h_ren), .mem_wen(h_wen), .mem_addr(h_addr),
      .mem_wdata(h_wdata), .mem_rdata(mem_rdata),
      .fin_push(fin_push), .fin_data(fin_data),
      .fout_pop(fout_pop), .fout_head(fout_head), .fout_empty(fout_empty),
      .status({running, halted, flags,
               fin_count, fout_count, 2'b00,
               7'd0, pc})
  );

  pe_fifo4 fin (
      .clk(clk), .rst_n(rst_n), .push(fin_push), .din(fin_data),
      .pop(fin_pop), .head(fin_head), .count(fin_count),
      .empty(fin_empty), .full(fin_full)
  );

  pe_fifo4 fout (
      .clk(clk), .rst_n(rst_n), .push(fout_push), .din(fout_data),
      .pop(fout_pop), .head(fout_head), .count(fout_count),
      .empty(fout_empty), .full(fout_full)
  );

  // memory
  pe_mem mem (
      .clk  (clk),
      .ren  (c_own ? c_ren   : h_ren),
      .wen  (c_own ? c_wen   : h_wen),
      .addr (c_own ? c_addr  : h_addr),
      .wdata(c_own ? c_wdata : h_wdata),
      .rdata(mem_rdata)
  );

  // outputs
  assign uo_out  = {out_lvl[5:0], running, miso};
  assign uio_out = out_lvl[13:6];
  assign uio_oe  = io_oe;

  wire _unused = &{ena, fin_full, 1'b0};

`ifdef FORMAL
  // Top-level rules (docs/isa.md, "Constants", "Host port", "Run control").
  reg f_pv1 = 1'b0, f_pv2 = 1'b0;
  always @(posedge clk) begin
    f_pv1 <= 1'b1;
    f_pv2 <= f_pv1;
  end
  initial assume (!rst_n);

  always @(posedge clk) begin
    if (f_pv2 && $past(rst_n) && $past(rst_n, 2)) begin
      // S = 2: the engine sees RUN and the input pins 2 cycles late.
      chk_sync_run: assert (run == $past(ui_in[3], 2));
      chk_sync_in:  assert (in_lvl == $past({uio_in, ui_in[7:4]}, 2));
    end
  end

  always @(*) begin
    chk_status: assert (uo_out[1] == running);
    chk_outs:   assert (uo_out[7:2] == out_lvl[5:0] && uio_out == out_lvl[13:6] &&
                        uio_oe == io_oe);
  end
`endif

endmodule
