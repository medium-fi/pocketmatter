// Streaming separable seven-tap reconstruction. Clip neighbors at depth
// discontinuities to keep a detached droplet from borrowing a distant normal.
module surface #(parameter integer EXTRA = 2694) (
    input wire clk, reset, start, stream,
    input wire [37:0] pixel,
    output reg valid,
    output reg [37:0] sample0,
    output reg signed [5:0] gx, gy
);

  function automatic signed [6:0] delta(input [9:0] a, input [9:0] b);
    reg signed [10:0] d;
    begin
      d = a - b;
      delta = (d > 44 || d < -44) ? -18 : d;
    end
  endfunction

  function automatic signed [5:0] limit(input signed [12:0] a);
    limit = a > 31 ? 31 : a < -31 ? -31 : a[5:0];
  endfunction

  reg [37:0] h[0:6];
  wire [9:0] center = h[3][33:24];
  wire signed [6:0] t[0:6];
  genvar g;
  generate
    for (g = 0; g < 7; g = g + 1) begin : taps
      assign t[g] = delta(h[g][33:24], center);
    end
  endgenerate

  reg signed [9:0] left, right;
  reg [37:0] payload;
  wire signed [10:0] horizontal = right - left;
  wire signed [10:0] mean = right + left;
  wire [9:0] depth = payload[33:24] == 0 ? 0 : $signed({1'b0, payload[33:24]}) + (mean >>> 3);
  wire [18:0] value = {depth, horizontal[9:1]};
  reg [227:0] rows[0:447], past;
  reg [18:0] now0;
  reg [37:0] data0;
  reg [8:0] at, prev;
  wire [132:0] band = {past[113:0], now0};
  wire signed [6:0] d[0:6];
  wire signed [8:0] slopes[0:6];
  wire [9:0] zmid = band[66 +: 10];
  generate
    for (g = 0; g < 7; g = g + 1) begin : taps_v
      assign d[g] = delta(band[g * 19 + 9 +: 10], zmid);
      assign slopes[g] = band[g * 19 +: 9];
    end
  endgenerate

  reg [17:0] count;
  reg s0, s1, s2, emit0;
  reg signed [10:0] above, below;
  reg signed [11:0] a, b;
  reg [37:0] mid;
  integer k;

  always @(posedge clk) begin
    if (stream) begin
      // Share the slope reconstruction between visible grains and
      // water. Ties always shade the opaque surface in the compositor.
      h[0] <= {pixel[37:34], pixel[15:6] > pixel[33:24] ? pixel[15:6] : pixel[33:24],
               pixel[23:0]};
      for (k = 1; k < 7; k = k + 1) h[k] <= h[k - 1];
    end
    s0 <= stream;
    s1 <= s0;
    s2 <= s1;
    payload <= h[3];
    left <= t[6] + t[5] + t[4];
    right <= t[0] + t[1] + t[2];
    if (s1) begin
      past <= rows[at];
      prev <= at;
      at <= at == 447 ? 0 : at + 1'b1;
      now0 <= value;
      data0 <= payload;
    end
    if (s2) begin
      rows[prev] <= {past[189:114], data0, past[94:0], now0};
      count <= count + 1'b1;
    end
    above <= d[6] + d[5] + d[4];
    below <= d[0] + d[1] + d[2];
    a <= slopes[0] + slopes[1] + slopes[2] + slopes[3];
    b <= slopes[4] + slopes[5] + slopes[6] + slopes[3];
    mid <= past[227:190];
    emit0 <= s2 && count >= 1347 && count < 175616 + 1347 + EXTRA;
    sample0 <= mid;
    gx <= limit((a + b) >>> 3);
    gy <= limit((below - above) >>> 1);
    valid <= emit0;
    if (reset || start) begin
      at <= 0;
      count <= 0;
      s0 <= 0;
      s1 <= 0;
      s2 <= 0;
      emit0 <= 0;
      valid <= 0;
    end
  end
endmodule

// Both passes filter the slopes only. In the second pass the kernel widens
// over thick water, leaving the footprint of a single drop on the short taps.
module polish #(
    parameter integer R = 3,
    parameter integer EXTRA = 0
) (
    input wire clk, reset, start, stream,
    input wire [37:0] pixel,
    input wire signed [5:0] dx, dy,
    output reg valid,
    output reg [37:0] center,
    output reg signed [5:0] nx, ny
);
  localparam DELAY = R * 449;
  localparam BITS = R * 38 + 2 * R * 12;
  reg [49:0] line[0:2*R];
  // One column holds R rows of full resolution samples and 2R slope pairs.
  // Distributed RAM leaves all M10Ks available to the solver and renderer.
  (* ramstyle = "MLAB, no_rw_check" *) reg [BITS-1:0] rows[0:447];
  reg [BITS-1:0] past;
  reg [8:0] at, prev;
  reg [17:0] count;
  reg s0, s1, s2, emit0;
  reg [37:0] data0, mid, filtered;
  reg [23:0] bands_h, bands_v;
  reg [11:0] pair1;

  function automatic [11:0] average(input [11:0] a, b, c, d, e, f, g, h);
    reg signed [9:0] x, y;
    begin
      x = $signed(a[11:6]) + $signed(b[11:6]) + $signed(c[11:6]) + $signed(d[11:6]) +
          $signed(e[11:6]) + $signed(f[11:6]) + $signed(g[11:6]) + $signed(h[11:6]) + 4;
      y = $signed(a[5:0]) + $signed(b[5:0]) + $signed(c[5:0]) + $signed(d[5:0]) +
          $signed(e[5:0]) + $signed(f[5:0]) + $signed(g[5:0]) + $signed(h[5:0]) + 4;
      average = {x[8:3], y[8:3]};
    end
  endfunction

  // Offsets +/-1,2,3,3 preserve the small ripples. The second kernel
  // reaches +/-2,3,4,5 to remove the curvature of overlapping splats.
  function automatic [23:0] kernels(input [131:0] window);
    reg [11:0] t[0:10];
    integer k;
    begin
      for (k = 0; k <= 10; k = k + 1) t[k] = window[k*12+:12];
      kernels[11:0] = average(t[2], t[2], t[3], t[4], t[6], t[7], t[8], t[8]);
      kernels[23:12] = average(t[0], t[1], t[2], t[3], t[7], t[8], t[9], t[10]);
    end
  endfunction

  function automatic [11:0] select_slope(input [23:0] bands, input [37:0] p);
    reg signed [6:0] x, y;
    begin
      x = $signed(bands[23:18]) + $signed(bands[11:6]) + 1;
      y = $signed(bands[17:12]) + $signed(bands[5:0]) + 1;
      select_slope = R == 3 || p[33:24] <= p[15:6] || p[23:16] < 16 ? bands[11:0]
                     : p[23:16] < 48 ? {x[6:1], y[6:1]} : bands[23:12];
    end
  endfunction

  wire [12*(2*R+1)-1:0] h, v;
  assign v = {past[24*R-1:0], pair1};
  genvar j;
  generate
    for (j = 0; j <= 2*R; j = j + 1) begin : taps
      assign h[j*12+:12] = line[j][11:0];
    end
  endgenerate

  // The final pass also smooths foam over a fixed seven-pixel footprint.
  function automatic [3:0] smooth_air(input [3:0] a, b, c, d, e, f, g);
    reg [7:0] sum;
    begin
      sum = a + b + c + d + d + e + f + g + 4;
      smooth_air = sum[6:3];
    end
  endfunction

  reg [11:0] older;
  (* ramstyle = "MLAB, no_rw_check" *) reg [11:0] air_rows[0:447];
  wire [3:0] air_h = smooth_air(line[R-3][49:46], line[R-2][49:46], line[R-1][49:46],
                                line[R][49:46], line[R+1][49:46], line[R+2][49:46],
                                line[R+3][49:46]);
  wire [3:0] air_v = smooth_air(past[BITS-115-:4], past[BITS-77-:4], past[BITS-39-:4],
                                past[BITS-1-:4], older[3:0], older[7:4], older[11:8]);
  integer i;

  always @(posedge clk) begin
    if (stream) begin
      line[0] <= {pixel, pixel[33:24] != 0 ? {dx, dy} : 12'b0};
      for (i = 1; i <= 2*R; i = i + 1) line[i] <= line[i - 1];
    end
    s0 <= stream;
    s1 <= s0;
    s2 <= s1;
    data0 <= EXTRA == 0 ? {air_h, line[R][45:12]} : line[R][49:12];
    bands_h <= kernels(h << ((5-R)*12));
    if (s1) begin
      pair1 <= select_slope(bands_h, data0);
      mid <= data0;
      past <= rows[at];
      older <= air_rows[at];
      prev <= at;
      at <= at == 447 ? 0 : at + 1'b1;
    end
    if (s2) begin
      rows[prev] <= {past[BITS-39:24*R], mid, past[24*R-13:0], pair1};
      air_rows[prev] <= {older[7:0], past[BITS-1-:4]};
      count <= count + 1'b1;
    end
    bands_v <= kernels(v << ((5-R)*12));
    filtered <= EXTRA == 0 ? {air_v, past[BITS-5-:34]} : past[BITS-1-:38];
    emit0 <= s2 && count >= DELAY && count < 175616 + DELAY + EXTRA;
    {nx, ny} <= select_slope(bands_v, filtered);
    center <= filtered;
    valid <= emit0;
    if (reset || start) begin
      at <= 0;
      count <= 0;
      s0 <= 0;
      s1 <= 0;
      s2 <= 0;
      emit0 <= 0;
      valid <= 0;
    end
  end
endmodule
