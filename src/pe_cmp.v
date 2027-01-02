`default_nettype none
// Compare unit (docs/isa.md, "Compare units"). One per output pin.
//
// A load with ld_now = 1 does its action at once: the pin changes in the next
// cycle (NOW + 1). A load with ld_now = 0 stores the action and due =
// floor(T) - 1. The action fires when NOW = due, so the pin changes in cycle
// floor(T).
module pe_cmp (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,      // RUN rising edge: clear the unit
    input  wire        run,
    input  wire        ld,         // a PIN or PUT loads this unit
    input  wire        ld_now,     // do the action now (untimed, or T <= NOW + 1)
    input  wire [1:0]  act_in,     // 0 low, 1 high, 2 release, 3 toggle
    input  wire [15:0] ti,         // floor(T)
    input  wire [15:0] now,
    output reg         pend,
    output reg         lvl,
    output reg         oe,
    output reg         hi          // lvl | ~oe as a register: no glitch at the pin
);

  reg [15:0] due;                  // fire cycle - 1
  reg [1:0]  act_r;
  wire fire = pend & (due == now);
  wire [1:0] act = (ld & ld_now) ? act_in : act_r;

  always @(posedge clk) begin
    if (!rst_n || start) begin
      pend <= 1'b0; due <= 16'd0; act_r <= 2'd0; lvl <= 1'b0; oe <= 1'b0;
      hi <= 1'b1;
    end else if (!run) begin
      pend <= 1'b0;
    end else begin
      if ((ld & ld_now) | fire) begin
        case (act)
          2'b00: begin lvl <= 1'b0; oe <= 1'b1; hi <= 1'b0; end
          2'b01: begin lvl <= 1'b1; oe <= 1'b1; hi <= 1'b1; end
          2'b10: begin oe <= 1'b0; hi <= 1'b1; end
          default: begin lvl <= ~lvl; oe <= 1'b1; hi <= ~lvl; end
        endcase
      end
      if (fire) pend <= 1'b0;
      if (ld & ~ld_now) begin
        pend  <= 1'b1;
        due   <= ti - 16'd1;
        act_r <= act_in;
      end
    end
  end

`ifdef FORMAL
  reg f_past = 1'b0;
  always @(posedge clk) f_past <= 1'b1;
  // Compare unit rules (docs/isa.md, "Compare units").
  always @(posedge clk) begin
    if (f_past) chk_hi: assert (hi == (lvl | ~oe));
    if (f_past && $past(rst_n) && $past(run) && !$past(start)) begin
      if ($past((ld & ld_now) | fire)) begin
        case ($past(act))
          2'b00: assert (!lvl && oe);
          2'b01: assert (lvl && oe);
          2'b10: assert (!oe && lvl == $past(lvl));
          default: assert (lvl == !$past(lvl) && oe);
        endcase
      end else begin
        assert (lvl == $past(lvl) && oe == $past(oe));
      end
      // A deferred load fires at floor(T): due = floor(T) - 1.
      if ($past(ld & ~ld_now))
        assert (pend && due == $past(ti) - 16'd1 && act_r == $past(act_in));
      // A pending action stays until NOW = due.
      if ($past(pend & ~fire))
        assert (pend && due == $past(due) && act_r == $past(act_r));
      if ($past(fire & ~ld))
        assert (!pend);
    end
  end
`endif

endmodule
