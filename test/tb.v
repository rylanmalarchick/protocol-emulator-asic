`default_nettype none
`timescale 1ns / 1ps

/* This testbench just instantiates the module and makes some convenient wires
   that can be driven / tested by the cocotb test.py.
*/
module tb ();

  // Dump the signals to a FST file. You can view it with gtkwave or surfer.
  initial begin
    $dumpfile("tb.fst");
    $dumpvars(0, tb);
    #1;
  end

  // Wire up the inputs and outputs:
  reg clk;
  reg rst_n;
  reg ena;

  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  // Host port (SPI) and RUN, as separate signals for the bus models.
  reg spi_cs;
  reg spi_sclk;
  reg spi_mosi;
  reg run;
  reg [3:0] in_pins;
  wire spi_miso = uo_out[0];
  wire [7:0] ui_in = {in_pins, run, spi_mosi, spi_sclk, spi_cs};

  // IO pads: the pad level is the chip's level when uio_oe is 1, else io_ext.
  reg [7:0] io_ext;
  wire [7:0] uio_in = (uio_oe & uio_out) | (~uio_oe & io_ext);

  // Replace tt_um_example with your module name:
  tt_um_rylanmalarchick_protoemu user_project (
      .ui_in  (ui_in),    // Dedicated inputs
      .uo_out (uo_out),   // Dedicated outputs
      .uio_in (uio_in),   // IOs: Input path
      .uio_out(uio_out),  // IOs: Output path
      .uio_oe (uio_oe),   // IOs: Enable path (active high: 0=input, 1=output)
      .ena    (ena),      // enable - goes high when design is selected
      .clk    (clk),      // clock
      .rst_n  (rst_n)     // not reset
  );

endmodule
