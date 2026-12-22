// Screen-space liquid surface with refracted sampling of the floor plane
// and sphere. The chrome environment is tabulated in sphere-local coordinates.
module light (
    input wire clk, reset, start, raw, present,
    input wire signed [11:0] ca, sa, cp, sp,
    input wire [11:0] inv,
    input wire valid,
    input wire [37:0] sample0,
    input wire signed [5:0] gx, gy,
    output reg we, done,
    output reg [17:0] address,
    output reg [15:0] color,
    output reg [11:0] mirror_at,
    input wire [7:0] mirror,
    output wire [10:0] floor_at,
    input wire [7:0] flux,
    input wire [38:0] marble,
    input wire [27:0] projected_ball,
    input wire basin
);
  reg [11:0] ray[0:4095];
  initial $readmemh("rays_disc.hex", ray);
  reg [31:0] sphere[0:4095];
  reg [31:0] liquid[0:4095];
  reg [13:0] directions[0:4095];
  initial $readmemh("reflection_ray.hex", directions);
  initial begin
    $readmemh("silver.hex", sphere);
    $readmemh("water.hex", liquid);
  end

  reg [8:0] x, y;
  reg [37:0] g[0:10];
  reg [31:0] env[0:10];
  reg [12:0] mask;
  reg [8:0] sx[0:10], sy[0:10];
  reg signed [10:0] u, v;
  reg [37:0] sheet;
  reg [31:0] glass;
  reg [13:0] vector0;
  reg arriving;
  wire water = sheet[33:24] > sheet[15:6] && !raw;

  // Snell offsets are tabulated for the longest path through the fluid.
  function automatic signed [10:0] bend(input signed [5:0] a, input [7:0] t);
    reg signed [9:0] v0;
    begin
      v0 = a;
      bend = t < 26 ? v0 >>> 2 : t < 74 ? v0 >>> 1 : t < 144 ? (v0 + v0 + v0) >>> 2 : v0;
    end
  endfunction

  wire signed [10:0] bendx = water ? bend(glass[13:8], sheet[23:16]) : 11'sd0;
  wire signed [10:0] bendy = water ? bend(glass[7:2], sheet[23:16]) : 11'sd0;
  wire signed [10:0] rx = $signed(vector0[13:7]), ry = $signed(vector0[6:0]);
  reg signed [10:0] lx, ly, hx, hy, stripe;
  reg [10:0] ax, ay;
  reg signed [10:0] hy1;
  reg lit_panel, can_hit;
  reg [7:0] highlight[2:8];
  reg hit[2:8];
  reg signed [11:0] rise0;
  reg [7:0] height[1:8];
  reg signed [10:0] ballx, bally;
  wire signed [10:0] center_x = $signed({1'b0, projected_ball[27:19]});
  wire signed [10:0] center_y = $signed({1'b0, projected_ball[18:10]});
  wire [9:0] ballD = projected_ball[9:0];

  // Camera pose is constant during the stream. Move its offsets off
  // the per-pixel multiply paths and translate before scaling.
  reg signed [10:0] relative_x, relative_y, ground_y;
  reg signed [12:0] world_x, world_z;
  reg signed [11:0] foot_x, foot_z, delta_x, delta_z;
  wire [11:0] shadow_x = delta_x < 0 ? -delta_x : delta_x;
  wire [11:0] shadow_z = delta_z < 0 ? -delta_z : delta_z;
  reg signed [25:0] level;
  reg signed [10:0] fu;
  reg signed [23:0] xc, xs, zc, zs;
  reg signed [11:0] fx, fz;
  wire signed [12:0] floor_v = level >>> 10;

  // A row stores the address of its middle pixel and the circle half-width.
  reg [17:0] disc[0:127];
  initial $readmemh("disc.hex", disc);
  wire [17:0] span = disc[bally[6:0]];
  wire signed [11:0] radial_x = ballx - 35;
  wire [11:0] distance_x = radial_x < 0 ? -radial_x : radial_x;
  reg [11:0] balladdr;
  reg eligible, inside_ball;
  reg [30:0] ball;
  reg [23:0] silver;
  reg [9:0] sd;
  reg [9:0] absx, absz;
  reg [7:0] pattern;
  reg grid;
  reg [23:0] plate;
  reg [9:0] solid_z;
  reg [23:0] base;
  reg [23:0] metal;
  reg [9:0] metal_z;
  wire [5:0] grit = g[7][5:0];
  wire [7:0] grain0 = {grit, 2'b0};
  wire [23:0] gold = {grain0, 8'((grit * 11) >> 2), 8'(grit + 8)};

  // Sand uses the filtered front surface normal and a seeded field
  // of mineral flecks. Clock only on actual pixels so gaps between strips
  // and SDRAM stalls never change a paused image.
  reg [15:0] seed;
  reg signed [9:0] slope_light, light0, light1, light2, light3;
  reg [5:0] dust;
  reg [7:0] dune[4:7];
  wire [7:0] shade = dune[7];
  wire [23:0] ochre = {shade, 8'(((shade * 7) >> 3) - 9), 8'(((shade * 5) >> 3) - 16)};

  always @(posedge clk) begin
    if (reset || start)
      seed <= 16'hb6ad;
    else if (arriving)
      seed <= (seed >> 1) ^ (seed[0] ? 16'hb400 : 0);
    slope_light <= gx * 2 + gy * 3;
    light0 <= 153 + slope_light + ((218 - $signed({1'b0, y})) >>> 2);
    light1 <= light0 - (g[0][1] ? 43 : 0);
    dust <= seed[5:0] ^ seed[13:8] ^ g[0][13:8];
    light2 <= light1 + (dust == 63 ? 48 : dust == 0 ? -43 : $signed({1'b0, dust}) - 32);
    light3 <= light2;
    // Above 192, keep a quarter of each additional step of light.
    dune[4] <= light3 < 64 ? 64 : light3 > 192 ? 144 + (light3 >>> 2) : light3;
    dune[5] <= dune[4];
    dune[6] <= dune[5];
    dune[7] <= dune[6];
  end

  wire [7:0] bg = 8 + (sy[4] >> 5);
  wire [23:0] dark = {8'(bg >> 1), bg, 8'(bg + 11)};
  wire [23:0] tile = grid ? 24'h508397 : pattern[7] ? 24'h536f78 : 24'h142939;
  wire [7:0] thick = g[8][23:16];
  wire wet = g[8][33:24] > solid_z;

  function automatic [7:0] sat(input [10:0] a);
    sat = a >= 255 ? 255 : a[7:0];
  endfunction

  // Mirror off-floor intersections at the tank boundaries before
  // fetching the animated caustic field. This gives the side walls a
  // weaker version of the light reaching the bottom.
  reg [15:0] xpos, zpos;
  reg wall, wall5, floor5, receives_wall;
  reg [23:0] plate6;
  wire [7:0] mist = flux >> 3;
  wire [23:0] haze = {8'd2, 8'(mist + 9), 8'(mist + 20)};
  wire [5:0] bx = ((xpos * 178) >> 10) + 4;
  wire [4:0] bz = (zpos * 178) >> 10;
  assign floor_at = {bz, bx};
  reg [23:0] focused, chrome0, chrome1;
  reg [9:0] sd1, sd2;
  reg receives;
  // Floor coordinates arrive in stage 3. Clip the lit tile in stage 7
  // so the circular rim and the refracted floor refer to the same ray.
  wire [11:0] radius;
  radial_distance #(.W(12)) rim(clk, fx, fz, radius);
  wire [7:0] bg7 = 8 + (sy[7] >> 5);
  wire [23:0] illuminated = !basin || radius < 138 ? focused
                             : radius < 140 ? 24'h0e2430
                             : radius < 144 ? 24'h8feef6
                                            : {8'(bg7 >> 1), bg7, 8'(bg7 + 11)};
  reg [23:0] base9, base10, lit;
  reg wet9, wet10;
  wire [23:0] optical;
  genvar c;
  generate
    for (c = 0; c < 3; c = c + 1) begin : spectral
      liquid_channel #(.C(c)) band(clk, base[c * 8 +: 8], {env[8][14 + c * 6 +: 6], 2'b0},
          env[8][1:0], thick, height[8], highlight[8], hit[8], optical[c * 8 +: 8]);
    end
  endgenerate

  wire [7:0] hot = flux > 64 ? flux - 64 : 0;

  // Live water, whitecaps and grains replace the studio in covered
  // directions. Retain a weaker specular image of the light boxes.
  wire [5:0] shine = mirror[5:0];
  wire [7:0] strength = {shine, 2'b00};
  wire [23:0] reflected = mirror[7] ? {2'b11, shine, strength, 2'b00, shine}
                            : mirror[6]
                                ? {8'(64 + (strength >> 1)), 1'b1, shine, 1'b0, 2'b11, shine}
                                : {2'b00, shine, strength, 8'(96 + (strength >> 1))};

  function automatic [7:0] enamel(input [7:0] metal0, liquid0, input active);
    enamel = active ? sat((metal0[7] ? metal0 >> 1 : metal0 >> 2) + liquid0) : metal0;
  endfunction

  wire [7:0] dot0 = g[8][23:16];
  wire [23:0] dots = {8'(dot0 >> 2), 8'((dot0 * 3) >> 2), dot0};

  // The particle lifetime and distance falloff are already combined.
  // Pipeline interpolation separately from the Fresnel and light sums.
  reg [3:0] foam9, foam10, foam11, air[0:8];
  reg [4:0] hash_a, hash_b, hash_c, pattern0;
  wire [3:0] white = air[1];
  wire [3:0] bubbles = pattern0 < (white >> 2) ? (white > 12 ? 15 : white + 3)
                         : pattern0 < 14         ? white >> 1
                                                 : (white * 3) >> 2;
  reg [23:0] foam_lit;
  (* multstyle = "logic" *) reg [11:0] red_mix, green_mix, blue_mix;
  integer i;

  always @(posedge clk) begin
    arriving <= valid;
    sheet <= sample0;
    glass <= liquid[{gx, gy}];
    vector0 <= directions[{gx, gy}];
    mask <= {mask[11:0], arriving};
    g[0] <= sheet;
    sx[0] <= x;
    sy[0] <= y;
    env[0] <= glass;
    for (i = 1; i < 11; i = i + 1) begin
      g[i] <= g[i - 1];
      env[i] <= env[i - 1];
      sx[i] <= sx[i - 1];
      sy[i] <= sy[i - 1];
    end
    if (arriving) begin
      x <= x == 447 ? 0 : x + 1'b1;
      if (x == 447) y <= y + 1'b1;
    end
    // 11.5 pixels per unit. At the floor, y = -104 in camera-relative pixels.
    world_x <= $signed({1'b0, marble[38:26]}) - 3584;
    world_z <= $signed({1'b0, marble[12:0]}) - (basin ? 3174 : 2048);
    foot_x <= (world_x * 23 + 256) >>> 9;
    foot_z <= (world_z * 23 + 256) >>> 9;
    ground_y <= (cp * 104) >>> 10;
    relative_x <= $signed({1'b0, x}) - center_x + bendx;
    relative_y <= $signed({1'b0, y}) - center_y + bendy;
    u <= $signed({1'b0, x}) - 224 + bendx;
    v <= $signed({1'b0, y}) - 196 + bendy;
    // Screen-space intersections on two planes along the reflected
    // ray. The nearby sphere uses an octagonal silhouette and bands of
    // reflected sky. The distant strip light has a feathered edge.
    lx <= $signed({1'b0, x}) - 224 + rx * 3;
    ly <= $signed({1'b0, y}) - 196 + ry * 3;
    hx <= $signed({1'b0, x}) - center_x + rx;
    hy <= $signed({1'b0, y}) - center_y + ry;
    rise0 <= 296 - $signed({1'b0, y}) + (($signed({1'b0, sheet[33:24]}) - 512) >>> 2);
    height[1] <= rise0 < 0 ? 0 : rise0 > 144 ? 144 : rise0;
    for (i = 2; i <= 8; i = i + 1) height[i] <= height[i - 1];
    stripe <= ly + 178 + (lx >>> 3);
    lit_panel <= lx > -174 && lx < 174 && ly < $signed({1'b0, sy[0]}) - 196;
    can_hit <= present && g[0][33:24] > ballD;
    ax <= hx < 0 ? -hx : hx;
    ay <= hy < 0 ? -hy : hy;
    hy1 <= hy;
    hit[2] <= can_hit && (ax > ay ? ax + (ay >> 1) : ay + (ax >> 1)) < 40;
    if (can_hit && (ax > ay ? ax + (ay >> 1) : ay + (ax >> 1)) < 40)
      highlight[2] <= hy1 < -11 ? 132 : hy1 < 3 ? 50 : hy1 < 8 ? 104 : 12;
    else
      highlight[2] <= !lit_panel                    ? 0
                      : stripe > -5 && stripe < 5   ? 76
                      : stripe > -12 && stripe < 12 ? 38
                      : stripe > -20 && stripe < 20 ? 13
                                                    : 0;
    for (i = 3; i <= 8; i = i + 1) begin
      highlight[i] <= highlight[i - 1];
      hit[i] <= hit[i - 1];
    end
    // 9088 is the texture center in Q8 plus half a texel.
    ballx <= (relative_x * 223 + 9088) >>> 8;
    bally <= (relative_y * 223 + 9088) >>> 8;
    level <= (v - ground_y) * $signed({1'b0, inv});
    fu <= u;
    xc <= fu * ca;
    xs <= fu * sa;
    zc <= floor_v * ca;
    zs <= floor_v * sa;
    fx <= (xc + zs) >>> 10;
    fz <= (zc - xs) >>> 10;
    wall <= (fx > 163 || fx < -163 || fz > 94 || fz < -94) && !raw && g[3][33:24] > g[3][15:6];
    xpos <= fx < -161 ? -161 - fx : fx > 161 ? 483 - fx : fx + 161;
    // Match the basin's padded Z axis in field.sv. Its center is
    // 143 floor pixels from the edge plus four 11.5-pixel rows.
    zpos <= basin ? (fz + 189) >>> 1
                  : fz < -92 ? -92 - fz : fz > 92 ? 276 - fz : fz + 92;
    delta_x <= fx - foot_x;
    delta_z <= fz - foot_z;
    absx <= fx < 0 ? -fx : fx;
    absz <= fz < 0 ? -fz : fz;
    pattern <= {fx[5] ^ fz[5], fx[4:2], fz[4:1]};
    grid <= fx[4:0] == 0 || fz[4:0] == 0;
    if (!basin && (absx > 163 || absz > 94))
      plate <= dark;
    else if (!basin && (absx >= 160 || absz >= 91))
      plate <= 24'h8feef6;
    else if (!basin && (absx >= 158 || absz >= 89))
      plate <= 24'h0e2430;
    else if (present && shadow_x + shadow_z < 42)
      plate <= marble[25:13] > 2304
                   ? {1'b0, tile[23:17], 1'b0, tile[15:9], 1'b0, tile[7:1]}
                   : {2'b0, tile[23:18], 2'b0, tile[15:10], 2'b0, tile[7:2]};
    else
      plate <= tile;
    eligible <= bally >= 0 && bally < 71 && distance_x <= span[5:0];
    balladdr <= span[17:6] + radial_x;
    mirror_at <= ray[balladdr];
    ball <= sphere[balladdr][30:0];
    inside_ball <= eligible && present;
    silver <= ball[23:0];
    sd <=
        inside_ball && ball[30:24] != 0 ? ballD + ball[30:24] + ((ball[30:24] * 5) >> 5) : 0;
    metal <= silver;
    metal_z <= sd;
    // mirror_at = stage 3, reflected texel = stage 5.
    // floor_at = stage 4, flux = stage 6.
    wall5 <= wall;
    floor5 <= basin || absx < 158 && absz < 89;
    receives <= floor5;
    receives_wall <= wall5;
    plate6 <= plate;
    focused <= receives        ? {sat(plate6[23:16] + (hot >> 1)), sat(plate6[15:8] + hot),
                                  sat(plate6[7:0] + hot + (hot >> 2))}
               : receives_wall ? haze
                               : plate6;
    chrome0 <= {enamel(metal[23:16], reflected[23:16], |mirror),
                enamel(metal[15:8], reflected[15:8], |mirror),
                enamel(metal[7:0], reflected[7:0], |mirror)};
    sd1 <= metal_z;
    sd2 <= sd1;
    chrome1 <= chrome0;
    solid_z <= sd2 > g[7][15:6] ? sd2 : g[7][15:6];
    base <= sd2 > g[7][15:6] ? chrome1 : g[7][15:6] != 0 ? (raw ? gold : ochre) : illuminated;
    base9 <= raw && wet ? dots : base;
    base10 <= base9;
    wet9 <= wet && !raw;
    wet10 <= wet9;
    lit <= wet10 ? optical : base10;
    // A deterministic dither on the foam layer alone. Depth moves the
    // highlights with the wave and keeps a paused view stable.
    hash_a <= x * 13 + y * 29;
    hash_b <= x * 7 - y * 17;
    hash_c <= sheet[30:26] * 11;
    pattern0 <= hash_a ^ hash_b ^ hash_c;
    // Thin sheets keep the full crest. Fade older foam over deep water.
    air[0] <= sheet[37:34] > sheet[23:21] ? sheet[37:34] - sheet[23:21] : 0;
    air[1] <= air[0];
    air[2] <= bubbles;
    for (i = 3; i <= 8; i = i + 1) air[i] <= air[i - 1];
    foam9 <= wet && !raw ? air[8] : 0;
    foam10 <= foam9;
    foam11 <= foam10;
    red_mix <= (8'hff - lit[23:16]) * foam11;
    green_mix <= (8'hff - lit[15:8]) * foam11;
    blue_mix <= (8'hff - lit[7:0]) * foam11;
    foam_lit <= lit;
    we <= mask[12];
    color <= {5'((foam_lit[23:16] + red_mix[11:4]) >> 3),
              6'((foam_lit[15:8] + green_mix[11:4]) >> 2),
              5'((foam_lit[7:0] + blue_mix[11:4]) >> 3)};
    if (we) address <= address + 1'b1;
    done <= we && address == 175615;
    if (reset || start) begin
      arriving <= 0;
      mask <= 0;
      we <= 0;
      done <= 0;
      x <= 0;
      y <= 0;
      address <= 0;
    end
  end
endmodule

// Beer-like channel attenuation and in-scattering, followed by the
// reflected light and a four-level Fresnel weight on transmission.
module liquid_channel #(parameter integer C = 0) (
    input wire clk,
    input wire [7:0] ground, glow,
    input wire [1:0] fresnel,
    input wire [7:0] thick, height, highlight,
    input wire hit,
    output wire [7:0] result
);
  reg [8:0] scatter, atten, reflection0, reflection1;
  reg [1:0] f0, f1;
  reg [9:0] trans;
  wire [11:0] triple = trans + trans + trans;
  wire [10:0] total = reflection1 + (f1 == 0   ? trans
                                       : f1 == 1 ? triple >> 2
                                       : f1 == 2 ? trans >> 1
                                                 : trans >> 2);
  // Same highlight response as the sand, applied before the foam mix.
  wire [10:0] shoulder = total > 192 ? 144 + (total >> 2) : total;
  assign result = shoulder > 255 ? 255 : shoulder[7:0];

  always @(posedge clk) begin
    scatter <= C == 2   ? 0
               : C == 1 ? (thick >> 4) + (height >> 1) + 3
                        : (thick >> 3) + (height >> 1) + 8;
    if (C == 2)
      atten <= thick > 120 ? ground >> 3 : thick > 54 ? ground >> 2 : ground >> 1;
    else if (C == 1 && thick > 54)
      atten <= thick > 120 ? ground >> 1 : (ground * 5) >> 3;
    else
      atten <= (ground * 3) >> 2;
    reflection0 <= highlight + (hit ? glow >> 2 : glow);
    reflection1 <= reflection0;
    f0 <= fresnel;
    f1 <= f0;
    trans <= scatter + atten;
  end
endmodule
