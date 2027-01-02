`default_nettype none
// One engine: pe_core with its own 512 x 16 memory and its two FIFOs.
// The host port reaches the memory while the engine does not use it.

module pe_engine (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        run,        // synchronized RUN and this engine's run-mask bit
    input  wire [11:0] in_lvl,     // synchronized input levels
    input  wire [13:0] owned,      // output pins that this engine owns
    output wire [13:0] out_lvl,
    output wire [13:0] out_oe,     // OUT pins: always 1. IO pins: the unit's oe.
    // host port (valid when the host selects this engine)
    input  wire        h_ren,
    input  wire        h_wen,
    input  wire [8:0]  h_addr,
    input  wire [15:0] h_wdata,
    output wire [15:0] h_rdata,
    output wire        h_free,     // the engine does not use the memory
    input  wire        h_push,
    input  wire [15:0] h_push_data,
    input  wire        h_pop,
    output wire [15:0] h_pop_head,
    output wire        h_pop_empty,
    output wire [31:0] status,
    output wire        running
);

  wire        c_own, c_ren, c_wen;
  wire [8:0]  c_addr;
  wire [15:0] c_wdata;
  wire [15:0] mem_rdata;
  wire [7:0]  io_oe;
  wire        fin_empty, fin_full, fin_pop;
  wire [15:0] fin_head;
  wire        fout_full, fout_push;
  wire [15:0] fout_data;
  wire [2:0]  fin_count, fout_count;
  wire        halted;
  wire [5:0]  flags;
  wire [8:0]  pc;

  pe_core core (
      .clk(clk), .rst_n(rst_n), .run(run), .in_lvl(in_lvl), .owned(owned),
      .out_lvl(out_lvl), .io_oe(io_oe),
      .mem_own(c_own), .mem_ren(c_ren), .mem_wen(c_wen), .mem_addr(c_addr),
      .mem_wdata(c_wdata), .mem_rdata(mem_rdata),
      .fin_empty(fin_empty), .fin_head(fin_head), .fin_pop(fin_pop),
      .fout_full(fout_full), .fout_push(fout_push), .fout_data(fout_data),
      .running(running), .halted(halted), .flags(flags), .pc_out(pc)
  );

  pe_fifo4 fin (
      .clk(clk), .rst_n(rst_n), .push(h_push), .din(h_push_data),
      .pop(fin_pop), .head(fin_head), .count(fin_count),
      .empty(fin_empty), .full(fin_full)
  );

  pe_fifo4 fout (
      .clk(clk), .rst_n(rst_n), .push(fout_push), .din(fout_data),
      .pop(h_pop), .head(h_pop_head), .count(fout_count),
      .empty(h_pop_empty), .full(fout_full)
  );

  pe_mem mem (
      .clk  (clk),
      .ren  (c_own ? c_ren   : h_ren),
      .wen  (c_own ? c_wen   : h_wen),
      .addr (c_own ? c_addr  : h_addr),
      .wdata(c_own ? c_wdata : h_wdata),
      .rdata(mem_rdata)
  );

  assign h_rdata = mem_rdata;
  assign h_free  = ~c_own;
  assign out_oe  = {io_oe, 6'b111111};
  assign status  = {running, halted, flags, fin_count, fout_count, 2'b00, 7'd0, pc};

  wire _unused = &{fin_full, 1'b0};

endmodule
