/*
 * SPDX-License-Identifier: Apache-2.0
 *
 * pe_fifo4: 4 x 16 FIFO. A push when full and a pop when empty do nothing.
 * head is the oldest word (0 when empty).
 */

`default_nettype none

module pe_fifo4 (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        push,
    input  wire [15:0] din,
    input  wire        pop,
    output wire [15:0] head,
    output wire [2:0]  count,
    output wire        empty,
    output wire        full
);

  reg [15:0] w0, w1, w2, w3;
  reg [1:0]  rd;
  reg [2:0]  n;

  wire do_pop  = pop & (n != 3'd0);
  wire do_push = push & (n != 3'd4);
  wire [1:0] wr = rd + n[1:0];

  always @(posedge clk) begin
    if (!rst_n) begin
      w0 <= 16'd0; w1 <= 16'd0; w2 <= 16'd0; w3 <= 16'd0;
      rd <= 2'd0;
      n  <= 3'd0;
    end else begin
      if (do_push) begin
        case (wr)
          2'd0: w0 <= din;
          2'd1: w1 <= din;
          2'd2: w2 <= din;
          default: w3 <= din;
        endcase
      end
      if (do_pop) rd <= rd + 2'd1;
      n <= n + {2'b0, do_push} - {2'b0, do_pop};
    end
  end

  reg [15:0] h;
  always @(*) begin
    case (rd)
      2'd0: h = w0;
      2'd1: h = w1;
      2'd2: h = w2;
      default: h = w3;
    endcase
  end

  assign head  = (n == 3'd0) ? 16'd0 : h;
  assign count = n;
  assign empty = (n == 3'd0);
  assign full  = (n == 3'd4);

endmodule
