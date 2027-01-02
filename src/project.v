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

  // Number of engines (docs/isa.md, "Engines"). At most 4.
  localparam N_ENG = 2;

  // host port
  wire [1:0]   h_eng;
  wire         h_ren, h_wen, h_push, h_pop;
  wire [8:0]   h_addr;
  wire [15:0]  h_wdata, h_push_data;
  wire         miso;
  wire [63:0]  cfg;
  wire [3:0]   e_free, e_pop_empty;
  wire [63:0]  e_rdata, e_pop_head;
  wire [127:0] e_status;
  wire [3:0]   e_running;

  pe_host host (
      .clk(clk), .rst_n(rst_n),
      .cs_n_pin(ui_in[0]), .sck_pin(ui_in[1]), .mosi_pin(ui_in[2]),
      .miso(miso),
      .mem_free_v(e_free), .eng(h_eng),
      .mem_ren(h_ren), .mem_wen(h_wen), .mem_addr(h_addr),
      .mem_wdata(h_wdata), .mem_rdata_v(e_rdata),
      .fin_push(h_push), .fin_data(h_push_data),
      .fout_pop(h_pop), .fout_head_v(e_pop_head), .fout_empty_v(e_pop_empty),
      .status_v(e_status), .cfg(cfg)
  );

  // Owner mask of output pin k (compare index): cfg[8 + 4k +: 4].
  // Run mask: cfg[3:0].
  wire [13:0] owned [0:3];
  genvar e, k;
  generate
    for (e = 0; e < 4; e = e + 1) begin : g_own
      for (k = 0; k < 14; k = k + 1) begin : g_pin
        assign owned[e][k] = cfg[8 + 4 * k + e];
      end
    end
  endgenerate

  wire [13:0] e_lvl [0:3];
  wire [13:0] e_oe  [0:3];

  // One named block per engine, so that the SRAM instance names have no
  // brackets (src/config.json MACROS): g_e0.u_eng.mem.sram, ...
  generate
    if (N_ENG > 0) begin : g_e0
      wire sel = (h_eng == 2'd0);
      pe_engine u_eng (
          .clk(clk), .rst_n(rst_n), .run(run & cfg[0]), .in_lvl(in_lvl),
          .owned(owned[0]), .out_lvl(e_lvl[0]), .out_oe(e_oe[0]),
          .h_ren(h_ren & sel), .h_wen(h_wen & sel), .h_addr(h_addr),
          .h_wdata(h_wdata), .h_rdata(e_rdata[0 +: 16]), .h_free(e_free[0]),
          .h_push(h_push & sel), .h_push_data(h_push_data),
          .h_pop(h_pop & sel), .h_pop_head(e_pop_head[0 +: 16]),
          .h_pop_empty(e_pop_empty[0]),
          .status(e_status[0 +: 32]), .running(e_running[0])
      );
    end else begin : g_x0
      assign e_lvl[0] = 14'h0;
      assign e_oe[0] = 14'h0;
      assign e_rdata[0 +: 16] = 16'h0;
      assign e_free[0] = 1'b1;
      assign e_pop_head[0 +: 16] = 16'h0;
      assign e_pop_empty[0] = 1'b1;
      assign e_status[0 +: 32] = 32'h0;
      assign e_running[0] = 1'b0;
    end
    if (N_ENG > 1) begin : g_e1
      wire sel = (h_eng == 2'd1);
      pe_engine u_eng (
          .clk(clk), .rst_n(rst_n), .run(run & cfg[1]), .in_lvl(in_lvl),
          .owned(owned[1]), .out_lvl(e_lvl[1]), .out_oe(e_oe[1]),
          .h_ren(h_ren & sel), .h_wen(h_wen & sel), .h_addr(h_addr),
          .h_wdata(h_wdata), .h_rdata(e_rdata[16 +: 16]), .h_free(e_free[1]),
          .h_push(h_push & sel), .h_push_data(h_push_data),
          .h_pop(h_pop & sel), .h_pop_head(e_pop_head[16 +: 16]),
          .h_pop_empty(e_pop_empty[1]),
          .status(e_status[32 +: 32]), .running(e_running[1])
      );
    end else begin : g_x1
      assign e_lvl[1] = 14'h0;
      assign e_oe[1] = 14'h0;
      assign e_rdata[16 +: 16] = 16'h0;
      assign e_free[1] = 1'b1;
      assign e_pop_head[16 +: 16] = 16'h0;
      assign e_pop_empty[1] = 1'b1;
      assign e_status[32 +: 32] = 32'h0;
      assign e_running[1] = 1'b0;
    end
    if (N_ENG > 2) begin : g_e2
      wire sel = (h_eng == 2'd2);
      pe_engine u_eng (
          .clk(clk), .rst_n(rst_n), .run(run & cfg[2]), .in_lvl(in_lvl),
          .owned(owned[2]), .out_lvl(e_lvl[2]), .out_oe(e_oe[2]),
          .h_ren(h_ren & sel), .h_wen(h_wen & sel), .h_addr(h_addr),
          .h_wdata(h_wdata), .h_rdata(e_rdata[32 +: 16]), .h_free(e_free[2]),
          .h_push(h_push & sel), .h_push_data(h_push_data),
          .h_pop(h_pop & sel), .h_pop_head(e_pop_head[32 +: 16]),
          .h_pop_empty(e_pop_empty[2]),
          .status(e_status[64 +: 32]), .running(e_running[2])
      );
    end else begin : g_x2
      assign e_lvl[2] = 14'h0;
      assign e_oe[2] = 14'h0;
      assign e_rdata[32 +: 16] = 16'h0;
      assign e_free[2] = 1'b1;
      assign e_pop_head[32 +: 16] = 16'h0;
      assign e_pop_empty[2] = 1'b1;
      assign e_status[64 +: 32] = 32'h0;
      assign e_running[2] = 1'b0;
    end
    if (N_ENG > 3) begin : g_e3
      wire sel = (h_eng == 2'd3);
      pe_engine u_eng (
          .clk(clk), .rst_n(rst_n), .run(run & cfg[3]), .in_lvl(in_lvl),
          .owned(owned[3]), .out_lvl(e_lvl[3]), .out_oe(e_oe[3]),
          .h_ren(h_ren & sel), .h_wen(h_wen & sel), .h_addr(h_addr),
          .h_wdata(h_wdata), .h_rdata(e_rdata[48 +: 16]), .h_free(e_free[3]),
          .h_push(h_push & sel), .h_push_data(h_push_data),
          .h_pop(h_pop & sel), .h_pop_head(e_pop_head[48 +: 16]),
          .h_pop_empty(e_pop_empty[3]),
          .status(e_status[96 +: 32]), .running(e_running[3])
      );
    end else begin : g_x3
      assign e_lvl[3] = 14'h0;
      assign e_oe[3] = 14'h0;
      assign e_rdata[48 +: 16] = 16'h0;
      assign e_free[3] = 1'b1;
      assign e_pop_head[48 +: 16] = 16'h0;
      assign e_pop_empty[3] = 1'b1;
      assign e_status[96 +: 32] = 32'h0;
      assign e_running[3] = 1'b0;
    end
  endgenerate

  // Pin resolution (docs/isa.md, "Engines"): a pin is the AND of the levels
  // its owners drive (a released owner counts as 1), and an IO pin is
  // enabled when any owner drives it. One owner: that engine's pin.
  // Several owners on an IO pin: an open-drain bus.
  // A pin with no owner is low and released.
  reg [13:0] pin_lvl, pin_oe, pin_own;
  integer i, j;
  always @(*) begin
    for (j = 0; j < 14; j = j + 1) begin
      pin_lvl[j] = 1'b1;
      pin_oe[j]  = 1'b0;
      pin_own[j] = 1'b0;
      for (i = 0; i < N_ENG; i = i + 1) begin
        if (owned[i][j]) begin
          pin_lvl[j] = pin_lvl[j] & e_lvl[i][j];   // 1 when released
          pin_oe[j]  = pin_oe[j] | e_oe[i][j];
          pin_own[j] = 1'b1;
        end
      end
      pin_lvl[j] = pin_lvl[j] & pin_own[j];
    end
  end

  wire running = |e_running;

  // outputs
  assign uo_out  = {pin_lvl[5:0], running, miso};
  assign uio_out = pin_lvl[13:6];
  assign uio_oe  = pin_oe[13:6];

  wire _unused = &{ena, pin_oe[5:0], cfg[7:4], 1'b0};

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
    chk_outs:   assert (uo_out[7:2] == pin_lvl[5:0] && uio_out == pin_lvl[13:6] &&
                        uio_oe == pin_oe[13:6]);
  end
`endif

endmodule
