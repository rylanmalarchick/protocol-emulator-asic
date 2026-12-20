`default_nettype none
// Capture unit (docs/isa.md, "Capture units"). One per input pin.
//
// The unit stores the timestamp of the first edge of its mode after ARM.
// WAITE takes the stored edge (take & ~live) or the live edge (take & live).
module pe_cap (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,      // RUN rising edge: clear the unit
    input  wire        arm,        // ARM writes this unit
    input  wire        take,       // WAITE takes this unit
    input  wire        live,       // WAITE takes the live edge
    input  wire        cfg_en,     // ARM value: enable
    input  wire [1:0]  cfg_mode,   // ARM value: 0 rise, 1 fall, 2 any
    input  wire        rise,       // synchronized input rose
    input  wire        fall,       // synchronized input fell
    input  wire [15:0] ts_now,     // bus cycle of an edge seen now
    output reg         en,
    output reg         seen,
    output wire        hit,
    output reg  [15:0] ts
);

  reg [1:0] mode;
  assign hit = en & ((mode == 2'd0) ? rise :
                     (mode == 2'd1) ? fall : (rise | fall));

  always @(posedge clk) begin
    if (!rst_n || start) begin
      en <= 1'b0; seen <= 1'b0; mode <= 2'd0; ts <= 16'd0;
    end else if (arm) begin
      en <= cfg_en; mode <= cfg_mode; seen <= 1'b0;
    end else if (hit & ~(take & live)) begin
      if (!seen || take) begin     // rule 2, or rule 6
        seen <= 1'b1;
        ts   <= ts_now;
      end
    end else if (take) begin       // rule 4
      seen <= 1'b0;
    end
  end

`ifdef FORMAL
  reg f_past = 1'b0;
  always @(posedge clk) f_past <= 1'b1;
  // Capture unit rules 1 to 6 (docs/isa.md, "Capture units").
  always @(posedge clk) begin
    if (f_past && $past(rst_n) && !$past(start)) begin
      if ($past(arm)) begin
        assert (en == $past(cfg_en) && mode == $past(cfg_mode) && !seen);
      end else begin
        if ($past(hit & ~seen & ~take))
          assert (seen && ts == $past(ts_now));
        if ($past(hit & seen & ~take))
          assert (seen && ts == $past(ts));
        if ($past(take & ~hit))
          assert (!seen && en == $past(en) && mode == $past(mode));
        if ($past(take & ~seen))
          assert (!seen);
        if ($past(take & seen & hit))
          assert (seen && ts == $past(ts_now));
        if ($past(~hit & ~take))
          assert (seen == $past(seen) && ts == $past(ts));
      end
    end
  end
`endif

endmodule
