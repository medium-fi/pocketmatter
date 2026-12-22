// Separable, two-colour highlight spread at the 12.288 MHz display clock.
// One wide circular memory holds six lines of radiance and three of RGB.
// Every entry, including blanking and sync, has the same center delay.
module optics (
    input wire pix, active, hs, vs,
    input wire [23:0] pixel,
    input wire [8:0] x, y,
    output reg on, line0, frame0,
    output reg [23:0] base,
    output reg [8:0] u, v
);

  function automatic [4:0] excess(input [7:0] a);
    excess = a > 156 ? (a - 156) >> 2 : 0;
  endfunction

  reg [44:0] pipe[0:8];
  reg [4:0] r[0:16], b[0:16];
  reg [9:0] rc, bc, rf, bf;
  reg [7:0] red, blue;
  reg [44:0] center;
  reg [8:0] ptr = 0, prev;
  reg [230:0] rows[0:511];
  reg [230:0] data;
  wire [7:0] r1, r2, r3, r4, r5, r6, b1, b2, b3, b4, b5, b6;
  wire [44:0] mid;
  assign {r6, b6, r5, b5, r4, b4, r3, b3, r2, b2, r1, b1} = data[95:0];
  assign mid = data[230:186];
  reg [12:0] hr, hb;
  reg [44:0] main;

  function automatic [7:0] sat(input [10:0] x0);
    sat = x0 > 255 ? 255 : x0[7:0];
  endfunction

  integer j;

  always @(posedge pix) begin
    pipe[0] <= {active, hs, vs, x, y, pixel};
    for (j = 1; j <= 8; j = j + 1) pipe[j] <= pipe[j - 1];
    r[0] <= active ? excess(pixel[23:16]) : 0;
    b[0] <= active ? excess(pixel[7:0]) : 0;
    for (j = 1; j <= 16; j = j + 1) begin
      r[j] <= r[j - 1];
      b[j] <= b[j - 1];
    end
    rc <= (r[7] + r[8] + r[9]) * 4 + (r[6] + r[10]) * 2;
    bc <= (b[7] + b[8] + b[9]) * 4 + (b[6] + b[10]) * 2;
    rf <= r[0] + r[2] + r[4] + r[5] + r[11] + r[12] + r[14] + r[16];
    bf <= b[0] + b[2] + b[4] + b[5] + b[11] + b[12] + b[14] + b[16];
    center <= pipe[8];
    red <= (rc + rf) >> 2;
    blue <= (bc + bf) >> 2;
    ptr <= ptr == 511 ? 0 : ptr + 1'b1;
    prev <= ptr;
    data <= rows[ptr];
    rows[prev] <= {data[185:96], center1, data[79:0], red1, blue1};
    center1 <= center;
    red1 <= red;
    blue1 <= blue;
    main <= mid;
    hr <= red1 + r6 + (r1 + r5) * 2 + (r2 + r4) * 3 + r3 * 4;
    hb <= blue1 + b6 + (b1 + b5) * 2 + (b2 + b4) * 3 + b3 * 4;
    {on, line0, frame0, u, v} <= main[44:24];
    base <= {sat(main[23:16] + (hr >> 5) + (hb >> 7)),
             sat(main[15:8] + ((hr * 3) >> 7) + (hb >> 5)),
             sat(main[7:0] + ((hb * 3) >> 6) + (hr >> 7))};
  end

  reg [44:0] center1;
  reg [7:0] red1, blue1;
endmodule
