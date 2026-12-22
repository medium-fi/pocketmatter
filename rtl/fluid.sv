// One directed pair per active clock. X is Q6.8, Y and Z are Q5.8, velocity is
// signed with eight fractional bits. The linked list freezes the entire
// source snapshot before the density and force sweeps.
// The two workers share an immutable grid. Each writes one parity of
// the new state. The grid and both pressure banks switch from a build port
// and read port to two independent read ports at the sweep barrier.
module fluid (
    input wire clk, reset, go, seed_frame,
    input wire [2:0] scene,
    input wire signed [5:0] tilt, side,
    input wire lift, jet,
    input wire [12:0] read_id,
    output wire [70:0] sample_data,
    output wire busy,
    output reg done,
    output wire [3:0] foam,
    input wire flight, projecting,
    output wire [38:0] marble,
    output reg present,
    input wire grab, buoyant,
    input wire signed [5:0] hand_x, hand_z,
    output wire [97:0] acoustics,
    output reg knock
);

  // The marble has one pose per solver step. While the particle grid is
  // being built, read the target and integrate each axis in parallel.
  reg [38:0] track[0:255], target;
  initial $readmemh("marble.hex", track);
  reg [7:0] orbit;
  reg [4:0] move_pipe;

  // Count water in a thin shell around the ball. Combine the
  // previous step's two partial sums before starting the next sweep.
  wire [12:0] wet[0:1];
  wire signed [23:0] impulse[0:1][0:2];
  reg [13:0] displaced;
  always @(posedge clk) displaced <= wet[0] + wet[1];
  wire floating0 = buoyant && displaced >= 8;
  wire signed [6:0] support = displaced >= 240 ? 30 : displaced[7:3];

  always @(posedge clk) begin
    target <= track[orbit];
    move_pipe <= reset ? 0 : {move_pipe[3:0], go && !seed_frame};
    if (reset || (go && seed_frame)) begin
      orbit <= 224;
      present <= !reset && scene == 2;
    end else begin
      if (go && flight && !grab) orbit <= orbit == 223 ? 0 : orbit == 255 ? 112 : orbit + 1'b1;
      if (move_pipe[4] && (flight || grab)) present <= 1;
    end
  end

  wire signed [12:0] ball_x = marble[38:26] - 3584;
  wire signed [12:0] ball_z = marble[12:0] - 3174;
  wire [12:0] ball_radius;
  radial_distance #(.W(13)) rim(clk, ball_x, ball_z, ball_radius);
  wire rim_wall = scene == 2 && ball_radius >= 1920;

  // A hard landing of the hand-thrown sphere, once per step. The
  // guided path may touch the floor but never triggers this impact.
  genvar axis;
  generate
    for (axis = 0; axis < 3; axis = axis + 1) begin : ball_axis
      localparam integer SHIFT = (2 - axis) * 13;
      localparam signed [14:0] HOME = axis == 0 ? 3584 : axis == 1 ? 5632 : 2048;
      localparam signed [14:0] HIGH = axis == 0 ? 6144 : axis == 1 ? 4096 : 3072;
      reg signed [14:0] q, origin, position, desired;
      reg signed [9:0] v, velocity, next_v;
      reg signed [24:0] flow;
      always @(posedge clk) flow <= impulse[0][axis] + impulse[1][axis];
      reg signed [15:0] drift;
      always @(posedge clk) drift <= (flow + 512) >>> 10;
      wire signed [9:0] drag = (v + 4) >>> 3;
      wire signed [7:0] water_force = drift > 18 ? 18 : drift < -18 ? -18 : drift;
      reg signed [8:0] current;
      always @(posedge clk) current <= water_force - drag;
      wire signed [8:0] reaction = !floating0 ? 0 : current +
          (axis == 1 ? (lift ? -support : support) : 0);
      wire signed [5:0] hand = axis == 0 ? hand_x : hand_z;
      wire signed [12:0] offset = axis == 0 ? ball_x : ball_z;
      wire signed [7:0] inward = -(offset >>> 5);
      wire signed [7:0] push = rim_wall ? inward : axis == 0 ? tilt : side;
      wire outward = rim_wall && hand != 0 && hand[5] == offset[12];
      wire signed [14:0] goal = $signed({2'b0, target[SHIFT +: 13]});
      localparam signed [14:0] CARRY = 4096;
      localparam signed [14:0] DROP = axis == 0 ? 4384 : axis == 1 ? 3880 : 2950;
      wire signed [14:0] top = scene == 2 ? (axis == 2 ? 5340 : axis == 1 ? 4850 : HIGH)
                              : axis == 1 && origin > CARRY ? 5632 : HIGH;
      assign marble[SHIFT +: 13] = q[12:0];
      if (axis == 1) begin : floor_contact
        always @(posedge clk) begin
          if (reset || go)
            knock <= 0;
          else if (move_pipe[4])
            knock <= present && !grab && !flight && position < 1024 && next_v < -56;
        end
      end
      always @(posedge clk) begin
        if (reset || (go && seed_frame)) begin
          q <= scene == 2 ? DROP : HOME;
          v <= 0;
        end
        if (move_pipe[0]) begin
          origin <= present ? q : HOME;
          if (grab)
            velocity <= axis == 1 ? (q < CARRY - 112 ? 112 :
                                   q > CARRY + 112 ? -112 : CARRY - q) : outward ? inward : hand * 8;
          else if (axis == 1)
            velocity <= v + (lift ? 12 : -10) + reaction;
          else
            velocity <= v + push + (v > 0 ? -1 : v < 0 ? 1 : 0) + reaction;
        end
        if (move_pipe[1]) begin
          if (axis == 1)
            next_v <= velocity > 128 ? 128 : velocity < -128 ? -128 : velocity;
          else
            next_v <= velocity > 96 ? 96 : velocity < -96 ? -96 : velocity;
          desired <= goal - origin;
        end
        if (move_pipe[2]) begin
          if (flight && !grab)
            position <= !present ? goal
                                 : origin + (desired > 112    ? 112
                                             : desired < -112 ? -112
                                                              : desired);
          else
            position <= origin + next_v;
        end
        if (move_pipe[4]) begin
          if (flight && !grab) begin
            q <= position;
            v <= 0;
          end else if (grab || present) begin
            q <= position < 1024 ? 1024 : position > top ? top : position;
            if (position < 1024 || position > top)
              v <= grab || (next_v < 24 && next_v > -24) ? 0 : (-next_v) / 2;
            else
              v <= next_v;
          end
        end
      end
    end
  endgenerate

  // One frozen snapshot. The lanes build in lockstep, then independently
  // walk the same tables. Only lane zero drives head and link writes.
  // Both lookup addresses are reads. A single dual-port ROM suffices.
  wire [9:0] kernel_at[0:1];
  reg [47:0] lut[0:1023];
  reg [44:0] kernels[0:1];
  initial $readmemh("kernel.hex", lut);

  always @(posedge clk) begin
    kernels[0] <= lut[kernel_at[0]][44:0];
    kernels[1] <= lut[kernel_at[1]][44:0];
  end

  wire [1:0] head_we, node_we, head_en;
  wire [12:0] head_at[0:1];
  wire [13:0] new_head[0:1], first[0:1];
  wire [12:0] node_at[0:1];
  wire [84:0] new_node[0:1], record[0:1];
  wire [11:0] own_at[0:1], other_at[0:1];
  wire [5:0] own_p[0:1], other_p[0:1];
  shared_table #(.BITS(14), .AB(13)) heads(clk, head_we[0], new_head[0], head_en[0], head_at[0],
      first[0], head_en[1], head_at[1], first[1]);
  shared_table #(.BITS(85), .AB(13)) nodes(clk, node_we[0], new_node[0], 1'b1, node_at[0],
      record[0], 1'b1, node_at[1], record[1]);

  wire [3:0] froth[0:1];
  wire [70:0] old[0:1], display_data[0:1];
  wire [1:0] working, barrier, pwrite;

  wire [5:0] press[0:1];
  wire [90:0] sounds[0:1];
  genvar band;
  generate
    for (band = 0; band < 7; band = band + 1) begin : combine
      assign acoustics[band * 14 +: 14] = sounds[0][band * 13 +: 13] + sounds[1][band * 13 +: 13];
    end
  endgenerate

  reg upper, was_busy;
  assign busy = |working;
  assign sample_data = display_data[upper];
  assign foam = froth[upper];

  always @(posedge clk) begin
    upper <= read_id[0];
    was_busy <= !reset && busy;
    done <= !reset && was_busy && !busy;
  end
  genvar lane;
  generate
    for (lane = 0; lane < 2; lane = lane + 1) begin : worker
      shared_table #(.BITS(6), .AB(12)) pressure(clk, pwrite[lane], press[lane], 1'b1,
          own_at[lane], own_p[lane], 1'b1, other_at[1 - lane], other_p[1 - lane]);
      fluid_lane #(.ODD(lane)) engine(clk, reset, go, seed_frame, scene, tilt, side, lift, jet,
          read_id[12:1], old[lane], old[1 - lane], display_data[lane], working[lane],
          barrier[lane], (&barrier) && !projecting, kernel_at[lane], kernels[lane], pwrite[lane],
          press[lane], own_at[lane], other_at[lane], own_p[lane], other_p[lane], head_we[lane],
          head_en[lane], head_at[lane], new_head[lane], first[lane], node_we[lane], node_at[lane],
          new_node[lane], record[lane], froth[lane], marble, present,
          sounds[lane], wet[lane], impulse[lane]);
    end
  endgenerate
endmodule

module fluid_lane #(parameter bit ODD = 0) (
    input wire clk, reset, go, seed_frame,
    input wire [2:0] scene,
    input wire signed [5:0] tilt, side,
    input wire lift, jet,
    input wire [11:0] read_id,
    output wire [70:0] sample_data,
    input wire [70:0] peer,
    output wire [70:0] display_data,
    output reg busy,
    output wire waiting,
    input wire resume_pair,
    output wire [9:0] kernel_at,
    input wire [44:0] kernels,
    output wire pwrite,
    output wire [5:0] pres,
    output wire [11:0] own_at, other_at,
    input wire [5:0] own_p, other_p,
    output wire head_we, head_en,
    output wire [12:0] head_at,
    output wire [13:0] new_head,
    input wire [13:0] first,
    output wire node_we,
    output wire [12:0] node_at,
    output wire [84:0] new_node,
    input wire [84:0] record,
    output wire [3:0] foam,
    input wire [38:0] marble,
    input wire present,
    output wire [90:0] sounds,
    output reg [12:0] wet,
    output reg signed [23:0] impulse[0:2]
);
  localparam WAITING = 0, SEED = 1, CLEAR = 2, GET = 3, FETCH = 4, INSERT = 5, OWN = 6, LOAD = 7,
             FIRST = 8, CHAIN = 9, DRAIN = 10, FINISH = 11, STORE = 12, BARRIER = 13;
  reg [3:0] state;
  reg [11:0] i, source;
  reg parity;
  wire [12:0] id = {i, ODD};
  wire [70:0] building = parity == ODD ? p : peer;
  reg [12:0] cursor;
  reg [4:0] phase;
  reg sweep;
  wire [70:0] p;
  reg [5:0] pi0;
  reg [12:0] other;
  wire [5:0] pj = other[0] == ODD ? own_p : other_p;
  reg [70:0] center;
  wire [13:0] cx, rx;
  wire [12:0] cy, cz, ry, rz;
  wire signed [9:0] vx, vy, vz, ux, uy, uz;
  wire sand, grain;
  assign {sand, cx, cy, cz, vx, vy, vz} = center;
  assign {grain, rx, ry, rz, ux, uy, uz} = record[70:0];
  assign sample_data = p;

  // Repack the same 8192 heads per scene. Splitting cells vertically
  // shortens dense chains in the tank (35 x 23 x 10). The wider basin
  // uses the extra address space for depth instead (35 x 12 x 16).
  reg basin;
  localparam integer STRIDE = 232;
  function automatic [12:0] grid_address(input [5:0] x, input [4:0] y, input [3:0] z);
    reg [7:0] row_offset;
    begin
      row_offset = basin ? {y[3:0], 4'b0} : {y, 3'b0} + {y, 1'b0};
      // 232 = 256 - 16 - 8, leaving two spare heads per tank slice.
      grid_address = {x, 8'b0} - {x, 4'b0} - {x, 3'b0} + row_offset + z;
    end
  endfunction

  wire [4:0] build_y = basin ? building[55:52] : building[55:51];
  wire [4:0] cell_y = basin ? p[55:52] : p[55:51];
  wire [12:0] insert_cell = grid_address(building[69:64], build_y, building[42:39]);
  reg [5:0] ax;
  reg [4:0] ay;
  reg [4:0] az;
  reg [2:0] ix, iy;
  reg [1:0] iz;
  wire [13:0] nextptr = record[84:71];
  wire active = state == CHAIN;

  // Conservative sphere versus cell rejection. Y spans 256 or 512.
  // The interaction radius is 512. Round the minimum distance DOWN
  // to units of 16 before squaring.
  function automatic [9:0] sq5(input [4:0] v);
    // A five-input truth table frees the multiplier sites for the solver.
    case (v)
      5'd0: sq5 = 10'd0;
      5'd1: sq5 = 10'd1;
      5'd2: sq5 = 10'd4;
      5'd3: sq5 = 10'd9;
      5'd4: sq5 = 10'd16;
      5'd5: sq5 = 10'd25;
      5'd6: sq5 = 10'd36;
      5'd7: sq5 = 10'd49;
      5'd8: sq5 = 10'd64;
      5'd9: sq5 = 10'd81;
      5'd10: sq5 = 10'd100;
      5'd11: sq5 = 10'd121;
      5'd12: sq5 = 10'd144;
      5'd13: sq5 = 10'd169;
      5'd14: sq5 = 10'd196;
      5'd15: sq5 = 10'd225;
      5'd16: sq5 = 10'd256;
      5'd17: sq5 = 10'd289;
      5'd18: sq5 = 10'd324;
      5'd19: sq5 = 10'd361;
      5'd20: sq5 = 10'd400;
      5'd21: sq5 = 10'd441;
      5'd22: sq5 = 10'd484;
      5'd23: sq5 = 10'd529;
      5'd24: sq5 = 10'd576;
      5'd25: sq5 = 10'd625;
      5'd26: sq5 = 10'd676;
      5'd27: sq5 = 10'd729;
      5'd28: sq5 = 10'd784;
      5'd29: sq5 = 10'd841;
      5'd30: sq5 = 10'd900;
      5'd31: sq5 = 10'd961;
    endcase
  endfunction

  // Search for nonempty cells ahead of the two force pipelines.
  // At most one accepted head is in flight beyond the 14-entry limit.
  // Visit the center first, then offsets -1,+1,-2,+2 along each split axis.
  reg [9:0] bx[0:4], by[0:4], bz[0:2];
  reg [12:0] scan_at;
  reg [12:0] queue[0:15];
  reg [3:0] put, get;
  reg exhausted, accept0;
  wire [3:0] depth = put - get;
  wire search = state == FIRST || state == FINISH || active;
  wire issue = search && !exhausted && depth < 14;
  wire [11:0] distance2 = bx[ix] + by[iy] + bz[iz];
  wire advance = !active || nextptr[13];
  wire [13:0] ptr = advance ? {get == put, queue[get]} : nextptr;
  wire lastrow = iy == (basin ? 2 : 4);
  wire lastcell = ix == 4 && lastrow && iz == 2;

  always @(posedge clk) begin
    accept0 <= issue && ax < 35 && (basin ? ay < 12 && az < 16 : ay < 23 && az < 10) &&
               distance2 < (sweep ? 983 : 900);
    if (state == LOAD) begin
      put <= 0;
      get <= 0;
      exhausted <= 0;
      accept0 <= 0;
      ix <= 0;
      iy <= 0;
      iz <= 0;
      ax <= p[69:64];
      ay <= cell_y;
      az <= p[42:39];
      scan_at <= grid_address(p[69:64], cell_y, p[42:39]);
      bx[0] <= 0;
      bx[1] <= sq5({1'b0, p[63:60]});
      bx[2] <= sq5({1'b0, ~p[63:60]});
      bx[3] <= sq5({1'b1, p[63:60]});
      bx[4] <= sq5({1'b1, ~p[63:60]});
      by[0] <= 0;
      by[1] <= sq5({basin && p[51], p[50:47]});
      by[2] <= sq5({basin && !p[51], ~p[50:47]});
      by[3] <= sq5({1'b1, p[50:47]});
      by[4] <= sq5({1'b1, ~p[50:47]});
      bz[0] <= 0;
      bz[1] <= sq5(p[38:34]);
      bz[2] <= sq5(~p[38:34]);
    end else begin
      if (accept0 && !first[13]) begin
        queue[put] <= first[12:0];
        put <= put + 1'b1;
      end
      if ((active || state == FINISH) && advance && get != put) get <= get + 1'b1;
      if (issue) begin
        exhausted <= lastcell;
        if (ix != 4) begin
          ix <= ix + 1'b1;
          case (ix)
            0: begin
              ax <= ax - 1;
              scan_at <= scan_at - STRIDE;
            end
            1: begin
              ax <= ax + 2;
              scan_at <= scan_at + 2 * STRIDE;
            end
            2: begin
              ax <= ax - 3;
              scan_at <= scan_at - 3 * STRIDE;
            end
            default: begin
              ax <= ax + 4;
              scan_at <= scan_at + 4 * STRIDE;
            end
          endcase
        end else begin
          ix <= 0;
          ax <= ax - 2;
          // Every row ends two X cells ahead of the center. Undo
          // that displacement as we move to the next row or plane.
          if (lastrow) begin
            iy <= 0;
            ay <= ay - (basin ? 1 : 2);
            iz <= iz + 1'b1;
            if (iz == 0) begin
              az <= az - 1;
              scan_at <= scan_at - 2 * STRIDE - (basin ? 16 : 20) - 1;
            end else begin
              az <= az + 2;
              scan_at <= scan_at - 2 * STRIDE - (basin ? 16 : 20) + 2;
            end
          end else begin
            iy <= iy + 1'b1;
            case (iy)
              0: begin
                ay <= ay - 1;
                scan_at <= scan_at - 2 * STRIDE - (basin ? 16 : 10);
              end
              1: begin
                ay <= ay + 2;
                scan_at <= scan_at - 2 * STRIDE + (basin ? 32 : 20);
              end
              2: begin
                ay <= ay - 3;
                scan_at <= scan_at - 2 * STRIDE - 30;
              end
              default: begin
                ay <= ay + 4;
                scan_at <= scan_at - 2 * STRIDE + 40;
              end
            endcase
          end
        end
      end
    end
  end

  // Keep the spring at the two clamped walls from permanently coinciding.
  wire signed [14:0] dx = $signed({1'b0, cx}) - $signed({1'b0, rx});
  wire signed [13:0] dy = $signed({1'b0, cy}) - $signed({1'b0, ry});
  wire signed [13:0] dz = $signed({1'b0, cz}) - $signed({1'b0, rz});
  wire coincident = dx == 0 && dy == 0 && dz == 0;
  reg [11:0] sphere[0:2047];
  initial $readmemh("shell.hex", sphere);
  assign kernel_at = d2[17:8];
  wire [7:0] weight, gradient;
  wire signed [8:0] soft_push, hard_push;
  wire [4:0] drag;
  wire [5:0] friction;
  assign {weight, gradient, soft_push, hard_push, drag, friction} = kernels;
  reg [7:0] valid, mixed, solid;
  reg [25:0] xx, yy, zz;
  reg [27:0] d2;
  reg signed [10:0] a[0:5][0:2], b[0:5][0:2];
  reg [6:0] pr[0:2];
  reg [14:0] force0;
  reg signed [8:0] push;
  reg signed [6:0] visc0, visc;
  reg signed [13:0] coefficient;
  reg signed [24:0] radial[0:2];
  reg signed [21:0] damping[0:2];
  reg signed [32:0] acc[0:2];
  reg [19:0] rho;
  assign pwrite = state == STORE && !sweep;

  assign pres = sand || rho <= 224 ? 0 : rho >= 476 ? 63 : (rho - 224) >> 2;

  // Account for missing density across each wall and return a normal
  // impulse. A grazing particle retains its full tangential velocity.
  function automatic [5:0] support(input [13:0] x, dim);
    support = x < 384 ? (384 - x) >> 3 : x > dim - 384 ? (x + 384 - dim) >> 3 : 0;
  endfunction

  function automatic signed [7:0] cushion(input [13:0] x, dim);
    cushion = x < 288 ? (288 - x) >> 2 : x > dim - 288 ? -((x + 288 - dim) >> 2) : 0;
  endfunction

  reg [5:0] near_x, near_y, near_z;
  reg signed [7:0] wall[0:2];
  reg signed [9:0] drive[0:2];
  reg channel, stroke_l, stroke_r, half_step;
  reg castle, dam, freefall, gate;
  reg signed [7:0] tool_x, tool_y, tool_z;
  wire signed [7:0] sideways = side + ($signed(side) / 4);

  always @(posedge clk)
    if (go) begin
      castle <= scene == 1;
      dam <= scene == 0;
      basin <= scene == 2;
      freefall <= scene == 3;
      if (seed_frame)
        gate <= 0;
      else if (jet)
        gate <= 1;
    end
  wire signed [7:0] pull = tilt + ($signed(tilt) / 4);

  always @(posedge clk)
    if (reset || go && seed_frame)
      half_step <= 0;
    else if (go)
      half_step <= !half_step;
  reg [7:0] wave_time;
  // Tap to reverse the current. Holding A opens the pump below the ball.
  reg reverse_spin;
  reg [3:0] duration;
  wire pump = duration == 10;
  always @(posedge clk) begin
    if (reset || (go && seed_frame)) begin
      duration <= 0;
      reverse_spin <= 0;
    end else if (go && basin) begin
      duration <= !jet ? 0 : pump ? 10 : duration + 1'b1;
      if (!jet && duration != 0 && !pump) reverse_spin <= !reverse_spin;
    end
  end

  // The first Z plane takes at least 15 clocks. Use that time to
  // measure distance to the jet, then reuse the pipeline for the rim.
  reg signed [14:0] ball[0:2];
  wire signed [13:0] lx = cx - 4480, lz = cz - 3968;
  wire signed [13:0] rx0 = iz == 0 ? cx - ball[0] : lx;
  wire signed [13:0] rz0 = iz == 0 ? cz - ball[2] : lz;
  wire [13:0] radius;
  radial_distance measure(clk, rx0, rz0, radius);
  reg under_jet;
  always @(posedge clk)
    if (iz == 0) under_jet <= radius < 1008 && cy < 2210;

  wire signed [13:0] turn_x = reverse_spin ? -lz : lz;
  wire signed [13:0] turn_z = reverse_spin ? lx : -lx;
  wire signed [7:0] spin_x = (turn_x + 512) >>> 10;
  wire signed [7:0] spin_z = (turn_z + 512) >>> 10;
  wire signed [7:0] return_x = -((lx + 128) >>> 8);
  wire signed [7:0] return_z = -((lz + 128) >>> 8);
  wire signed [7:0] brake_x = -((vx + 8) >>> 4);
  wire signed [7:0] brake_z = -((vz + 8) >>> 4);

  wire pushing = (jet || wave_time != 0 && wave_time != 80) &&
                 (wave_time < 12 || wave_time >= 80 && wave_time < 92);

  always @(posedge clk) begin
    // The paddle applies a localized force for twelve updates per stroke.
    // Keep the selected scene and stroke constant throughout both sweeps.
    if (reset) begin
      wave_time <= 0;
      channel <= 0;
      stroke_l <= 0;
      stroke_r <= 0;
    end else if (state == WAITING && go) begin
      channel <= scene == 4;
      stroke_l <= pushing && (wave_time < 80 || scene == 1);
      stroke_r <= pushing && wave_time >= 80 && scene == 4;
      if (seed_frame || (scene != 4 && scene != 1) || !(jet || pushing) || wave_time == 159)
        wave_time <= 0;
      else
        wave_time <= wave_time + 1'b1;
    end
    near_x <= basin ? 0 : support(p[69:56], 8960);
    near_y <= support(p[55:43], 5760);
    near_z <= basin ? 0 : support(p[42:30], 5120);
    wall[0] <= sand || basin ? 0 : cushion(cx, 8960);
    wall[1] <= sand ? 0 : cushion(cy, 5760);
    wall[2] <= sand || basin ? 0 : cushion(cz, 5120);
    tool_x <= 0;
    tool_y <= 0;
    tool_z <= 0;
    if (freefall && jet) begin
      tool_x <= cx < 4480 ? 7 : -7;
      tool_y <= cy < 2880 ? 7 : -7;
      tool_z <= cz < 2560 ? 7 : -7;
    end else if (basin) begin
      // A radial spring confines the water while preserving tangential motion.
      tool_x <= pump ? brake_x + (return_x >>> 1) : spin_x;
      tool_z <= pump ? brake_z + (return_z >>> 1) : spin_z;
      if (pump && under_jet) tool_y <= 74;
      if (radius > 3712) begin
        tool_x <= lx >= 3200 ? -100 : lx <= -3200 ? 100 : -(lx >>> 5);
        tool_z <= lz >= 3200 ? -100 : lz <= -3200 ? 100 : -(lz >>> 5);
      end
    end else if (channel || castle)
      tool_x <= stroke_l && cx < 1920 ? 30 : stroke_r && cx > 7040 ? -30 : 0;
    drive[0] <= wall[0] + pull + tool_x;
    drive[1] <= wall[1] + tool_y +
                (lift       ? (half_step ? 8'sd13 : 8'sd12)
                 : freefall ? (half_step ? -8'sd1 : 8'sd0)
                            : (half_step ? -8'sd8 : -8'sd7));
    drive[2] <= wall[2] + sideways + tool_z;
  end
  assign waiting = state == BARRIER;
  integer j, k;

  always @(posedge clk) begin
    valid <= {valid[6:2], valid[1] && d2 < 262144, valid[0], active && id != other};
    mixed <= {mixed[6:0], grain || sand};
    solid <= {solid[6:0], grain && sand};
    xx <= dx * dx;
    yy <= dy * dy;
    zz <= dz * dz;
    d2 <= xx + yy + zz;

    pr[0] <= pi0 + pj;
    pr[1] <= pr[0];
    pr[2] <= pr[1];
    a[0][0] <= coincident ? (id > other ? 64 : -64) : dx;
    a[0][1] <= dy;
    a[0][2] <= dz;
    b[0][0] <= ux - vx;
    b[0][1] <= uy - vy;
    b[0][2] <= uz - vz;
    for (j = 0; j < 3; j = j + 1) begin
      for (k = 1; k < 6; k = k + 1) begin
        a[k][j] <= a[k - 1][j];
        b[k][j] <= b[k - 1][j];
      end
      radial[j] <= coefficient * a[4][j];
      damping[j] <= visc * b[4][j];
      if (state == LOAD)
        acc[j] <= 0;
      else if (valid[5])
        acc[j] <= acc[j] + radial[j] + (damping[j] <<< 3);
    end
    if (state == FIRST)
      rho <= near_x + near_y + near_z;
    else if (valid[2])
      rho <= rho + weight;
    force0 <= solid[2] ? 0 : gradient * pr[2];
    push <= mixed[2] ? hard_push : soft_push;
    visc0 <= mixed[2] ? friction : drag;
    coefficient <= (push <<< 3) + $signed({1'b0, force0[14:4]});
    visc <= visc0;
  end

  // Semi-implicit integration, speed limiter and spherical contact.
  reg signed [10:0] vel[0:2];
  reg signed [29:0] final_acc[0:2];
  reg signed [14:0] pred[0:2], offset[0:2], pos[0:2];
  reg [27:0] sq[0:2];
  reg [29:0] radius2;
  reg [10:0] bump;
  reg signed [26:0] correction[0:2];
  reg signed [24:0] accelerated[0:2];

  function automatic signed [10:0] speed(input signed [24:0] v, input grain0);
    reg signed [24:0] t;
    begin
      t = v;
      if (grain0) t = t - ((t + 4) >>> 3);
      speed = t > 168 ? 168 : t < -168 ? -168 : t;
    end
  endfunction

  function automatic [23:0] edge0(
      input signed [14:0] x,
      input signed [11:0] v,
      input [13:0] lo, hi
  );
    reg signed [9:0] rebound, limited;
    begin
      // A hard throw against a partition can exceed a signed ten-bit
      // velocity after the contact correction. Never wrap its direction.
      limited = v > 511 ? 511 : v < -511 ? -511 : v;
      rebound = v < 0 ? ((-v) >>> 2) : -(v >>> 2);
      edge0 = x < $signed({1'b0, lo})   ? {lo, rebound}
              : x > $signed({1'b0, hi}) ? {hi, rebound}
                                        : {x[13:0], limited};
    end
  endfunction

  // Carry the collision correction into velocity as well as position.
  // A one-way latch opens the dam.
  wire [13:0] high_x = dam && !gate ? 5120 : 8832;
  wire [13:0] high_z = basin ? 7808 : 4992;
  wire [23:0] ox = edge0(pos[0], pos[0] - $signed({1'b0, cx}), 128, high_x);
  wire [23:0] oy = edge0(pos[1], pos[1] - $signed({1'b0, cy}), 128, 5632);
  wire [23:0] oz = edge0(pos[2], pos[2] - $signed({1'b0, cz}), 128, high_z);
  reg [70:0] integrated;

  always @(posedge clk)
    integrated <= {sand, ox[23:10], oy[22:10], oz[22:10], ox[9:0], oy[9:0], oz[9:0]};

  // The camera and reflected-light map still use the old world coordinates.
  function automatic [13:0] enlarge(input [12:0] q);
    enlarge = q + (({1'b0, q} + 2) >> 2);
  endfunction

  integer u;

  always @(posedge clk) begin
    for (u = 0; u < 3; u = u + 1) final_acc[u] <= (acc[u] + (acc[u][32] ? 1023 : 1024)) >>> 11;
    accelerated[0] <= final_acc[0] + vx + drive[0];
    accelerated[1] <= final_acc[1] + vy + drive[1];
    accelerated[2] <= final_acc[2] + vz + drive[2];
    for (u = 0; u < 3; u = u + 1) vel[u] <= speed(accelerated[u], sand);
    pred[0] <= $signed({1'b0, cx}) + vel[0];
    pred[1] <= $signed({1'b0, cy}) + vel[1];
    pred[2] <= $signed({1'b0, cz}) + vel[2];
    // Project onto the new shell. The corrected displacement transfers
    // the moving surface's normal velocity to water and grains.
    ball[0] <= $signed({1'b0, enlarge(marble[38:26])});
    offset[0] <= pred[0] - ball[0];
    ball[1] <= $signed({1'b0, enlarge(marble[25:13])});
    offset[1] <= pred[1] - ball[1];
    ball[2] <= $signed({1'b0, enlarge(marble[12:0])});
    offset[2] <= pred[2] - ball[2];
    for (u = 0; u < 3; u = u + 1) begin
      sq[u] <= offset[u] * offset[u];
      correction[u] <= offset[u] * $signed({1'b0, bump});
      pos[u] <= pred[u] + ((correction[u] + 256) >>> 9);
    end
    radius2 <= sq[0] + sq[1] + sq[2];
    bump <= present && radius2 < 1557504 ? sphere[radius2[20:10]][10:0] : 0;
  end

  // Sample each water particle just once, at force writeback. Carry
  // the local current and the opposite of the shell projection impulse.
  wire touching = present && !sand && radius2 < 2097152;
  integer a0;
  always @(posedge clk) begin
    if (go) begin
      wet <= 0;
      for (a0 = 0; a0 < 3; a0 = a0 + 1) impulse[a0] <= 0;
    end else if (state == STORE && sweep && touching) begin
      wet <= wet + 1'b1;
      for (a0 = 0; a0 < 3; a0 = a0 + 1)
        impulse[a0] <= impulse[a0] + vel[a0] - ((correction[a0] + 256) >>> 9);
    end
  end

  // Seed mirrored Z planes in opposite lanes. The wave bed is 41 x 10
  // x 20 minus eight top corners. Use counters instead of three dividers.
  reg [5:0] col;
  reg [4:0] row0;
  reg [3:0] plane;
  wire right_half = id[12];
  wire tower = castle && (&i[11:10]);

  wire [5:0] last_col = channel  ? (plane < 2 && row0 == 9 ? 39 : 40)
                          : castle ? 21
                          : dam    ? 19
                                   : 9;
  wire [4:0] last_row = channel ? 9 : castle ? 13 : 20;

  always @(posedge clk) begin
    if (go || state == SEED && freefall && (&i[10:0])) begin
      col <= 0;
      row0 <= 0;
      plane <= 0;
    end else if (state == SEED) begin
      if (col == last_col) begin
        col <= channel && plane < 2 && row0 == 8 ? 1 : 0;
        if (row0 == last_row) begin
          row0 <= 0;
          plane <= plane + 1'b1;
        end else
          row0 <= row0 + 1'b1;
      end else
        col <= col + 1'b1;
    end
  end

  wire [12:0] sz = 128 + ((ODD ? 19 - plane : plane) << 8);
  wire [13:0] sx = 128 + {col, 8'b0};
  wire [13:0] startx = right_half ? 8960 - sx : sx;
  wire [12:0] starty = 128 + {row0, 8'd0};
  // 217.6 per column, rounded to nearest. The fractional pattern repeats
  // every five samples and uses no multiplier in the seed circuit.
  function automatic [4:0] residual(input [5:0] c);
    case (c)
      6'd0: residual = 5'd0;
      6'd1: residual = 5'd1;
      6'd2: residual = 5'd1;
      6'd3: residual = 5'd2;
      6'd4: residual = 5'd2;
      6'd5: residual = 5'd3;
      6'd6: residual = 5'd4;
      6'd7: residual = 5'd4;
      6'd8: residual = 5'd5;
      6'd9: residual = 5'd5;
      6'd10: residual = 5'd6;
      6'd11: residual = 5'd7;
      6'd12: residual = 5'd7;
      6'd13: residual = 5'd8;
      6'd14: residual = 5'd8;
      6'd15: residual = 5'd9;
      6'd16: residual = 5'd10;
      6'd17: residual = 5'd10;
      6'd18: residual = 5'd11;
      6'd19: residual = 5'd11;
      6'd20: residual = 5'd12;
      6'd21: residual = 5'd13;
      6'd22: residual = 5'd13;
      6'd23: residual = 5'd14;
      6'd24: residual = 5'd14;
      6'd25: residual = 5'd15;
      6'd26: residual = 5'd16;
      6'd27: residual = 5'd16;
      6'd28: residual = 5'd17;
      6'd29: residual = 5'd17;
      6'd30: residual = 5'd18;
      6'd31: residual = 5'd19;
      6'd32: residual = 5'd19;
      6'd33: residual = 5'd20;
      6'd34: residual = 5'd20;
      6'd35: residual = 5'd21;
      6'd36: residual = 5'd22;
      6'd37: residual = 5'd22;
      6'd38: residual = 5'd23;
      6'd39: residual = 5'd23;
      6'd40: residual = 5'd24;
      default: residual = 0;
    endcase
  endfunction

  wire [13:0] wave_x = 128 + {col, 8'b0} - {col, 5'b0} - {col, 3'b0} + col + residual(col);
  wire [12:0] wave_y = starty + {row0, 4'b0};
  wire [2:0] tx = i[2:0], tz = i[5:3];
  wire [3:0] ty = i[9:6];
  wire base_step = tx >= 2 && tx <= 5 && ty >= 12;
  wire [13:0] tower_x = base_step ? 6400 + {ty[0], 8'd0} : 6912 + {tx, 8'd0};
  wire [12:0] tower_y = base_step        ? 128 + {(tx - 3'd2), ty[1], 8'd0}
                          : (&ty) && tz[1] ? 4224
                                           : 128 + {ty, 8'd0};
  wire [12:0] tower_z = 128 + {(ODD ? 5'd17 - tz : 5'd2 + tz), 8'd0};

  // 128 sites per quadrant, four quadrants per layer and 16 layers.
  // Mirror across the XZ axes. Each lane draws one half of every disk.
  reg [3:0] disc_col, disc_row;
  function automatic [3:0] last_site(input [3:0] j);
    case (j)
      0, 1, 2: last_site = 12;
      3, 4: last_site = 11;
      5, 6: last_site = 10;
      7: last_site = 9;
      8, 9: last_site = 8;
      10: last_site = 6;
      11: last_site = 4;
      default: last_site = 2;
    endcase
  endfunction
  always @(posedge clk) begin
    if (go || (state == SEED && (&i[6:0]))) begin
      disc_col <= 0;
      disc_row <= 0;
    end else if (state == SEED) begin
      if (disc_col == last_site(disc_row)) begin
        disc_col <= 0;
        disc_row <= disc_row + 1'b1;
      end else disc_col <= disc_col + 1'b1;
    end
  end
  wire [12:0] col_x = 144 + {disc_col, 8'b0} + {disc_col, 5'b0};
  wire [12:0] col_z = 144 + {disc_row, 8'b0} + {disc_row, 5'b0};
  wire [13:0] start_x = i[7] ? 4480 + col_x : 4480 - col_x;
  wire [12:0] start_z = ODD ? 3968 + col_z : 3968 - col_z;
  wire [12:0] start_y = 128 + {i[11:8], 8'b0} - {i[11:8], 5'b0};
  wire signed [9:0] start_vx = ODD ? (col_z >> 5) : -(col_z >> 5);
  wire signed [9:0] start_vz = i[7] ? -(col_x >> 5) : (col_x >> 5);

  wire [70:0] initial_data =
                    channel ? {1'b0, wave_x, wave_y, sz, 10'd85, 20'd0}
                    : tower ? {1'b1, tower_x, tower_y, tower_z, 30'b0}
                    : basin ? {1'b0, start_x, start_y, start_z, start_vx, 10'b0, start_vz}
                    : freefall
                        ? {1'b0, startx, starty, sz, (right_half ? -10'sd100 : 10'sd100), 20'b0}
                        : {1'b0, sx, starty, sz, 30'b0};
  wire [70:0] injected = {sand,     14'd560 + {id[1:0], 8'd0},
                            13'd5500, 13'd2432 + {id[2], 8'd0},
                            10'd142,  10'd0,
                            10'd0};

  // A foam lifetime travels with each water particle. Detect shear in
  // the existing neighbor stream. Use a nearby pair only, so a second
  // sheet behind a small gap does not seed spray across the gap.

  reg turbulent, agitated;

  function automatic shear(input signed [10:0] v, input signed [10:0] lim);
    shear = v > lim || v < -lim;
  endfunction

  wire exposed = rho < 340 && cy > 768;
  wire breaking_wave = exposed && (turbulent || (agitated && vy > 44) || (rho < 140 && vy > 58));
  wire recycled = dam && jet && i[11:2] == source[11:2];
  wire [3:0] age;
  wire [3:0] faded = age == 0 ? 0 : age - 1'b1;

  // A sand particle never displays foam. Reuse its low bit to
  // remember dry masonry until a moving water contact or marble hits.
  reg soaked, supported;

  always @(posedge clk) begin
    if (state == LOAD)
      supported <= 0;
    else if (valid[2] && weight >= 8 && solid[2] && a[2][1] > 160)
      supported <= 1;
    if (state == LOAD)
      soaked <= 0;
    else if (valid[2] && weight >= 8 && !solid[2] &&
             (shear(b[2][0], 42) || shear(b[2][1], 42) || shear(b[2][2], 42)))
      soaked <= 1;
  end

  wire bonded = sand && age[0] && (supported || cy == 128) && !soaked && !lift && bump == 0;
  wire [3:0] life_next = state == SEED   ? {3'b0, tower}
                           : sand          ? {2'b0, castle && !bonded, bonded}
                           : recycled      ? 0
                           : breaking_wave ? 15
                                           : faded;
  wire [70:0] next_data = state == SEED ? initial_data
                            : bonded      ? center
                            : recycled    ? injected
                                          : integrated;

  // Store foam with the particle, in 75-bit words aligned to 2K x 5.
  // Port B projects the old state concurrently with grid construction
  // and density. The barrier prevents updates until projection is over.
  shared_table #(.BITS(75), .AB(12)) particles(clk, state == SEED || state == STORE && sweep,
      {life_next, next_data}, 1'b1, i, {age, p}, 1'b1, read_id, {foam, display_data});

  always @(posedge clk) begin
    if (state == LOAD) begin
      turbulent <= 0;
      agitated <= 0;
    end else if (valid[2] && weight >= 8) begin
      if (shear(b[2][0], 54) || shear(b[2][1], 54) || shear(b[2][2], 54)) turbulent <= 1;
      if (shear(b[2][0], 22) || shear(b[2][1], 22) || shear(b[2][2], 22)) agitated <= 1;
    end
  end

  // Read-only motion measurements. Sample once at the force writeback,
  // independent of grid occupancy and the order of neighbor traversal.
  wire fast = vx > 48 || vx < -48 || vy > 48 || vy < -48 || vz > 48 || vz < -48;
  wire striking = (cy < 384 && vy < -52) || (cy > 5376 && vy > 52) ||
                  (basin ? radius > 3712 && fast
                         : (cx < 384 && vx < -52) || (cx > 8576 && vx > 52) ||
                           (cz < 384 && vz < -52) || (cz > 4736 && vz > 52));

  wire sliding = vx > 19 || vx < -19 || vy > 19 || vy < -19 || vz > 19 || vz < -19;
  wire [6:0] activity = {sand && (striking || (age[0] && !bonded)),
                           sand && sliding,
                           !sand && present && bump != 0,
                           !sand && breaking_wave && age < 8,
                           !sand && striking,
                           !sand && fast && cx >= 4480,
                           !sand && fast && cx < 4480};
  genvar kind;
  generate
    for (kind = 0; kind < 7; kind = kind + 1) begin : events
      reg [12:0] tally;
      reg add;
      always @(posedge clk) begin
        add <= state == STORE && sweep && activity[kind];
        if (reset || go)
          tally <= 0;
        else if (add)
          tally <= tally + 1'b1;
      end
      assign sounds[kind * 13 +: 13] = tally;
    end
  endgenerate

  assign head_we = state == CLEAR || state == INSERT;
  assign head_en = issue || state == CLEAR || state == GET || state == FETCH || state == INSERT;
  assign head_at = state == CLEAR                                      ? cursor
                   : state == FETCH || state == GET || state == INSERT ? insert_cell
                                                                       : scan_at;
  assign new_head = state == CLEAR ? 14'h2000 : {1'b0, i, parity};
  assign node_we = state == INSERT;
  assign node_at = node_we ? {i, parity} : ptr[12:0];
  assign new_node = {first, building};
  assign own_at = state == OWN || pwrite ? i : ptr[12:1];
  assign other_at = ptr[12:1];

  always @(posedge clk) begin
    other <= ptr[12:0];
    if (reset) begin
      state <= WAITING;
      busy <= 0;
      source <= 0;
    end else
      case (state)
        WAITING:
          if (go) begin
            i <= 0;
            parity <= 0;
            cursor <= 0;
            sweep <= 0;
            busy <= 1;
            state <= seed_frame ? SEED : CLEAR;
          end
        SEED: begin
          i <= i + 1'b1;
          if (&i) begin
            busy <= 0;
            state <= WAITING;
            source <= 0;
          end
        end
        CLEAR: begin
          cursor <= cursor + 1'b1;
          if (&cursor) state <= GET;
        end
        GET:
          state <= FETCH;
        FETCH:
          state <= INSERT;
        INSERT: begin
          parity <= !parity;
          if (parity) i <= i + 1'b1;
          state <= parity && (&i) ? OWN : GET;
        end
        OWN:
          state <= LOAD;
        LOAD: begin
          center <= p;
          pi0 <= own_p;
          // In mixed scenes, still write zero pressure for every grain.
          state <= !sweep && p[70] ? STORE : FIRST;
        end
        FIRST:
          state <= FINISH;
        FINISH, CHAIN: begin
          if (!ptr[13])
            state <= CHAIN;
          else if (exhausted && !accept0) begin
            state <= DRAIN;
            phase <= 0;
          end else
            state <= FINISH;
        end
        DRAIN: begin
          phase <= phase + 1'b1;
          // The final density term arrives after three clocks.
          // Force, integration and sphere contact take seventeen.
          if (phase == (sweep ? 16 : 2)) state <= STORE;
        end
        STORE: begin
          i <= i + 1'b1;
          state <= OWN;
          if (&i) begin
            state <= BARRIER;
            if (sweep) begin
              state <= WAITING;
              busy <= 0;
              if (jet) source <= source + 4;
            end
          end
        end
        BARRIER:
          if (resume_pair) begin
            sweep <= 1;
            state <= OWN;
          end
        default: state <= WAITING;
      endcase
  end
endmodule

// Explicit 2K banks use the five-bit M10K shape. Port A writes only during
// build, or while both readers are idle. Port B is read-only. Never use the
// output of a port during a write to the same address.
module shared_table #(parameter BITS = 85, AB = 13) (
    input wire clk, we,
    input wire [BITS - 1:0] data,
    input wire ena,
    input wire [AB - 1:0] a,
    output wire [BITS - 1:0] qa,
    input wire enb,
    input wire [AB - 1:0] b,
    output wire [BITS - 1:0] qb
);
  localparam BANKS = 1 << (AB - 11);
  reg [AB - 12:0] sa, sb;
  wire [BITS - 1:0] pa[0:BANKS - 1], pb[0:BANKS - 1];

  always @(posedge clk) begin
    if (ena) sa <= a[AB - 1:11];
    if (enb) sb <= b[AB - 1:11];
  end
  assign qa = pa[sa];
  assign qb = pb[sb];
  genvar bank;
  generate
    for (bank = 0; bank < BANKS; bank = bank + 1) begin : banks
`ifdef ALTERA_RESERVED_QIS
      // The same synchronous two-reader contract as the model below.
      // Explicit dual-port RAM keeps Quartus 18 from replicating the array
      // or lowering the enabled reads to flip-flops. Hold a stalled address.
      altsyncram #(.intended_device_family("Cyclone V"),
                   .operation_mode("BIDIR_DUAL_PORT"),
                   .ram_block_type("M10K"),
                   .width_a(BITS),
                   .width_b(BITS),
                   .numwords_a(2048),
                   .numwords_b(2048),
                   .widthad_a(11),
                   .widthad_b(11),
                   .address_reg_b("CLOCK0"),
                   .indata_reg_b("CLOCK0"),
                   .wrcontrol_wraddress_reg_b("CLOCK0"),
                   .outdata_reg_a("UNREGISTERED"),
                   .outdata_reg_b("UNREGISTERED"),
                   .read_during_write_mode_mixed_ports("DONT_CARE"),
                   .read_during_write_mode_port_a("NEW_DATA_NO_NBE_READ"),
                   .read_during_write_mode_port_b("NEW_DATA_NO_NBE_READ"))
          storage(.clock0(clk),
                  .clock1(1'b1),
                  .address_a(a[10:0]),
                  .address_b(b[10:0]),
                  .data_a(data),
                  .data_b({BITS{1'b0}}),
                  .wren_a(ena && we && a[AB - 1:11] == bank),
                  .wren_b(1'b0),
                  .q_a(pa[bank]),
                  .q_b(pb[bank]),
                  .addressstall_a(!ena),
                  .addressstall_b(!enb),
                  .rden_a(1'b1),
                  .rden_b(1'b1),
                  .clocken0(1'b1),
                  .clocken1(1'b1),
                  .clocken2(1'b1),
                  .clocken3(1'b1),
                  .aclr0(1'b0),
                  .aclr1(1'b0),
                  .byteena_a(1'b1),
                  .byteena_b(1'b1));
`else
      reg [BITS - 1:0] ram[0:2047];
      reg [BITS - 1:0] out_a, out_b;
      always @(posedge clk) begin
        if (ena) begin
          if (we && a[AB - 1:11] == bank) ram[a[10:0]] <= data;
          out_a <= ram[a[10:0]];
        end
      end
      always @(posedge clk)
        if (enb) out_b <= ram[b[10:0]];
      assign pa[bank] = out_a;
      assign pb[bank] = out_b;
`endif
    end
  endgenerate
endmodule

// Four clocks, three linear facets per octant. The floor, water and
// marble use the same cross section without a multiply or lookup table.
module radial_distance #(parameter integer W = 14) (
    input wire clk,
    input wire signed [W-1:0] x, z,
    output reg [W-1:0] radius
);
  reg [W-1:0] a, b, hi, lo, total, side, corner, diagonal;
  always @(posedge clk) begin
    a <= x < 0 ? -x : x;
    b <= z < 0 ? -z : z;
    hi <= a > b ? a : b;
    lo <= a > b ? b : a;
    total <= a + b;
    side <= hi + (lo >> 3);
    corner <= hi - (hi >> 3) + (lo >> 1);
    diagonal <= (total >> 1) + (total >> 2) - (total >> 5);
    radius <= side > corner ? side : corner > diagonal ? corner : diagonal;
  end
endmodule
