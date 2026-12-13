/*
 * SPDX-License-Identifier: Apache-2.0
 *
 * pe_mem: the one memory wrapper (AGENTS.md, RTL rule 6). 512 x 16, one
 * port, synchronous read with 1 cycle of latency. rdata holds its value in
 * a cycle with no read.
 *
 *   default          IHP RM_IHPSG13_1P_512x16_c2_bm_bist macro (ASIC, and
 *                    RTL sim with the PDK model under FUNCTIONAL)
 *   PE_MEM_BEHAV     behavioral array (formal, FPGA block RAM inference)
 */

`default_nettype none

module pe_mem (
    input  wire        clk,
    input  wire        ren,
    input  wire        wen,
    input  wire [8:0]  addr,
    input  wire [15:0] wdata,
    output wire [15:0] rdata
);

`ifdef PE_MEM_BEHAV

  reg [15:0] ram [0:511];
  reg [15:0] q;

  always @(posedge clk) begin
    if (wen) ram[addr] <= wdata;
    else if (ren) q <= ram[addr];
  end

  assign rdata = q;

`else

  RM_IHPSG13_1P_512x16_c2_bm_bist sram (
      .A_CLK      (clk),
      .A_MEN      (ren | wen),
      .A_WEN      (wen),
      .A_REN      (ren & ~wen),
      .A_ADDR     (addr),
      .A_DIN      (wdata),
      .A_DLY      (1'b1),
      .A_DOUT     (rdata),
      .A_BM       (16'hFFFF),
      .A_BIST_CLK (1'b0),
      .A_BIST_EN  (1'b0),
      .A_BIST_MEN (1'b0),
      .A_BIST_WEN (1'b0),
      .A_BIST_REN (1'b0),
      .A_BIST_ADDR(9'b0),
      .A_BIST_DIN (16'b0),
      .A_BIST_BM  (16'b0)
  );

`endif

endmodule
