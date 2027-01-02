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

  // Peer models for the firmware tests (test_fw.py). Each one idles at 1,
  // so the other tests see no change.
  reg peer_rx;                // UART line into IN0
  reg fw_miso;                // SPI target MISO into IN1
  reg i2c_sda_o, i2c_scl_o;   // I2C target: 0 pulls the line low, 1 releases
  reg ow_o;                   // 1-Wire device on IO4: 0 pulls low, 1 releases
  initial begin
    peer_rx = 1'b1;
    fw_miso = 1'b1;
    i2c_sda_o = 1'b1;
    i2c_scl_o = 1'b1;
    ow_o = 1'b1;
  end
  // The UART line changes 1 ns after the sender's event. A bit edge can fall on
  // a clock edge, and then the event order in the simulator would pick the cycle.
  wire #1 peer_rx_pad = peer_rx;
  wire [3:0] in_bus = in_pins & {2'b11, fw_miso, peer_rx_pad};
  wire [7:0] ui_in = {in_bus, run, spi_mosi, spi_sclk, spi_cs};

  // IO pads: the pad level is the chip's level when uio_oe is 1, else io_ext.
  // IO0 and IO1 are also wired-AND with the I2C target, and IO4 with the
  // 1-Wire device (pull-up when both release).
  reg [7:0] io_ext;
  wire [7:0] uio_in = ((uio_oe & uio_out) | (~uio_oe & io_ext))
                      & {3'b111, ow_o, 2'b11, i2c_scl_o, i2c_sda_o};

  // Firmware lines (sw/protoemu/firmware.py).
  wire uart_tx = uio_in[3];
  wire fw_sclk = uo_out[3];
  wire fw_mosi = uo_out[4];
  wire fw_cs = uio_in[2];
  wire i2c_sda = uio_in[0];
  wire i2c_scl = uio_in[1];
  wire ow_dq = uio_in[4];
  wire ow_chip_low = uio_oe[4] & ~uio_out[4];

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
