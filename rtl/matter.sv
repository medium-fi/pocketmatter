// pocketmatter. The display owns one SDRAM page until vertical blank.
// Only the short projection pass reads the solver's published particle array.
module matter (
    input wire clk, pix, reset_n,
    input wire [15:0] keys,
    output reg [23:0] rgb,
    output reg de, hs, vs,
    output wire lrck,
    output wire dac,
    output wire sdclk, cke,
    output wire [12:0] addr,
    output wire [1:0] ba,
    output wire [2:0] cmd,
    output wire [1:0] dqm,
    output wire [15:0] dout,
    output wire oe,
    input wire [15:0] din
);
  reg [2:0] sr, pr;

  always @(posedge clk or negedge reset_n)
    if (!reset_n)
      sr <= 0;
    else
      sr <= {sr[1:0], 1'b1};

  always @(posedge pix or negedge reset_n)
    if (!reset_n)
      pr <= 0;
    else
      pr <= {pr[1:0], 1'b1};
  wire reset = !sr[2];
  reg [15:0] k0, k1, old;
  reg [2:0] sync_tick, sync_post;
  reg [1:0] sync_front;
  reg toggle, ack, posted, have;

  // Pages rotate 1,2,0 on both sides of a one-bit mailbox. At most one
  // page waits for vblank. The third can already be rendering, even when
  // physics and the display are drifting past one another.
  reg [1:0] front, write_page;
  reg fresh, jet_pending, paused_a, inflight;

  function automatic [1:0] successor(input [1:0] page);
    successor = page == 2 ? 0 : page + 1'b1;
  endfunction

  always @(posedge clk) begin
    k0 <= keys;
    k1 <= k0;
    sync_tick <= reset ? 0 : {sync_tick[1:0], toggle};
    sync_front <= reset ? 0 : {sync_front[0], ack};
  end

  wire tick = sync_tick[1] ^ sync_tick[2];
  wire [15:0] tap = k1 & ~old;
  wire [2:0] scene;
  wire [8:0] yaw;
  wire [6:0] pitch;
  wire paused, automatic0, raw, guard0;
  reg seed_pending, seed_frame, step_pending, seeded;
  reg [23:0] angle[0:511];
  reg [11:0] inverse[0:127];
  initial begin
    $readmemh("angle.hex", angle);
    $readmemh("inverse.hex", inverse);
  end

  reg [23:0] view0, view1;
  reg [11:0] rcp;
  reg signed [11:0] ca, sa, cp, sp;
  reg [11:0] inv;
  reg raw_frame, ball_frame, flight, basin;
  reg [4:0] chord_time;
  reg [6:0] title_time;
  reg single, grab, grab_pending;
  reg signed [5:0] side, hand_x, hand_z;
  wire auto_tool, auto_flight, request, cut, step, slow, buoyant, weight_only;
  wire [2:0] light_level;
  reg [2:0] generation, render_gen, posted_gen;
  wire page_current = posted_gen == generation && sync_front[1] == posted;

  playback controls(clk, reset, tick, k1, old, page_current, scene, paused, automatic0, raw,
      guard0, yaw, pitch, auto_tool, auto_flight, request, cut, step, slow, buoyant,
      weight_only, light_level);

  // The D-pad stays in camera space. Subtract the nearest 1/16 turn
  // before sampling two quadrature components. No multiplies per particle.
  function automatic signed [5:0] component(input [3:0] dir, input kicking);
    reg signed [5:0] value;
    begin
      case (dir[2:0])
        0: value = kicking ? 12 : 4;
        1: value = kicking ? 11 : 4;
        2: value = kicking ? 8 : 3;
        3: value = kicking ? 5 : 2;
        4: value = 0;
        5: value = kicking ? -5 : -2;
        6: value = kicking ? -8 : -3;
        default: value = kicking ? -11 : -4;
      endcase
      component = dir[3] ? -value : value;
    end
  endfunction

  wire east = old[3] && !old[2], west = old[2] && !old[3];
  wire north = old[0] && !old[1], south = old[1] && !old[0];
  wire moving = (east || west || north || south) && !old[8] && !guard0 && !paused && !weight_only;
  wire carrying = (old[9] && !old[8] || grab_pending) && !paused && !weight_only;
  wire [3:0] direction = south   ? (east   ? 2
                                      : west ? 6
                                             : 4)
                           : north ? (east   ? 14
                                      : west ? 10
                                             : 12)
                           : west  ? 8
                                   : 0;
  wire [3:0] heading = direction - yaw[8:5] - yaw[4];
  reg [3:0] previous, age;
  reg leaning;
  wire shove = !leaning || previous != heading || age != 6;
  wire [3:0] bearing = moving ? heading : previous;
  wire signed [5:0] force_x = component(bearing, moving && shove);
  wire signed [5:0] force_z = component(bearing - 4, moving && shove);
  wire [3:0] label0 = old[9] && !old[8]  ? (buoyant ? 7 : 9)
                     : paused            ? (slow ? 10 : 8)
                     : old[8] && !old[9] ? 6
                     : title_time != 0   ? {1'b0, scene} + 1'b1
                                         : 0;
  wire [38:0] marble;
  reg [38:0] pose;
  wire present;
  wire [27:0] projected_ball;
  reg signed [5:0] tilt;
  reg lift, jet;
  reg go, start, settle, busy;
  wire sim_busy, sim_done, holding, done, ready, drained, stall;
  wire [12:0] read_id;
  wire [70:0] sample_data;
  wire [3:0] foam;
  wire [97:0] acoustics;
  wire knock;
  reg [98:0] scene_sound, posted_sound;
  wire available = !inflight && !sim_busy && !go;
  wire launch = !busy && !settle && ready && seeded && !seed_pending && (fresh || paused);
  wire publish = settle && drained && sync_front[1] == posted;

  always @(posedge clk) begin
    view0 <= angle[yaw];
    view1 <= angle[pitch];
    rcp <= inverse[pitch];
    go <= 0;
    start <= 0;
    if (reset) begin
      old <= 0;
      flight <= 0;
      title_time <= 96;
      single <= 0;
      generation <= 0;
      render_gen <= 0;
      posted_gen <= 0;
      leaning <= 0;
      previous <= 0;
      age <= 0;
      grab_pending <= 0;
      seed_pending <= 1;
      step_pending <= 0;
      seeded <= 0;
      posted <= 0;
      write_page <= 1;
      inflight <= 0;
      fresh <= 0;
      paused_a <= 0;
      jet_pending <= 0;
      settle <= 0;
      busy <= 0;
      scene_sound <= 0;
      posted_sound <= 0;
    end else begin
      if (sim_done) begin
        seeded <= 1;
        inflight <= 0;
        fresh <= 1;
      end
      if (done) begin
        busy <= 0;
        settle <= 1;
      end else if (publish) begin
        write_page <= successor(write_page);
        posted <= !posted;
        settle <= 0;
        posted_sound <= paused ? 0 : scene_sound;
        posted_gen <= render_gen;
      end
      // Pair a paused step with the start of a new render. The
      // projection barrier protects the current view during the solve.
      if (available && !tick) begin
        if (launch) begin
          // This pose and the sound counts belong to the same step.
          scene_sound <= paused ? 0 : {knock, acoustics};
          render_gen <= generation;
          busy <= 1;
          start <= 1;
          fresh <= 0;
          {ca, sa} <= view0;
          {cp, sp} <= view1;
          inv <= rcp;
          raw_frame <= raw;
          ball_frame <= present;
          basin <= scene == 2;
          pose <= marble;
        end else if (seed_pending ? !holding :
                     !fresh && (paused ? single && start : step_pending)) begin
          go <= 1;
          inflight <= 1;
          fresh <= 0;
          seed_frame <= seed_pending;
          seed_pending <= 0;
          step_pending <= 0;
          single <= 0;
          // A slow orbit keeps the guided marble and gravity direction.
          if (!paused || seed_pending) begin
            flight <= auto_flight;
            lift <= old[5];
          end
          jet <= !paused && ((old[4] && !paused_a) || jet_pending || auto_tool);
          jet_pending <= 0;
          grab <= carrying;
          grab_pending <= 0;
          hand_x <= moving ? component(heading, 1'b1) : 0;
          hand_z <= moving ? component(heading - 4, 1'b1) : 0;
          tilt <= 0;
          side <= 0;
          if (seed_pending || carrying) begin
            leaning <= 0;
            age <= 0;
          end else if (moving) begin
            tilt <= force_x;
            side <= force_z;
            previous <= heading;
            leaning <= 1;
            age <= !leaning || previous != heading || age > 6 ? 1 : age < 6 ? age + 1'b1 : 6;
          end else if (leaning) begin
            tilt <= -force_x;
            side <= -force_z;
            if (age == 10) begin
              age <= 0;
              leaning <= 0;
            end else
              age <= age < 7 ? 8 : age + 1'b1;
          end
        end
      end
      if (tick) begin
        old <= k1;
        if (title_time != 0) title_time <= title_time - 1'b1;
        // Keep a held slow-motion button from firing the tool on exit.
        paused_a <= k1[4] && (paused || paused_a);
        if (tap[4] && !paused) jet_pending <= 1;
        if (tap[9] && !k1[8] && !paused) grab_pending <= 1;
        if (k1[8] && k1[9]) grab_pending <= 0;
        if (step) single <= 1;
        step_pending <= !paused || tap[15] || tap[7];
        if (tap[15] || request || cut || (paused && tap[7])) begin
          single <= 0;
          jet_pending <= 0;
          grab_pending <= 0;
          leaning <= 0;
          age <= 0;
        end
        if (cut) begin
          seed_pending <= 1;
          generation <= generation + 1'b1;
          title_time <= 96;
        end
      end
    end
  end

  // A published step feeds the rasterizer and the matching stereo event packet.
  fluid solver(clk, reset, go, seed_frame, scene, tilt, side, lift, jet, read_id, sample_data,
      sim_busy, sim_done, foam, flight, holding, marble, present, grab, buoyant,
      hand_x, hand_z, acoustics, knock);

  wire [37:0] pixel, sample0;
  wire stream, valid, we;
  wire signed [5:0] gx, gy;
  wire [17:0] address;
  wire [15:0] color;
  wire [11:0] mirror_at;
  wire [10:0] floor_at;
  wire [7:0] mirror, flux;

  // Centered filters delay each axis by its radius. Flush all three
  // windows with zeros at the bottom of the frame.
  localparam FINE = 3, WIDE = 5;
  localparam LAST = WIDE * 449, BOTH = FINE * 449 + LAST;
  raster #(.TAIL_PIXELS(FINE * 449 + BOTH)) render(clk, reset, start, stall, raw_frame,
      ca, sa, cp, sp, read_id, sample_data, foam, holding, stream, pixel, mirror_at, mirror,
      floor_at, flux, pose, projected_ball, basin);

  wire pass0;
  wire [37:0] pix0;
  wire signed [5:0] dx, dy;

  // Reconstruct depth, refine the normal twice, then shade into the back page.
  surface #(.EXTRA(BOTH)) smooth0(clk, reset, start, stream, pixel, pass0, pix0, dx, dy);
  wire pass1;
  wire [37:0] pix1;
  wire signed [5:0] dx1, dy1;
  polish #(.R(FINE), .EXTRA(LAST)) smooth1(clk, reset, start, pass0, pix0, dx, dy,
      pass1, pix1, dx1, dy1);

  polish #(.R(WIDE)) smooth2(clk, reset, start, pass1, pix1, dx1, dy1, valid, sample0, gx, gy);

  light shade(clk, reset, start, raw_frame, ball_frame, ca, sa, cp, sp, inv, valid, sample0, gx,
      gy, we, done, address, color, mirror_at, mirror, floor_at, flux, pose, projected_ball,
      basin);

  wire [15:0] data0;
  reg lineReq;
  reg [10:0] lineId;
  reg [8:0] h, v, h1, v1, h2, v2;
  wire [8:0] lx = h - 8, ly = v - 4;
  wire [9:0] port0 = {ly[0], lx};
  wire [3:0] flags;
  wire [7:0] peak;
  wire [12:0] errors;
  wire [61:0] detail;

  store memory(clk, reset, pix, write_page, we, address, color, lineReq, lineId, port0, data0,
      ready, drained, stall, flags, peak, errors, sdclk, cke, addr, ba, cmd, dqm, dout, oe,
      din, detail);

  // Snapshot performance at vertical blank. The source mailbox changes
  // only when posted toggles and remains stable through acknowledgment.
  reg stats;
  reg [5:0] window0;
  reg [6:0] renders, steps, rate0, speed0;
  reg [105:0] report0, report1;

  always @(posedge clk) begin
    if (reset) begin
      chord_time <= 0;
      stats <= 0;
      window0 <= 0;
      renders <= 0;
      steps <= 0;
      rate0 <= 0;
      speed0 <= 0;
      report0 <= 0;
    end else begin
      if (tick) begin
        if (!(&k1[9:8]))
          chord_time <= 0;
        else if (chord_time < 24)
          chord_time <= chord_time + 1'b1;
        if ((&k1[9:8]) && chord_time == 23) stats <= !stats;
      end
      if (tick) window0 <= window0 == 59 ? 0 : window0 + 1'b1;
      if (done) renders <= renders + 1'b1;
      if (sim_done && !seed_frame) steps <= steps + 1'b1;
      if (tick && window0 == 59) begin
        rate0 <= renders + done;
        speed0 <= steps + (sim_done && !seed_frame);
        steps <= 0;
        renders <= 0;
      end
      if (publish) report0 <= {label0, detail, stats, flags, peak, errors, rate0, speed0};
    end
  end

  always @(posedge pix) begin
    if (!pr[2])
      report1 <= 0;
    else if (h == 0 && v == 0 && sync_post[2] != ack)
      report1 <= report0;
  end

  wire [23:0] paint, base;
  wire [8:0] hx, hy;

  monitor hud(pix, !pr[2], report1[39], report1[38:35], report1[34:27], report1[26:14],
      report1[13:7], report1[6:0], hx, hy, base, paint, report1[101:40], report1[105:102]);

  reg active2, hs0, vs0, active1, hs1, vs1;
  reg [23:0] data;
  wire active0 = h >= 8 && h < 456 && v >= 4 && v < 396;

  wire visible, hs2, vs2;

  // The controller updates once at the start of vertical blank.
  // Sample a full blank line later, before the first visible pixel.
  reg [2:0] exposure;

  always @(posedge pix) begin
    if (!pr[2])
      exposure <= 4;
    else if (h == 0 && v == 1)
      exposure <= light_level;
  end

  function automatic [7:0] shade_channel(input [7:0] c);
    case (exposure)
      0: shade_channel = 0;
      1: shade_channel = c >> 2;
      2: shade_channel = c >> 1;
      3: shade_channel = c - (c >> 2);
      default: shade_channel = c;
    endcase
  endfunction

  wire [23:0] faded = {shade_channel(paint[23:16]), shade_channel(paint[15:8]),
                         shade_channel(paint[7:0])};

  optics glow(pix, active2, hs0, vs0, data, h2, v2, visible, hs2, vs2, base, hx, hy);

  always @(posedge pix) begin
    data <=
        {data0[15:11], data0[15:13], data0[10:5], data0[10:9], data0[4:0], data0[4:2]};
    h2 <= h1;
    v2 <= v1;
    active2 <= active1;
    hs0 <= hs1;
    vs0 <= vs1;
    sync_post <= !pr[2] ? 0 : {sync_post[1:0], posted};
    h1 <= lx;
    v1 <= ly;
    active1 <= active0 && have;
    hs1 <= h == 3;
    vs1 <= h == 0 && v == 0;
    rgb <= visible ? faded : 0;
    de <= visible;
    hs <= hs2;
    vs <= vs2;
    if (!pr[2]) begin
      h <= 0;
      v <= 0;
      front <= 0;
      ack <= 0;
      toggle <= 0;
      have <= 0;
      lineReq <= 0;
      lineId <= 0;
      de <= 0;
      hs <= 0;
      vs <= 0;
      active1 <= 0;
      hs1 <= 0;
      vs1 <= 0;
    end else begin
      if (h == 511) begin
        h <= 0;
        v <= v == 399 ? 0 : v + 1'b1;
      end else
        h <= h + 1'b1;
      if (h == 0 && v == 0) begin
        toggle <= !toggle;
        if (sync_post[2] != ack) begin
          ack <= sync_post[2];
          front <= successor(front);
          have <= 1;
        end
      end
      if (h == 0 && v >= 3 && v < 395 && have) begin
        lineReq <= !lineReq;
        lineId <= {front, 9'(v - 3)};
      end
    end
  end

  // Transfer the stable payload with the existing page handshake.
  wire sound_frame = h == 0 && v == 0 && sync_post[2] != ack;

  material_sound audio(pix, !pr[2], sound_frame, posted_sound, exposure, lrck, dac);
endmodule
