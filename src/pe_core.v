/*
 * SPDX-License-Identifier: Apache-2.0
 *
 * pe_core: one timed-event engine (docs/isa.md, ISA v0, N_ENG = 1), with
 * the NOW counter, 14 compare units, 12 capture units, and the abort
 * detector.
 *
 * Pipeline: the memory has 1 cycle of read latency. In ST_EXEC, mem_rdata
 * is the instruction at pc. A sequential instruction reads pc + 1 in the
 * same cycle, so the next one issues at c + 1. A taken branch or JMP goes
 * through ST_FETCH (c + 2). LDM goes through ST_LDM (c + 2). STM goes
 * through ST_FETCH (c + 2). A stall does not read, so mem_rdata holds.
 *
 * Output index o (0..13): OUT0..OUT5, then IO0..IO7.
 * Input index  u (0..11): IN0..IN3, then IO0..IO7.
 */

`default_nettype none

module pe_core (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        run,        // synchronized RUN
    input  wire [11:0] in_lvl,     // synchronized input levels (S stages)
    output wire [13:0] out_lvl,
    output wire [7:0]  io_oe,
    // memory
    output wire        mem_own,    // 1: the engine uses the memory port
    output reg         mem_ren,
    output reg         mem_wen,
    output reg  [8:0]  mem_addr,
    output wire [15:0] mem_wdata,
    input  wire [15:0] mem_rdata,
    // FIFO from the host
    input  wire        fin_empty,
    input  wire [15:0] fin_head,
    output reg         fin_pop,
    // FIFO to the host
    input  wire        fout_full,
    output reg         fout_push,
    output wire [15:0] fout_data,
    // status
    output wire        running,
    output wire        halted,
    output wire [5:0]  flags,      // ILL, LATE, OVF, M, E, A
    output wire [8:0]  pc_out
);

  localparam ST_IDLE  = 3'd0;
  localparam ST_FETCH = 3'd1;
  localparam ST_EXEC  = 3'd2;
  localparam ST_LDM   = 3'd3;
  localparam ST_HALT  = 3'd4;

  localparam S = 16'd2;

`ifdef FORMAL
  reg f_past = 1'b0;
  always @(posedge clk) f_past <= 1'b1;
`endif

  // ---------------------------------------------------------------- NOW
  reg [15:0] now;
  always @(posedge clk) begin
    if (!rst_n) now <= 16'd0;
    else now <= now + 16'd1;
  end
  wire [15:0] now_p1 = now + 16'd1;
  wire [15:0] ts_now = now - S;       // bus cycle of an edge seen now

  // ---------------------------------------------------------------- state
  reg [2:0]  st;
  reg        run_q;
  reg [8:0]  pc;
  reg [15:0] rf [1:7];
  reg [23:0] tc;                      // T: 16 integer bits, 8 fraction bits
  reg [23:0] pr [0:3];                // P0..P3
  reg [15:0] cap;
  reg [2:0]  ldm_x;                   // LDM destination register
  reg f_ill, f_late, f_ovf, f_m, f_e, f_a;

  wire start = run & ~run_q;
  wire [15:0] ti = tc[23:8];          // floor(T)

  // signed differences d(a, b) = a - b
  wire [15:0] d_t_now  = ti - now;    // floor(T) - NOW
  wire [15:0] d_t_now1 = ti - now_p1; // floor(T) - (NOW + 1)
  wire [15:0] d_ts_now = ti + S - now; // floor(T) + S - NOW
  wire t_after_now   = ~d_t_now[15] & (d_t_now != 16'd0);    // T after NOW
  wire t_le_now1     = d_t_now1[15] | (d_t_now1 == 16'd0);   // T <= NOW + 1
  wire t_lt_now1     = d_t_now1[15];                         // T <  NOW + 1
  wire get_wait      = ~d_ts_now[15] & (d_ts_now != 16'd0);  // T + S after NOW
  wire get_late      = d_ts_now[15];                         // T + S before NOW

  // ---------------------------------------------------------------- decode
  wire [15:0] ir = mem_rdata;
  wire [3:0]  op = ir[15:12];
  wire        ex = (st == ST_EXEC);

  reg [2:0] xs, ys;
  always @(*) begin
    case (op)
      4'h0:                    begin xs = ir[6:4];  ys = ir[3:1]; end
      4'h2, 4'h7, 4'h8, 4'h9:  begin xs = ir[11:9]; ys = ir[8:6]; end
      4'hE:                    begin xs = ir[10:8]; ys = ir[7:5]; end
      default:                 begin xs = ir[10:8]; ys = 3'd0;    end
    endcase
  end
  wire [15:0] rx = (xs == 3'd0) ? 16'd0 : rf[xs];
  wire [15:0] ry = (ys == 3'd0) ? 16'd0 : rf[ys];

  // pin field of PIN, PUT, GET, WAITE
  wire [3:0] p      = ir[3:0];
  wire       p_out  = (p < 4'd6) | p[3];
  wire       p_in   = (p < 4'd4) | p[3];
  wire [3:0] p_oidx = p[3] ? (p - 4'd2) : p;
  wire [3:0] p_iidx = p[3] ? (p - 4'd4) : p;

  // pin in rX[3:0] for ABRT and ARM
  wire [3:0] q      = rx[3:0];
  wire       q_in   = (q < 4'd4) | q[3];
  wire [3:0] q_iidx = q[3] ? (q - 4'd4) : q;

  wire        timed = ir[11];
  wire        dfl   = ir[6];
  wire [1:0]  qq    = ir[5:4];
  wire        msb   = ir[7];
  wire [23:0] t_plus_p = tc + pr[qq];
  wire [8:0]  br_tgt   = pc + 9'd1 + {ir[7], ir[7:0]};

  // ---------------------------------------------------------------- units
  // compare units (state lives in g_cmp)
  wire [13:0] c_pend;
  wire [13:0] c_lvl;
  wire [13:0] c_oe;

  // capture units (state lives in g_cap)
  reg  [11:0]  in_q;
  wire [11:0]  k_en, k_seen, k_hit;
  wire [191:0] k_ts_f;                 // 12 x 16 timestamps
  wire [11:0]  rise = in_lvl & ~in_q;
  wire [11:0]  fall = ~in_lvl & in_q;
  wire [15:0]  k_ts_p = k_ts_f[p_iidx * 16 +: 16];
  genvar g;

  // abort setting
  reg        a_en;
  reg [1:0]  a_mode;
  reg [3:0]  a_idx;
  wire a_fire = a_en & ((a_mode == 2'd0) ? rise[a_idx] :
                        (a_mode == 2'd1) ? fall[a_idx] :
                        (rise[a_idx] | fall[a_idx]));

  // ---------------------------------------------------------------- execute
  reg        ill, stall, halt_now, taken, ldm, stm;
  reg [8:0]  tgt;
  reg        wr;
  reg [15:0] wd;
  reg        t_wr;
  reg [23:0] t_d;
  reg        p_wr;
  reg        set_late, set_ovf, set_a, set_e, clr_e, clr_flags, cap_wr;
  reg [15:0] cap_d;
  reg        c_ld, c_now;              // load a compare unit; fire at NOW + 1
  reg [3:0]  c_i;
  reg [1:0]  c_a;
  reg        k_arm, k_take;            // ARM; WAITE takes unit k_i
  reg        k_live;                   // WAITE takes the live edge
  reg [3:0]  k_i;
  reg        a_wr;

  wire [8:0] maddr = ry[8:0] + {4'd0, ir[4:0]};

  always @(*) begin
    ill = 1'b0; stall = 1'b0; halt_now = 1'b0; taken = 1'b0;
    ldm = 1'b0; stm = 1'b0; tgt = 9'd0;
    wr = 1'b0; wd = 16'd0;
    t_wr = 1'b0; t_d = tc; p_wr = 1'b0;
    set_late = 1'b0; set_ovf = 1'b0; set_a = 1'b0; set_e = 1'b0;
    clr_e = 1'b0; clr_flags = 1'b0; cap_wr = 1'b0; cap_d = 16'd0;
    c_ld = 1'b0; c_now = 1'b0; c_i = 4'd0; c_a = 2'd0;
    k_arm = 1'b0; k_take = 1'b0; k_live = 1'b0; k_i = 4'd0;
    a_wr = 1'b0;
    fin_pop = 1'b0; fout_push = 1'b0;

    case (op)
      // ------------------------------------------------------------ SYS
      4'h0: begin
        if (ir[7] | ir[0]) ill = 1'b1;
        case (ir[11:8])
          4'b0000, 4'b0001, 4'b0010, 4'b0011, 4'b0100, 4'b0111,
          4'b1100, 4'b1101, 4'b1110, 4'b1111:
            if (ir[6:1] != 6'd0) ill = 1'b1;
          4'b0101, 4'b0110:
            if (ir[3:1] != 3'd0) ill = 1'b1;
          default: ;
        endcase
        if (!ill) begin
          case (ir[11:8])
            4'b0000: ;                                        // NOP
            4'b0001: if (c_pend != 14'd0) stall = 1'b1;       // HALT
                     else halt_now = 1'b1;
            4'b0010: begin t_wr = 1'b1; t_d = {now, 8'd0}; end // TNOW
            4'b0011: begin t_wr = 1'b1; t_d = {cap, 8'd0}; end // TCAP
            4'b0100: clr_flags = 1'b1;                        // CLRF
            4'b0101: begin                                    // ABRT
              if (!q_in || rx[5:4] == 2'b11) ill = 1'b1;
              else a_wr = 1'b1;
            end
            4'b0110: begin                                    // ARM
              if (!q_in || rx[5:4] == 2'b11) ill = 1'b1;
              else begin k_arm = 1'b1; k_i = q_iidx; end
            end
            4'b0111: if (t_after_now) stall = 1'b1;           // WAITT
            4'b1000, 4'b1001, 4'b1010, 4'b1011: p_wr = 1'b1;  // LDP
            default: begin                                    // DLYP
              t_wr = 1'b1; t_d = tc + pr[ir[9:8]];
            end
          endcase
        end
      end
      // ------------------------------------------------------------ DLY
      4'h1: begin t_wr = 1'b1; t_d = {ti + {4'd0, ir[11:0]}, tc[7:0]}; end
      // ------------------------------------------------------------ DLYR
      4'h2: begin
        if (ir[8:0] != 9'd0) ill = 1'b1;
        else begin t_wr = 1'b1; t_d = {ti + rx, tc[7:0]}; end
      end
      // ------------------------------------------------------------ PIN, PUT
      4'h3, 4'h4: begin
        if (!p_out || (!dfl && qq != 2'd0)) ill = 1'b1;
        if (op == 4'h3 && (ir[8] | ir[7])) ill = 1'b1;
        if (op == 4'h3 && ir[10:9] == 2'b10 && !p[3]) ill = 1'b1; // release on OUT
        if (!ill) begin
          if (c_pend[p_oidx]) stall = 1'b1;
          else begin
            c_ld = 1'b1;
            c_i  = p_oidx;
            c_now = ~timed | t_le_now1;
            set_late = timed & t_lt_now1;
            if (op == 4'h3) c_a = ir[10:9];
            else begin
              c_a = {1'b0, msb ? rx[15] : rx[0]};
              wr  = 1'b1;
              wd  = msb ? {rx[14:0], 1'b0} : {1'b0, rx[15:1]};
            end
            if (dfl) begin t_wr = 1'b1; t_d = t_plus_p; end
          end
        end
      end
      // ------------------------------------------------------------ GET
      4'h5: begin
        if (!p_in || (!dfl && qq != 2'd0)) ill = 1'b1;
        else if (timed && get_wait) stall = 1'b1;
        else begin
          set_late = timed & get_late;
          wr = 1'b1;
          wd = msb ? {rx[14:0], in_lvl[p_iidx]} : {in_lvl[p_iidx], rx[15:1]};
          if (dfl) begin t_wr = 1'b1; t_d = t_plus_p; end
        end
      end
      // ------------------------------------------------------------ WAITE
      4'h6: begin
        if (ir[7:4] != 4'd0 || !p_in) ill = 1'b1;
        else if (!k_en[p_iidx]) ill = 1'b1;
        else if (a_fire) begin
          set_a = 1'b1; clr_e = 1'b1;
        end else if (k_seen[p_iidx] || k_hit[p_iidx]) begin
          k_i    = p_iidx;
          k_take = 1'b1;
          k_live = ~k_seen[p_iidx];
          cap_d  = k_seen[p_iidx] ? k_ts_p : ts_now;
          cap_wr = 1'b1;
          set_e  = 1'b1;
          wr     = 1'b1;
          wd     = cap_d;
          if (timed) begin t_wr = 1'b1; t_d = {cap_d, 8'd0}; end
        end else if (!t_after_now) begin
          clr_e = 1'b1;
        end else stall = 1'b1;
      end
      // ------------------------------------------------------------ LDI
      4'h7: begin
        wr = 1'b1;
        wd = ir[8] ? {ir[7:0], rx[7:0]} : {rx[15:8], ir[7:0]};
      end
      // ------------------------------------------------------------ ALU
      4'h8: begin
        if (ir[2:0] != 3'd0) ill = 1'b1;
        else begin
          wr = 1'b1;
          case (ir[5:3])
            3'd0: wd = rx + ry;
            3'd1: wd = rx - ry;
            3'd2: wd = rx & ry;
            3'd3: wd = rx | ry;
            3'd4: wd = rx ^ ry;
            3'd5: wd = rx << ry[3:0];
            3'd6: wd = rx >> ry[3:0];
            default: wd = ry;
          endcase
        end
      end
      // ------------------------------------------------------------ ADDI
      4'h9: begin wr = 1'b1; wd = rx + {{7{ir[8]}}, ir[8:0]}; end
      // ------------------------------------------------------------ BZ, BNZ
      4'hA: begin taken = ir[11] ? (rx != 16'd0) : (rx == 16'd0); tgt = br_tgt; end
      // ------------------------------------------------------------ BF
      4'hB: begin
        if (ir[8]) ill = 1'b1;
        else begin
          case (ir[11:9])
            3'd0: taken = f_e;
            3'd1: taken = ~f_e;
            3'd2: taken = f_a;
            3'd3: taken = ~f_a;
            3'd4: taken = f_late;
            3'd5: taken = f_ovf;
            3'd6: taken = fin_empty;
            default: taken = ~fin_empty;
          endcase
          tgt = br_tgt;
        end
      end
      // ------------------------------------------------------------ DJNZ
      4'hC: begin
        if (ir[11]) ill = 1'b1;
        else begin
          wr = 1'b1; wd = rx - 16'd1;
          taken = (wd != 16'd0); tgt = br_tgt;
        end
      end
      // ------------------------------------------------------------ JMP
      4'hD: begin
        if (ir[11:9] != 3'd0) ill = 1'b1;
        else begin taken = 1'b1; tgt = ir[8:0]; end
      end
      // ------------------------------------------------------------ LDM, STM
      4'hE: begin if (ir[11]) stm = 1'b1; else ldm = 1'b1; end
      // ------------------------------------------------------------ PULL, PUSH
      default: begin
        if (ir[7:0] != 8'd0) ill = 1'b1;
        else if (!ir[11]) begin
          if (fin_empty) stall = 1'b1;
          else begin fin_pop = 1'b1; wr = 1'b1; wd = fin_head; end
        end else begin
          if (fout_full) set_ovf = 1'b1;
          else fout_push = 1'b1;
        end
      end
    endcase

    // ILL cancels every effect. Outside ST_EXEC nothing executes.
    if (ill || !ex || !run) begin
      stall = 1'b0; halt_now = 1'b0; taken = 1'b0; ldm = 1'b0; stm = 1'b0;
      wr = 1'b0; t_wr = 1'b0; p_wr = 1'b0;
      set_late = 1'b0; set_ovf = 1'b0; set_a = 1'b0; set_e = 1'b0;
      clr_e = 1'b0; clr_flags = 1'b0; cap_wr = 1'b0;
      c_ld = 1'b0; k_arm = 1'b0; k_take = 1'b0; a_wr = 1'b0;
      fin_pop = 1'b0; fout_push = 1'b0;
    end
    if (stall) begin
      wr = 1'b0; t_wr = 1'b0; c_ld = 1'b0; fin_pop = 1'b0;
    end
  end

  wire ill_now = ex & run & ill;
  assign fout_data = rx;
  assign mem_wdata = rx;

  // memory port
  always @(*) begin
    mem_ren  = 1'b0;
    mem_wen  = 1'b0;
    mem_addr = pc + 9'd1;
    if (run) begin
      case (st)
        ST_FETCH: begin mem_ren = 1'b1; mem_addr = pc; end
        ST_LDM:   begin mem_ren = 1'b1; mem_addr = pc + 9'd1; end
        ST_EXEC: begin
          if (ldm)      begin mem_ren = 1'b1; mem_addr = maddr; end
          else if (stm) begin mem_wen = 1'b1; mem_addr = maddr; end
          else if (!ill_now && !stall && !halt_now && !taken) begin
            mem_ren = 1'b1; mem_addr = pc + 9'd1;
          end
        end
        default: ;
      endcase
    end
  end
  assign mem_own = run & (st == ST_FETCH || st == ST_EXEC || st == ST_LDM);

  // ---------------------------------------------------------------- engine registers
  integer i;
  always @(posedge clk) begin
    if (!rst_n) begin
      st <= ST_IDLE; run_q <= 1'b0; pc <= 9'd0; ldm_x <= 3'd0;
      for (i = 1; i < 8; i = i + 1) rf[i] <= 16'd0;
      for (i = 0; i < 4; i = i + 1) pr[i] <= 24'd0;
      tc <= 24'd0; cap <= 16'd0;
      f_ill <= 1'b0; f_late <= 1'b0; f_ovf <= 1'b0;
      f_m <= 1'b0; f_e <= 1'b0; f_a <= 1'b0;
      a_en <= 1'b0; a_mode <= 2'd0; a_idx <= 4'd0;
    end else begin
      run_q <= run;
      if (!run) begin
        st <= ST_IDLE;
      end else if (start) begin
        st <= ST_FETCH; pc <= 9'd0;
        for (i = 1; i < 8; i = i + 1) rf[i] <= 16'd0;
        for (i = 0; i < 4; i = i + 1) pr[i] <= 24'd0;
        tc <= 24'd0; cap <= 16'd0;
        f_ill <= 1'b0; f_late <= 1'b0; f_ovf <= 1'b0;
        f_m <= 1'b0; f_e <= 1'b0; f_a <= 1'b0;
        a_en <= 1'b0; a_mode <= 2'd0; a_idx <= 4'd0;
      end else begin
        if ((k_hit & k_seen & ~(k_take ? (12'd1 << k_i) : 12'd0)) != 12'd0) f_m <= 1'b1;
        case (st)
          ST_FETCH: st <= ST_EXEC;
          ST_LDM: begin
            if (ldm_x != 3'd0) rf[ldm_x] <= mem_rdata;
            pc <= pc + 9'd1;
            st <= ST_EXEC;
          end
          ST_EXEC: begin
            if (ill_now) begin
              f_ill <= 1'b1; st <= ST_HALT;
            end else if (halt_now) begin
              st <= ST_HALT;
            end else if (!stall) begin
              if (wr && xs != 3'd0) rf[xs] <= wd;
              if (t_wr) tc <= t_d;
              if (p_wr) pr[ir[9:8]] <= {rx, ry[7:0]};
              if (cap_wr) cap <= cap_d;
              if (set_late) f_late <= 1'b1;
              if (set_ovf) f_ovf <= 1'b1;
              if (set_a) f_a <= 1'b1;
              if (set_e) f_e <= 1'b1;
              if (clr_e) f_e <= 1'b0;
              if (clr_flags) begin
                f_late <= 1'b0; f_ovf <= 1'b0; f_m <= 1'b0; f_e <= 1'b0; f_a <= 1'b0;
              end
              if (a_wr) begin a_en <= rx[6]; a_mode <= rx[5:4]; a_idx <= q_iidx; end
              if (taken) begin
                pc <= tgt; st <= ST_FETCH;
              end else if (ldm) begin
                st <= ST_LDM; ldm_x <= xs;
              end else if (stm) begin
                pc <= pc + 9'd1; st <= ST_FETCH;
              end else begin
                pc <= pc + 9'd1;
              end
            end
          end
          default: ;
        endcase
      end
    end
  end

  // ---------------------------------------------------------------- compare units
  generate
    for (g = 0; g < 14; g = g + 1) begin : g_cmp
      reg [15:0] due;                  // fire cycle - 1
      reg [1:0]  act_r;
      reg        pend, lvl, oe;
      wire ld   = c_ld & (c_i == g);
      wire fire = pend & (due == now);
      wire [1:0] act = (ld & c_now) ? c_a : act_r;
      always @(posedge clk) begin
        if (!rst_n || start) begin
          pend <= 1'b0; due <= 16'd0; act_r <= 2'd0; lvl <= 1'b0; oe <= 1'b0;
        end else if (!run) begin
          pend <= 1'b0;
        end else begin
          if ((ld & c_now) | fire) begin
            case (act)
              2'b00: begin lvl <= 1'b0; oe <= 1'b1; end
              2'b01: begin lvl <= 1'b1; oe <= 1'b1; end
              2'b10: oe <= 1'b0;
              default: begin lvl <= ~lvl; oe <= 1'b1; end
            endcase
          end
          if (fire) pend <= 1'b0;
          if (ld & ~c_now) begin
            pend  <= 1'b1;
            due   <= ti - 16'd1;
            act_r <= c_a;
          end
        end
      end
      assign c_pend[g] = pend;
      assign c_lvl[g]  = lvl;
      assign c_oe[g]   = oe;
`ifdef FORMAL
      // Compare unit rules (docs/isa.md, "Compare units").
      always @(posedge clk) begin
        if (f_past && $past(rst_n) && $past(run) && !$past(start)) begin
          if ($past((ld & c_now) | fire)) begin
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
          if ($past(ld & ~c_now))
            assert (pend && due == $past(ti) - 16'd1 && act_r == $past(c_a));
          // A pending action stays until NOW = due.
          if ($past(pend & ~fire))
            assert (pend && due == $past(due) && act_r == $past(act_r));
          if ($past(fire & ~ld))
            assert (!pend);
          // A load happens only to a unit with no pending action.
          if ($past(ld))
            assert (!$past(pend));
        end
      end
`endif
    end
  endgenerate

  assign out_lvl = c_lvl;
  assign io_oe   = c_oe[13:6];

  // ---------------------------------------------------------------- capture units
  generate
    for (g = 0; g < 12; g = g + 1) begin : g_cap
      reg        en, seen;
      reg [1:0]  mode;
      reg [15:0] ts;
      wire arm  = k_arm & (k_i == g);
      wire take = k_take & (k_i == g);
      wire hit  = en & ((mode == 2'd0) ? rise[g] :
                        (mode == 2'd1) ? fall[g] : (rise[g] | fall[g]));
      always @(posedge clk) begin
        if (!rst_n || start) begin
          en <= 1'b0; seen <= 1'b0; mode <= 2'd0; ts <= 16'd0;
        end else if (arm) begin
          en <= rx[6]; mode <= rx[5:4]; seen <= 1'b0;
        end else if (hit & ~(take & k_live)) begin
          if (!seen || take) begin     // rule 2, or rule 6
            seen <= 1'b1;
            ts   <= ts_now;
          end
        end else if (take) begin       // rule 4
          seen <= 1'b0;
        end
      end
      assign k_en[g]   = en;
      assign k_seen[g] = seen;
      assign k_hit[g]  = hit;
      assign k_ts_f[g * 16 +: 16] = ts;
`ifdef FORMAL
      // Capture unit rules 1 to 6 (docs/isa.md, "Capture units").
      always @(posedge clk) begin
        if (f_past && $past(rst_n) && !$past(start)) begin
          if ($past(arm)) begin
            assert (en == $past(rx[6]) && mode == $past(rx[5:4]) && !seen);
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
    end
  endgenerate

  always @(posedge clk) begin
    if (!rst_n) in_q <= 12'd0;
    else in_q <= in_lvl;
  end

  // ---------------------------------------------------------------- status
  assign running = run & (st == ST_FETCH || st == ST_EXEC || st == ST_LDM);
  assign halted  = (st == ST_HALT);
  assign flags   = {f_ill, f_late, f_ovf, f_m, f_e, f_a};
  assign pc_out  = pc;

  wire _unused = &{c_oe[5:0], 1'b0};

`ifdef FORMAL
  // ==================================================================
  // Instruction properties (docs/isa.md). The memory is a free input:
  // mem_rdata may be any word after a read, and holds when the port does
  // not read. So each property covers every instruction word.
  // Fields come from the encoding table, not from the decode above.
  // ==================================================================
  initial assume (!rst_n);
  always @(posedge clk)
    if (f_past && !$past(mem_ren)) assume (mem_rdata == $past(mem_rdata));

  function [15:0] f_reg;
    input [2:0] i;
    f_reg = (i == 3'd0) ? 16'd0 : rf[i];
  endfunction
  function f_outpin;  // pin index names an output pin
    input [3:0] q_;
    f_outpin = (q_ <= 4'd5) || (q_ >= 4'd8);
  endfunction
  function f_inpin;   // pin index names an input pin
    input [3:0] q_;
    f_inpin = (q_ <= 4'd3) || (q_ >= 4'd8);
  endfunction
  function [3:0] f_oidx;
    input [3:0] q_;
    f_oidx = (q_ >= 4'd8) ? q_ - 4'd2 : q_;
  endfunction
  function [3:0] f_iidx;
    input [3:0] q_;
    f_iidx = (q_ >= 4'd8) ? q_ - 4'd4 : q_;
  endfunction
  // d(a, b) < 0, d(a, b) <= 0
  function f_before;
    input [15:0] a_, b_;
    reg [15:0] t_;
    begin t_ = a_ - b_; f_before = t_[15]; end
  endfunction
  function f_notafter;
    input [15:0] a_, b_;
    reg [15:0] t_;
    begin t_ = a_ - b_; f_notafter = t_[15] || (t_ == 16'd0); end
  endfunction

  wire [3:0]  f_op  = ir[15:12];
  wire [3:0]  f_sub = ir[11:8];
  wire [3:0]  f_p   = ir[3:0];
  wire [15:0] f_cfg = f_reg(ir[6:4]);           // rX of ABRT and ARM
  wire        f_run = rst_n & run & ~start & ex;

  // ILL, from P1 and the encoding table.
  reg s_ill;
  always @(*) begin
    s_ill = 1'b0;
    case (f_op)
      4'h0: begin
        if (ir[7] || ir[0]) s_ill = 1'b1;
        if (!(f_sub == 4'd5 || f_sub == 4'd6 || f_sub[3:2] == 2'b10) && ir[6:4] != 3'd0) s_ill = 1'b1;
        if (f_sub[3:2] != 2'b10 && ir[3:1] != 3'd0) s_ill = 1'b1;
        if ((f_sub == 4'd5 || f_sub == 4'd6) && (f_cfg[5:4] == 2'b11 || !f_inpin(f_cfg[3:0])))
          s_ill = 1'b1;
      end
      4'h2: if (ir[8:0] != 9'd0) s_ill = 1'b1;
      4'h3: if (ir[8] || ir[7] || (!ir[6] && ir[5:4] != 2'd0) || !f_outpin(f_p) ||
                (ir[10:9] == 2'b10 && f_p <= 4'd5)) s_ill = 1'b1;
      4'h4: if ((!ir[6] && ir[5:4] != 2'd0) || !f_outpin(f_p)) s_ill = 1'b1;
      4'h5: if ((!ir[6] && ir[5:4] != 2'd0) || !f_inpin(f_p)) s_ill = 1'b1;
      4'h6: if (ir[7:4] != 4'd0 || !f_inpin(f_p) || !k_en[f_iidx(f_p)]) s_ill = 1'b1;
      4'h8: if (ir[2:0] != 3'd0) s_ill = 1'b1;
      4'hB: if (ir[8]) s_ill = 1'b1;
      4'hC: if (ir[11]) s_ill = 1'b1;
      4'hD: if (ir[11:9] != 3'd0) s_ill = 1'b1;
      4'hF: if (ir[7:0] != 8'd0) s_ill = 1'b1;
      default: ;
    endcase
  end

  // Stall conditions, from "Cycle counts".
  wire f_edge = k_seen[f_iidx(f_p)] | k_hit[f_iidx(f_p)];
  reg f_stall;
  always @(*) begin
    f_stall = 1'b0;
    case (f_op)
      4'h0: if (f_sub == 4'd1) f_stall = (c_pend != 14'd0);
            else if (f_sub == 4'd7) f_stall = !f_notafter(ti, now);
      4'h3, 4'h4: f_stall = c_pend[f_oidx(f_p)];
      4'h5: f_stall = ir[11] && !f_notafter(ti + 16'd2, now);
      4'h6: f_stall = !a_fire && !f_edge && !f_notafter(ti, now);
      4'hF: f_stall = !ir[11] && fin_empty;
      default: ;
    endcase
  end

  always @(*) if (f_run) begin
    chk_ill:   assert (ill == s_ill);
    if (!s_ill) chk_stall: assert (stall == f_stall);
  end

  wire f_done = f_run & ~s_ill & ~f_stall;

  // Expected register write, T, next pc, and taken, from the table.
  reg        e_wr;   reg [2:0] e_x;  reg [15:0] e_v;
  reg        e_t;    reg [23:0] e_tv;
  reg        e_tk;   reg [8:0] e_tgt;
  wire [8:0]  f_rel = pc + 9'd1 + {ir[7], ir[7:0]};
  wire        f_b   = in_lvl[f_iidx(f_p)];
  wire [15:0] f_r11 = f_reg(ir[11:9]);
  wire [15:0] f_r10 = f_reg(ir[10:8]);
  wire [15:0] f_r86 = f_reg(ir[8:6]);
  wire [15:0] f_r75 = f_reg(ir[7:5]);
  wire [15:0] f_ts  = k_seen[f_iidx(f_p)] ? k_ts_f[f_iidx(f_p) * 16 +: 16] : now - 16'd2;
  always @(*) begin
    e_wr = 1'b0; e_x = 3'd0; e_v = 16'd0;
    e_t = 1'b0; e_tv = tc;
    e_tk = 1'b0; e_tgt = f_rel;
    case (f_op)
      4'h0: case (f_sub)
              4'd2: begin e_t = 1'b1; e_tv = {now, 8'd0}; end
              4'd3: begin e_t = 1'b1; e_tv = {cap, 8'd0}; end
              4'd12, 4'd13, 4'd14, 4'd15: begin e_t = 1'b1; e_tv = tc + pr[f_sub[1:0]]; end
              default: ;
            endcase
      4'h1: begin e_t = 1'b1; e_tv = {ti + {4'd0, ir[11:0]}, tc[7:0]}; end
      4'h2: begin e_t = 1'b1; e_tv = {ti + f_reg(ir[11:9]), tc[7:0]}; end
      4'h3: if (ir[6]) begin e_t = 1'b1; e_tv = tc + pr[ir[5:4]]; end
      4'h4: begin
        e_wr = 1'b1; e_x = ir[10:8];
        e_v = ir[7] ? f_r10 << 1 : f_r10 >> 1;
        if (ir[6]) begin e_t = 1'b1; e_tv = tc + pr[ir[5:4]]; end
      end
      4'h5: begin
        e_wr = 1'b1; e_x = ir[10:8];
        e_v = ir[7] ? ((f_r10 << 1) | {15'd0, f_b})
                    : ((f_r10 >> 1) | {f_b, 15'd0});
        if (ir[6]) begin e_t = 1'b1; e_tv = tc + pr[ir[5:4]]; end
      end
      4'h6: if (!a_fire && f_edge) begin
        e_wr = 1'b1; e_x = ir[10:8]; e_v = f_ts;
        if (ir[11]) begin e_t = 1'b1; e_tv = {f_ts, 8'd0}; end
      end
      4'h7: begin
        e_wr = 1'b1; e_x = ir[11:9];
        e_v = ir[8] ? {ir[7:0], f_r11[7:0]} : {f_r11[15:8], ir[7:0]};
      end
      4'h8: begin
        e_wr = 1'b1; e_x = ir[11:9];
        case (ir[5:3])
          3'd0: e_v = f_reg(ir[11:9]) + f_reg(ir[8:6]);
          3'd1: e_v = f_reg(ir[11:9]) - f_reg(ir[8:6]);
          3'd2: e_v = f_reg(ir[11:9]) & f_reg(ir[8:6]);
          3'd3: e_v = f_reg(ir[11:9]) | f_reg(ir[8:6]);
          3'd4: e_v = f_reg(ir[11:9]) ^ f_reg(ir[8:6]);
          3'd5: e_v = f_r11 << f_r86[3:0];
          3'd6: e_v = f_r11 >> f_r86[3:0];
          default: e_v = f_reg(ir[8:6]);
        endcase
      end
      4'h9: begin e_wr = 1'b1; e_x = ir[11:9]; e_v = f_reg(ir[11:9]) + {{7{ir[8]}}, ir[8:0]}; end
      4'hA: e_tk = ir[11] ? (f_reg(ir[10:8]) != 16'd0) : (f_reg(ir[10:8]) == 16'd0);
      4'hB: case (ir[11:9])
              3'd0: e_tk = f_e;       3'd1: e_tk = !f_e;
              3'd2: e_tk = f_a;       3'd3: e_tk = !f_a;
              3'd4: e_tk = f_late;    3'd5: e_tk = f_ovf;
              3'd6: e_tk = fin_empty; default: e_tk = !fin_empty;
            endcase
      4'hC: begin
        e_wr = 1'b1; e_x = ir[10:8]; e_v = f_reg(ir[10:8]) - 16'd1;
        e_tk = (f_reg(ir[10:8]) != 16'd1);
      end
      4'hD: begin e_tk = 1'b1; e_tgt = ir[8:0]; end
      4'hF: if (!ir[11]) begin e_wr = 1'b1; e_x = ir[10:8]; e_v = fin_head; end
      default: ;
    endcase
  end

  // Registered copies for the next-cycle checks.
  reg        q_done, q_wr, q_t, q_tk, q_ldm, q_stm, q_halt, q_ill, q_stall, q_fetch, q_ldm2;
  reg [2:0]  q_x, q_lx;
  reg [15:0] q_v;
  reg [23:0] q_tv, q_tc;
  reg [8:0]  q_pc, q_tgt;
  reg [15:0] q_rdata;
  always @(posedge clk) begin
    q_done  <= f_done & ~(f_op == 4'h0 && f_sub == 4'd1);
    q_halt  <= f_done & (f_op == 4'h0 && f_sub == 4'd1);
    q_ill   <= f_run & s_ill;
    q_stall <= f_run & ~s_ill & f_stall;
    q_fetch <= rst_n & run & ~start & (st == ST_FETCH);
    q_ldm2  <= rst_n & run & ~start & (st == ST_LDM);
    q_wr  <= e_wr && e_x != 3'd0;  q_x <= e_x;  q_v <= e_v;
    q_t   <= e_t;  q_tv <= e_tv;  q_tc <= tc;
    q_tk  <= e_tk; q_tgt <= e_tgt; q_pc <= pc;
    q_ldm <= (f_op == 4'hE) && !ir[11];
    q_stm <= (f_op == 4'hE) && ir[11];
    q_lx  <= ir[10:8];
    q_rdata <= mem_rdata;
  end

  always @(posedge clk) if (f_past) begin
    if (q_done) begin
      if (q_wr) chk_wr: assert (rf[q_x] == q_v);
      chk_t: assert (tc == (q_t ? q_tv : q_tc));
      // Next issue: c + 1, or c + 2 through ST_FETCH or ST_LDM.
      if (q_tk)        chk_taken: assert (st == ST_FETCH && pc == q_tgt);
      else if (q_ldm)  chk_ldm1:  assert (st == ST_LDM && pc == q_pc);
      else if (q_stm)  chk_stm1:  assert (st == ST_FETCH && pc == q_pc + 9'd1);
      else             chk_next:  assert (st == ST_EXEC && pc == q_pc + 9'd1);
    end
    if (q_halt)  chk_halt:  assert (st == ST_HALT && f_ill == $past(f_ill) && pc == q_pc);
    if (q_ill)   chk_illh:  assert (st == ST_HALT && f_ill && pc == q_pc);
    if (q_stall) chk_stall_hold: assert (st == ST_EXEC && pc == q_pc && tc == q_tc);
    if (q_fetch) chk_fetch: assert (st == ST_EXEC && pc == $past(pc));
    if (q_ldm2)  chk_ldm2:  assert (st == ST_EXEC && pc == $past(pc) + 9'd1 &&
                                  ($past(ldm_x) == 3'd0 || rf[$past(ldm_x)] == q_rdata));
  end

  // LDM and STM address rY + imm5 (wraps at 512). STM writes rX.
  always @(*) if (f_done && f_op == 4'hE) begin
    chk_maddr: assert (mem_addr == f_r75[8:0] + {4'd0, ir[4:0]});
    if (ir[11]) chk_stm: assert (mem_wen && !mem_ren && mem_wdata == f_reg(ir[10:8]));
    else        chk_ldm: assert (mem_ren && !mem_wen);
  end
  // A 1-cycle instruction reads pc + 1 in its own cycle. A stall does not read.
  always @(*) if (f_run && !s_ill) begin
    if (f_stall) chk_noread: assert (!mem_ren && !mem_wen);
  end

  // Timed actions (P5): PIN and PUT load the compare unit with fire cycle
  // max(c + L, floor(T)). LATE when floor(T) < c + L.
  always @(*) if (f_done && (f_op == 4'h3 || f_op == 4'h4)) begin
    chk_ld:   assert (c_ld && c_i == f_oidx(f_p));
    chk_cnow: assert (c_now == (!ir[11] || f_notafter(ti, now + 16'd1)));
    chk_late: assert (set_late == (ir[11] && f_before(ti, now + 16'd1)));
    if (f_op == 4'h3) chk_act: assert (c_a == ir[10:9]);
    else chk_bit: assert (c_a == {1'b0, ir[7] ? f_r10[15] : f_r10[0]});
  end
  // GET: a timed GET samples at NOW = floor(T) + S. LATE if later.
  always @(*) if (f_done && f_op == 4'h5) begin
    if (ir[11]) chk_get_late: assert (set_late == f_before(ti + 16'd2, now));
    else        chk_get_imm:  assert (!set_late);
  end
  // WAITE exits, in priority order.
  always @(*) if (f_done && f_op == 4'h6) begin
    if (a_fire)      chk_w_abort: assert (set_a && clr_e && !set_e && !wr && !cap_wr);
    else if (f_edge) chk_w_edge:  assert (set_e && cap_wr && cap_d == f_ts && k_take &&
                                        k_i == f_iidx(f_p));
    else             chk_w_tmo:   assert (clr_e && !set_e && !wr && !k_take);
  end
  // PUSH to a full FIFO sets OVF and drops the word.
  always @(*) if (f_done && f_op == 4'hF && ir[11]) begin
    chk_push: assert (fout_full ? (set_ovf && !fout_push) : (fout_push && !set_ovf));
    chk_pdat: assert (fout_data == f_reg(ir[10:8]));
  end

  // Reachability: each instruction class completes, and each exit happens.
  always @(*) begin
    cov_sys:   cover (f_done && f_op == 4'h0 && f_sub == 4'd7);
    cov_pin:   cover (f_done && f_op == 4'h3 && ir[11] && !c_now);
    cov_put:   cover (f_done && f_op == 4'h4);
    cov_get:   cover (f_done && f_op == 4'h5 && ir[11]);
    cov_wabt:  cover (f_done && f_op == 4'h6 && a_fire);
    cov_wlive: cover (f_done && f_op == 4'h6 && k_take && k_live);
    cov_wseen: cover (f_done && f_op == 4'h6 && k_take && !k_live);
    cov_wtmo:  cover (f_done && f_op == 4'h6 && !k_take && !a_fire);
    cov_tk:    cover (f_done && f_op == 4'hC && e_tk);
    cov_ldm:   cover (f_done && f_op == 4'hE && !ir[11]);
    cov_pull:  cover (f_done && f_op == 4'hF && !ir[11]);
    cov_ill:   cover (f_run && s_ill);
    cov_stall: cover (f_run && !s_ill && f_stall && f_op == 4'h3);
  end

  // NOW counts every cycle.
  always @(posedge clk) if (f_past && $past(rst_n)) chk_now: assert (now == $past(now) + 16'd1);
`endif

endmodule
