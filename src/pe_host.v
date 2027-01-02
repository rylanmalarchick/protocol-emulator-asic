/*
 * SPDX-License-Identifier: Apache-2.0
 *
 * pe_host: the host port (docs/isa.md, "Host port"). SPI mode 0 target,
 * MSB first, oversampled by clk. Each LOAD_SCK high and low time must be
 * at least 4 cycles.
 *
 * The port reads and writes the memory when mem_free is 1 (the engine does
 * not run). It owns the write side of the FIFO from the host and the read
 * side of the FIFO to the host.
 */

`default_nettype none

module pe_host (
    input  wire        clk,
    input  wire        rst_n,
    // raw pins (asynchronous)
    input  wire        cs_n_pin,
    input  wire        sck_pin,
    input  wire        mosi_pin,
    output wire        miso,
    // memory, valid when mem_free = 1
    input  wire [3:0]  mem_free_v,  // per engine: the engine does not use its memory
    output wire [1:0]  eng,         // engine that the current frame addresses
    output reg         mem_ren,
    output reg         mem_wen,
    output reg  [8:0]  mem_addr,
    output reg  [15:0] mem_wdata,
    input  wire [63:0] mem_rdata_v, // per engine, 16 bits each
    // FIFO from the host
    output reg         fin_push,
    output reg  [15:0] fin_data,
    // FIFO to the host
    output reg         fout_pop,
    input  wire [63:0] fout_head_v,
    input  wire [3:0]  fout_empty_v,
    // status snapshot sources
    input  wire [127:0] status_v,   // per engine, 32 bits each

    output reg  [63:0] cfg          // CONFIG: owner masks and run mask
);

  localparam CMD_WRITE  = 8'h02;
  localparam CMD_READ   = 8'h03;
  localparam CMD_STATUS = 8'h05;
  localparam CMD_PUSH   = 8'h10;
  localparam CMD_POP    = 8'h11;
  localparam CMD_CONFIG = 8'h20;
  // Reset: engine 0 owns all 14 output pins and only engine 0 runs.
  localparam [63:0] CFG_RESET = {14{4'b0001}} << 8 | 64'h1;

  // Two-flip-flop synchronizers, plus one more stage on SCK for edges.
  reg [1:0] cs_s, mosi_s;
  reg [2:0] sck_s;
  always @(posedge clk) begin
    if (!rst_n) begin
      cs_s   <= 2'b11;
      sck_s  <= 3'b000;
      mosi_s <= 2'b00;
    end else begin
      cs_s   <= {cs_s[0], cs_n_pin};
      sck_s  <= {sck_s[1:0], sck_pin};
      mosi_s <= {mosi_s[0], mosi_pin};
    end
  end

  wire cs_n   = cs_s[1];
  wire mosi   = mosi_s[1];
  wire sck_up = sck_s[1] & ~sck_s[2];

  reg  [2:0]  bitn;      // bits received in the current byte
  reg  [6:0]  sh_in;     // received bits of the current byte
  reg  [7:0]  sh_out;    // MISO shift register, MSB is on the pin
  reg  [7:0]  cmd;
  reg  [2:0]  nbyte;     // completed bytes, saturates at 4
  reg         odd;       // 1 after an odd number of completed bytes
  reg  [8:0]  addr;
  reg  [7:0]  hi;        // high byte of a word in transit
  reg  [15:0] word;      // word being sent to the host
  reg         pk_ok;     // POP: word is a FIFO word, not yet taken
  reg         rd_req;    // a read request goes to the memory this cycle
  reg         rd_pend;   // read data (or 0) arrives this cycle
  reg         rd_ok;     // the memory did the read
  reg  [23:0] snap;      // STATUS bytes 1 to 3

  // Command byte: bits 7..6 select the engine, bits 5..0 are the operation.
  wire [7:0] op = {2'b00, cmd[5:0]};
  assign eng = cmd[7:6];
  wire        mem_free   = mem_free_v[eng];
  wire [15:0] mem_rdata  = mem_rdata_v[eng * 16 +: 16];
  wire [15:0] fout_head  = fout_head_v[eng * 16 +: 16];
  wire        fout_empty = fout_empty_v[eng];

  wire       byte_done = sck_up & (bitn == 3'd7);
  wire [7:0] b         = {sh_in, mosi};
  // index of the byte that completes now
  wire [2:0] n         = nbyte;

  assign miso = ~cs_n & sh_out[7];

`ifdef FORMAL
  // LOAD_MISO is 0 outside a frame (docs/isa.md, "Host port", rule 4).
  always @(*) if (cs_n) chk_miso_idle: assert (!miso);

  // POP takes a word from the FIFO only when the host has clocked the high
  // byte of that word, in the same frame (docs/isa.md, "Host port", POP).
  reg f_pv = 1'b0;
  always @(posedge clk) begin
    f_pv <= 1'b1;
    if (f_pv && fout_pop)
      chk_pop: assert ($past(rst_n && !cs_n && byte_done && op == CMD_POP
                             && nbyte != 3'd0 && !odd && pk_ok));
  end
`endif

  always @(posedge clk) begin
    if (!rst_n) begin
      bitn      <= 3'd0;
      sh_in     <= 7'd0;
      sh_out    <= 8'd0;
      cmd       <= 8'd0;
      nbyte     <= 3'd0;
      odd       <= 1'b0;
      pk_ok     <= 1'b0;
      addr      <= 9'd0;
      hi        <= 8'd0;
      word      <= 16'd0;
      rd_req    <= 1'b0;
      rd_pend   <= 1'b0;
      rd_ok     <= 1'b0;
      snap      <= 24'd0;
      mem_ren   <= 1'b0;
      mem_wen   <= 1'b0;
      mem_addr  <= 9'd0;
      mem_wdata <= 16'd0;
      fin_push  <= 1'b0;
      fin_data  <= 16'd0;
      fout_pop  <= 1'b0;
      cfg       <= CFG_RESET;
    end else begin
      mem_ren  <= 1'b0;
      mem_wen  <= 1'b0;
      fin_push <= 1'b0;
      fout_pop <= 1'b0;
      rd_req   <= 1'b0;
      rd_pend  <= rd_req;
      rd_ok    <= mem_ren;
      if (rd_pend) word <= rd_ok ? mem_rdata : 16'd0;

      if (cs_n) begin
        bitn   <= 3'd0;
        sh_out <= 8'd0;
        nbyte  <= 3'd0;
        odd    <= 1'b0;
        pk_ok  <= 1'b0;
      end else if (sck_up) begin
        bitn  <= bitn + 3'd1;
        sh_in <= b[6:0];
        if (!byte_done) begin
          sh_out <= {sh_out[6:0], 1'b0};
        end else begin
          sh_out <= 8'd0;
          odd    <= ~odd;
          if (nbyte != 3'd4) nbyte <= nbyte + 3'd1;
          if (n == 3'd0) begin
            cmd <= b;
            if (b[5:0] == CMD_STATUS[5:0]) begin
              sh_out <= status_v[b[7:6] * 32 + 24 +: 8];
              snap   <= status_v[b[7:6] * 32 +: 24];
            end
          end else begin
            case (op)
              CMD_WRITE: begin
                if (n == 3'd1) addr[8] <= b[0];
                else if (n == 3'd2) addr[7:0] <= b;
                else if (odd) hi <= b;     // bytes 3, 5, 7, ...
                else begin                 // bytes 4, 6, 8, ...
                  mem_wen   <= mem_free;
                  mem_addr  <= addr;
                  mem_wdata <= {hi, b};
                  addr      <= addr + 9'd1;
                end
              end
              CMD_READ: begin
                if (n == 3'd1) addr[8] <= b[0];
                else if (n == 3'd2) begin
                  mem_ren  <= mem_free;
                  rd_req   <= 1'b1;
                  mem_addr <= {addr[8], b};
                  addr     <= {addr[8], b};
                end else if (odd) begin    // bytes 3, 5, ...: send high byte
                  sh_out <= word[15:8];
                  addr   <= addr + 9'd1;
                end else begin             // bytes 4, 6, ...: send low byte
                  sh_out   <= word[7:0];
                  mem_ren  <= mem_free;
                  rd_req   <= 1'b1;
                  mem_addr <= addr;
                end
              end
              CMD_STATUS: begin
                if (n == 3'd1) sh_out <= snap[23:16];
                else if (n == 3'd2) sh_out <= snap[15:8];
                else if (n == 3'd3) sh_out <= snap[7:0];
              end
              CMD_PUSH: begin
                if (odd) hi <= b;          // bytes 1, 3, ...
                else begin
                  fin_push <= 1'b1;
                  fin_data <= {hi, b};
                end
              end
              CMD_POP: begin
                // Bytes 1, 3, ...: copy the head word and send its high
                // byte. Bytes 2, 4, ...: the host has the high byte, so take
                // the word from the FIFO and send the low byte. A frame that
                // ends before that leaves the word in the FIFO.
                if (odd) begin
                  sh_out <= fout_head[15:8];
                  word   <= fout_head;
                  pk_ok  <= ~fout_empty;
                end else begin
                  sh_out   <= word[7:0];
                  fout_pop <= pk_ok;
                  pk_ok    <= 1'b0;
                end
              end
              CMD_CONFIG: begin
                if (cmd[7:6] == 2'd0) cfg <= {cfg[55:0], b};
              end
              default: ;
            endcase
          end
        end
      end
    end
  end

endmodule
