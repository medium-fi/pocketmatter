// Two dynamic lighting fields, rebuilt from the same 8192-particle snapshot.
// A folded direction map looks out from the chrome sphere. A top-down water
// height map steers parallel light samples into a floor irradiance buffer.
module field (
    input wire clk, reset, start, wipe,
    input wire [11:0] clear_at,
    input wire capture,
    input wire [39:0] point0,
    input wire [3:0] foam,
    input wire signed [10:0] rx, ry, rz,
    input wire resolve,
    input wire [11:0] mirror_at,
    output reg [7:0] mirror,
    input wire [10:0] floor_at,
    output reg [7:0] flux,
    output reg done,
    input wire basin
);
  reg [7:0] env[0:4095], height[0:2047], energy[0:2047];
  reg [11:0] inverse[0:511];
  initial $readmemh("norm.hex", inverse);

  function automatic [9:0] mag(input signed [10:0] x);
    mag = x < 0 ? -x : x;
  endfunction

  function automatic [5:0] clip(input signed [12:0] a);
    clip = a > 31 ? 63 : a < -31 ? 1 : a + 32;
  endfunction

  reg [3:0] n;
  reg [9:0] len;
  reg [11:0] inv;
  reg signed [10:0] x, y, z;
  reg signed [23:0] xp, yp;
  reg signed [12:0] ux, uy;
  reg [5:0] mx, my, cx;
  reg [4:0] cy;
  reg [7:0] h, tone;
  reg grain, frothy;
  wire [3:0] j = n - 5;
  wire [1:0] dy0 = j < 3 ? 0 : j < 6 ? 1 : 2;
  wire [1:0] dx0 = j - 3 * dy0;
  wire [5:0] col = mx + (dx0) - 1, row0 = my + (dy0) - 1;
  wire [5:0] tx = cx + (dx0) - 1;
  wire [4:0] ty = cy + (dy0) - 1;
  wire [11:0] eaddr = {row0, col};
  wire [10:0] haddr = {ty, tx};
  reg [7:0] e0, h0, value;
  reg [10:0] hp;
  reg [11:0] ep;
  reg write0;
  wire splash = n >= 5 && n <= 13;

  // While the floor caustics resolve, run one in-place lighting pass
  // over the completed direction map. No extra frame or SDRAM traffic.
  wire [11:0] probe_env, lit_at;
  wire [7:0] lit_env;
  wire relight;
  wire scan_map = resolve && n == 15 && !done;

  mirror_light material(clk, reset || start, scan_map, probe_env, e0, relight, lit_at, lit_env);

  // Deposit into a 3x3 footprint. Collisions prefer nearer surfaces.
  always @(posedge clk) begin
    if (capture) begin
      n <= 0;
      grain <= point0[39];
      frothy <= foam >= 5;
      cx <= point0[38:33] + 4;
      h <= point0[25:18];
      // The deeper basin uses full spacings along Z with four rows
      // of padding. The tank uses half spacings along both axes.
      cy <= basin ? point0[12:8] + 5'd4 : point0[11:7];
      x <= rx;
      y <= ry;
      z <= rz;
    end else if (n != 15)
      n <= n + 1'b1;
    // Pipeline the direction normalization over the five cycles before
    // the first texel. This splits camera projection from the norm sum.
    len <= mag(x) + mag(y) + mag(z);
    inv <= inverse[len[9] ? 9'd511 : len[8:0]];
    xp <= x * $signed({1'b0, inv});
    yp <= y * $signed({1'b0, inv});
    ux <= (xp + 512) >>> 10;
    uy <= (yp + 512) >>> 10;
    mx <= clip(z < 0 ? (x < 0 ? mag(uy) - 31 : 31 - mag(uy)) : ux);
    my <= clip(z < 0 ? (y < 0 ? mag(ux) - 31 : 31 - mag(ux)) : uy);
    tone <= {grain, frothy, (len >= 496 ? 6'd1 : 6'd63 - len[8:3])};
    e0 <= env[done ? mirror_at : scan_map ? probe_env : eaddr];
    ep <= eaddr;
    mirror <= e0;
    hp <= haddr;
    value <= (cy == 0 && j < 3) || (cy == 31 && j >= 6)
                 ? 0
                 : h - ((dx0 == 1 ? 0 : 1) + (dy0 == 1 ? 0 : 1));
    write0 <= splash;
    if (wipe || relight || (write0 && tone[5:0] > e0[5:0]))
      env[wipe ? clear_at : relight ? lit_at : ep] <= wipe ? 0 : relight ? lit_env : tone;
    if (wipe || (write0 && !grain && value > h0))
      height[wipe ? clear_at[10:0] : hp] <= wipe ? 0 : value;
    if (reset || start) begin
      n <= 15;
      write0 <= 0;
    end
  end

  // Refraction proxy. Sample centered slopes on a 56 x 32 lattice.
  // Scatter the transmitted light into four cells with bilinear weights.
  reg [10:0] pos;
  reg [4:0] phase;
  reg [7:0] center, l, r, t, b;
  reg signed [10:0] xq, yq;

  function automatic signed [10:0] bend(input [7:0] a0, b0, mid);
    reg signed [10:0] d;
    begin
      d = $signed({1'b0, a0 == 0 ? mid : a0}) - $signed({1'b0, b0 == 0 ? mid : b0});
      bend = d > 24 ? 24 : d < -24 ? -24 : d;
    end
  endfunction

  wire [10:0] probe = phase == 1   ? pos - 1
                        : phase == 2 ? pos + 1
                        : phase == 3 ? pos - 64
                        : phase == 4 ? pos + 64
                                     : pos;
  wire signed [8:0] fx = (xq >>> 3) + $signed({1'b0, phase[1]});
  wire signed [8:0] fy = (yq >>> 3) + $signed({1'b0, phase[2]});
  wire [10:0] receiver = {fy[4:0], fx[5:0]};
  wire [3:0] wx = phase[1] ? xq[2:0] : 8 - xq[2:0];
  wire [3:0] wy = phase[2] ? yq[2:0] : 8 - yq[2:0];
  reg [7:0] contribution, old;
  reg [10:0] dest;
  reg deposit;
  wire [8:0] total = old + contribution;

  always @(posedge clk) begin
    h0 <= height[resolve && n == 15 ? probe : haddr];
    old <= energy[done ? floor_at : receiver];
    flux <= old;
    dest <= receiver;
    contribution <= wx * wy;
    deposit <= resolve && center != 0 && phase >= 8 && phase <= 14 && !phase[0] && fx >= 0 &&
               fy >= 0 && fx < 64 && fy < 32;
    if (wipe || deposit)
      energy[wipe ? clear_at[10:0] : dest] <= wipe ? 0 : total > 255 ? 255 : total[7:0];
    if (resolve && n == 15 && !done) begin
      phase <= phase + 1'b1;
      case (phase)
        1: center <= h0;
        2: l <= h0;
        3: r <= h0;
        4: t <= pos[10:6] == 0 ? 0 : h0;
        5: b <= pos[10:6] == 31 ? 0 : h0;
        6: begin
          xq <= $signed({1'b0, pos[5:0], 3'b0}) + bend(r, l, center);
          yq <= $signed({1'b0, pos[10:6], 3'b0}) + bend(b, t, center);
        end
        16: begin
          phase <= 0;
          pos <= pos + 1'b1;
          if (&pos) done <= 1;
        end
        default: ;
      endcase
    end
    if (reset || start) begin
      done <= 0;
      phase <= 0;
      pos <= 0;
      deposit <= 0;
    end
  end
endmodule

// Read one folded direction per clock. Delay the center by a row to
// estimate range gradients before overwriting the texel with radiance.
// The last row drains with a synthetic empty neighbor below it.
module mirror_light (
    input wire clk, reset, run,
    output wire [11:0] address,
    input wire [7:0] sample0,
    output reg we,
    output reg [11:0] dest,
    output reg [7:0] color
);
  reg [12:0] scan, idx;
  (* ramstyle = "MLAB" *) reg [15:0] rows[0:63];
  reg [15:0] taps;
  reg push;
  assign address = scan[11:0];
  wire [7:0] mid = taps[7:0];
  wire [5:0] upper = idx < 128 ? 0 : taps[13:8];
  wire [5:0] lower = idx >= 4096 ? 0 : sample0[5:0];
  reg [5:0] last;
  wire [5:0] left = idx[5:0] == 0 ? 0 : last;
  wire [5:0] z = mid[5:0];
  reg signed [6:0] dx, dy;
  reg signed [9:0] slope;
  reg [7:0] cell1, cell2;
  reg edge1, edge2, pass1, pass2;
  reg [11:0] dst1, dst2;
  wire signed [9:0] direct = edge2 ? 27 : slope < -16 ? -16 : slope > 24 ? 24 : slope;
  wire [5:0] lum = 18 + cell2[5:2] + direct;

  always @(posedge clk) begin
    idx <= scan;
    if (reset) begin
      scan <= 0;
      push <= 0;
    end else begin
      push <= run && scan < 4160;
      if (run && scan < 4160) scan <= scan + 1'b1;
    end
    // Read the next column while writing back the previous column.
    // Ignore stale entries until each row has passed the read port.
    taps <= rows[address[5:0]];
    if (push) rows[idx[5:0]] <= {mid, sample0};
    last <= z;
    dx <= $signed({1'b0, z}) - $signed({1'b0, left == 0 ? z : left});
    dy <= $signed({1'b0, lower == 0 ? z : lower}) - $signed({1'b0, upper == 0 ? z : upper});
    cell1 <= mid;
    edge1 <= upper == 0;
    pass1 <= push && idx >= 64;
    dst1 <= idx - 64;
    slope <= dy + dy + dy + dx;
    cell2 <= cell1;
    edge2 <= edge1;
    pass2 <= pass1;
    dst2 <= dst1;
    color <= cell2 == 0 ? 0 : {cell2[7:6], lum};
    we <= pass2;
    dest <= dst2;
    if (reset) begin
      pass1 <= 0;
      pass2 <= 0;
      we <= 0;
    end
  end
endmodule
