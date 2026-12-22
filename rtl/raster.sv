// Freeze an orthographic projection, then process 49 eight-line strips.
// Once projection is finished the solver can update every particle again.
module raster #(parameter integer TAIL_PIXELS = 4096) (
    input wire clk, reset, start, stall, raw,
    input wire signed [11:0] ca, sa, cp, sp,
    output wire [12:0] read_id,
    input wire [70:0] sample_data,
    input wire [3:0] foam,
    output wire holding,
    output reg stream,
    output wire [37:0] pixel,
    input wire [11:0] mirror_at,
    output wire [7:0] mirror,
    input wire [10:0] floor_at,
    output wire [7:0] flux,
    input wire [38:0] marble,
    output reg [27:0] projected_ball,
    input wire basin
);
  reg tail0;
  reg [2:0] select0;
  wire [37:0] stripe[0:7];
  assign pixel = tail0 ? 0 : stripe[select0];
  localparam IDLE = 0, COPY = 1, ZERO = 2, LOOK = 3, TEST = 4, DRAW = 5, SETUP = 6, WAIT0 = 7,
             READ = 8, TAIL = 9, LIGHTS = 10, WIPE = 11;
  reg [3:0] state;
  reg [12:0] index;
  reg [3:0] micro;
  assign read_id = index;
  wire map_done;
  wire capture = state == COPY && micro == 9;

  // Return positions to camera units. 52429/65536 gives the correctly
  // rounded 4/5 conversion over the full coordinate range.
  function automatic [12:0] shrink(input [13:0] q);
    shrink = (q * 16'd52429 + 32768) >> 16;
  endfunction

  reg [39:0] point1;

  always @(posedge clk)
    point1 <= {sample_data[70], shrink(sample_data[69:56]), shrink({1'b0, sample_data[55:43]}),
               shrink({1'b0, sample_data[42:30]})};

  // Reuse the particle projector during the atlas clear. Latch the
  // camera-space marble once, before the first reflection deposit.
  always @(posedge clk)
    if (state == WIPE && index == 32) projected_ball <= {px, py, pd};
  wire signed [10:0] relx = $signed({1'b0, px}) - $signed({1'b0, projected_ball[27:19]});
  wire signed [10:0] rely = $signed({1'b0, py}) - $signed({1'b0, projected_ball[18:10]});
  wire signed [10:0] relz = ($signed({1'b0, pd}) - $signed({1'b0, projected_ball[9:0]})) >>> 1;

  field atlas(clk, reset, start, state == WIPE, index[11:0], capture, point1, foam, relx, rely,
      relz, state == LIGHTS, mirror_at, mirror, floor_at, flux, map_done, basin);
  assign holding = state == WIPE || state == COPY || start;
  reg signed [14:0] x, y, z;
  reg signed [26:0] xc, zs, xs, zc, yp, yc;
  reg signed [15:0] u, w, sy, depth;
  reg signed [15:0] py0, py1, yd, ys;
  reg signed [27:0] vsin, vcos;
  reg [7:0] sands;
  // 11.5 display pixels per nominal spacing. Retain a signed two-bit
  // residue at each projected center for quarter-pixel water coverage.
  reg [36:0] quartet[0:3];
  reg signed [12:0] qx, qy;
  reg [9:0] pd;

  // Use the spare projection cycle before microstep seven. Both
  // the reflection field and the strip RAM see the same center.
  always @(posedge clk) begin
    qx <= (u * 23 + 64) >>> 7;
    qy <= (sy * 23 + 64) >>> 7;
    pd <= 512 + ((depth * 23 + 128) >>> 8);
  end

  wire [8:0] px = 224 + ((qx + 2) >>> 2);
  wire signed [11:0] py_full = 196 + ((qy + 2) >>> 2);
  wire [8:0] py = py_full < 0 ? 0 : py_full[8:0];
  wire [38:0] point0 = state == WIPE ? marble : point1[38:0];

  always @(posedge clk) begin
    // sample_data is synchronous. No camera changes until the frame is posted.
    x <= $signed({1'b0, point0[38:26]}) - 3584;
    y <= $signed({1'b0, point0[25:13]}) - 2304;
    z <= $signed({1'b0, point0[12:0]}) - (basin ? 3174 : 2048);
    sands <= {sands[6:0], point1[39]};
    xc <= x * ca;
    zs <= z * sa;
    xs <= x * sa;
    zc <= z * ca;
    yp <= y * sp;
    yc <= y * cp;
    w <= (xs + zc) >>> 10;
    py0 <= (xc - zs) >>> 10;
    yd <= yp >>> 10;
    ys <= yc >>> 10;
    vsin <= w * sp;
    vcos <= w * cp;
    py1 <= py0;
    yd1 <= yd;
    ys1 <= ys;
    sy <= (vsin >>> 10) - ys1;
    depth <= (vcos >>> 10) + yd1;
    u <= py1;
  end

  reg signed [15:0] yd1, ys1;
  reg [8:0] top;
  reg [12:0] seq;
  reg [5:0] group0, leftmost, rightmost;
  reg [2:0] drain;
  reg [2:0] row;

  // Fetch four centers per tick and reject the whole group when possible.
  // Keep increasing particle order so depth ties match the scalar renderer.
  // q always has the next quartet while TEST consumes this one.
  // Register the visibility mask and centers together. The RAM output
  // no longer feeds selection, pixel offsets and a new address in one tick.
  reg [3:0] remaining;
  wire [3:0] hit;
  wire advance = state == TEST && remaining == 0;
  wire [1:0] choice = remaining[0] ? 0 : remaining[1] ? 1 : remaining[2] ? 2 : 3;
  reg [36:0] part;
  wire [10:0] fetch = state == ZERO ? 0 : index[12:2] + (advance ? 2 : 1);
  genvar slot;
  generate
    for (slot = 0; slot < 4; slot = slot + 1) begin : centers
      (* ramstyle = "M10K, no_rw_check" *) reg [36:0] projected[0:2047];
      reg [36:0] q;
      always @(posedge clk) begin
        if (capture && index[1:0] == slot)
          projected[index[12:2]] <= {foam, qx[1:0], qy[1:0], sands[4], px, py, pd};
        q <= projected[fetch];
      end
      always @(posedge clk)
        if (state == LOOK || advance) quartet[slot] <= q;
      wire [4:0] radius0 = raw ? 5 : q[28] ? 8 : 9;
      assign hit[slot] = q[18:10] + radius0 >= top && q[18:10] <= top + 7 + radius0;
    end
  endgenerate

  wire grain = part[28];
  wire [8:0] sx = part[27:19], cy = part[18:10];
  wire [9:0] sd = part[9:0];
  wire fine = raw;
  wire [4:0] r = fine ? 5 : grain ? 8 : 9;
  wire [9:0] cy0 = {1'b0, cy} + r;

  wire [8:0] sy0 = top + row;
  wire [8:0] group_addr = row * 56 + group0;
  wire signed [5:0] dx0 = {group0, 3'b0} - sx, dy0 = sy0 - cy;
  wire [8:0] begin_x = sx - r, end_x = sx + r;

  // Eight banks of 448 words use the same block count as four deeper
  // banks. Share each two-port grain table between a pair of lanes.
  wire [7:0] key[0:7];
  wire [11:0] detail[0:7];
  genvar bank;
  generate
    for (bank = 0; bank < 8; bank = bank + 1) begin : banks
      if (bank % 2 == 0) begin : pair
        caps pair_rom(clk, key[bank], key[bank + 1], detail[bank], detail[bank + 1]);
      end
      raster_bank #(.BANK(bank)) lane(clk, reset, state == READ, state == DRAW, state == ZERO,
          seq[11:0], group_addr, dx0, dy0, part[32:29], part[36:33], fine, sd, raw, grain, key[bank],
          detail[bank], stripe[bank]);
    end
  endgenerate

  always @(posedge clk) begin
    select0 <= seq[2:0];
    tail0 <= state == TAIL;
    stream <= state == READ || (state == TAIL && !stall);
    if (reset) begin
      state <= IDLE;
      stream <= 0;
      micro <= 0;
    end else
      case (state)
        IDLE:
          if (start) begin
            state <= WIPE;
            index <= 0;
            micro <= 0;
            top <= 0;
          end
        WIPE: begin
          index <= index + 1'b1;
          if (index == 4095) begin
            state <= COPY;
            index <= 0;
          end
        end
        COPY: begin
          micro <= micro + 1'b1;
          if (&micro) begin
            index <= index + 1'b1;
            if (index == 8191) begin
              state <= LIGHTS;
              index <= 0;
              seq <= 0;
            end
          end
        end
        LIGHTS:
          if (map_done)
            state <= ZERO;
        ZERO: begin
          seq <= seq + 1'b1;
          if (seq == 447) begin
            index <= 0;
            state <= LOOK;
          end
        end
        LOOK: begin
          remaining <= hit;
          state <= TEST;
        end
        TEST: begin
          drain <= 5;
          if (|remaining) begin
            part <= quartet[choice];
            remaining <= remaining & (remaining - 1'b1);
            state <= SETUP;
          end else begin
            remaining <= hit;
            index <= index + 4;
            state <= index == 8188 ? WAIT0 : TEST;
          end
        end
        // Use the old post-draw idle slot here instead. Inter-particle
        // spacing and the strip read-modify-write hazard distance stay fixed.
        SETUP: begin
          row <= cy > top + r ? cy - top - r : 0;
          group0 <= begin_x[8:3];
          leftmost <= begin_x[8:3];
          rightmost <= end_x[8:3];
          state <= DRAW;
        end
        DRAW: begin
          if (group0 == rightmost) begin
            group0 <= leftmost;
            if (row == 7 || sy0 >= cy0) begin
              state <= TEST;
            end else
              row <= row + 1'b1;
          end else
            group0 <= group0 + 1'b1;
        end
        WAIT0:
          if (drain != 0)
            drain <= drain - 1'b1;
          else if (!stall) begin
            seq <= 0;
            state <= READ;
          end
        READ: begin
          seq <= seq + 1'b1;
          if (seq == 3583) begin
            top <= top + 8;
            seq <= 0;
            state <= top == 384 ? TAIL : ZERO;
          end
        end
        // Padding has no strip RAM dependency. Pause it between pixels
        // so the final strip and the filter delay need not fit together.
        TAIL:
          if (!stall) begin
            seq <= seq + 1'b1;
            if (seq == TAIL_PIXELS - 1) state <= IDLE;
          end
        default: state <= IDLE;
      endcase
  end
endmodule

// Integer hemispheres remain available for the particle view.
module caps (
    input wire clk,
    input wire [7:0] a, b,
    output reg [11:0] p, q
);
  reg [11:0] table0[0:255];
  initial $readmemh("dome.hex", table0);

  always @(posedge clk) begin
    p <= table0[a];
    q <= table0[b];
  end
endmodule

module raster_bank #(parameter integer BANK = 0) (
    input wire clk, reset, reading, drawing, clearing,
    input wire [11:0] seq,
    input wire [8:0] group_addr,
    input wire signed [5:0] dx0, dy0,
    input wire [3:0] sub, foam,
    input wire fine,
    input wire [9:0] sd,
    input wire raw, grain,
    output wire [7:0] key,
    input wire [11:0] detail,
    output wire [37:0] pixel
);

  // Match the two's-complement bits as unsigned bytes. Quartus 18.1
  // otherwise sign-extends negative offsets against the positive case
  // labels and clips all but one quadrant of each water droplet.
  function automatic [11:0] square(input [7:0] offset);
    begin
      case (offset)
        8'd0: square = 12'd0;
        8'd255, 8'd1:
          square = 12'd1;
        8'd254, 8'd2:
          square = 12'd4;
        8'd253, 8'd3:
          square = 12'd9;
        8'd252, 8'd4:
          square = 12'd16;
        8'd251, 8'd5:
          square = 12'd25;
        8'd250, 8'd6:
          square = 12'd36;
        8'd249, 8'd7:
          square = 12'd49;
        8'd248, 8'd8:
          square = 12'd64;
        8'd247, 8'd9:
          square = 12'd81;
        8'd246, 8'd10:
          square = 12'd100;
        8'd245, 8'd11:
          square = 12'd121;
        8'd244, 8'd12:
          square = 12'd144;
        8'd243, 8'd13:
          square = 12'd169;
        8'd242, 8'd14:
          square = 12'd196;
        8'd241, 8'd15:
          square = 12'd225;
        8'd240, 8'd16:
          square = 12'd256;
        8'd239, 8'd17:
          square = 12'd289;
        8'd238, 8'd18:
          square = 12'd324;
        8'd237, 8'd19:
          square = 12'd361;
        8'd236, 8'd20:
          square = 12'd400;
        8'd235, 8'd21:
          square = 12'd441;
        8'd234, 8'd22:
          square = 12'd484;
        8'd233, 8'd23:
          square = 12'd529;
        8'd232, 8'd24:
          square = 12'd576;
        8'd231, 8'd25:
          square = 12'd625;
        8'd230, 8'd26:
          square = 12'd676;
        8'd229, 8'd27:
          square = 12'd729;
        8'd228, 8'd28:
          square = 12'd784;
        8'd227, 8'd29:
          square = 12'd841;
        8'd226, 8'd30:
          square = 12'd900;
        8'd225, 8'd31:
          square = 12'd961;
        8'd224, 8'd32:
          square = 12'd1024;
        8'd223, 8'd33:
          square = 12'd1089;
        8'd222, 8'd34:
          square = 12'd1156;
        8'd221, 8'd35:
          square = 12'd1225;
        8'd220, 8'd36:
          square = 12'd1296;
        8'd219, 8'd37:
          square = 12'd1369;
        8'd218, 8'd38:
          square = 12'd1444;
        8'd217, 8'd39:
          square = 12'd1521;
        8'd216, 8'd40:
          square = 12'd1600;
        8'd215, 8'd41:
          square = 12'd1681;
        8'd214, 8'd42:
          square = 12'd1764;
        8'd213, 8'd43:
          square = 12'd1849;
        8'd212, 8'd44:
          square = 12'd1936;
        8'd211, 8'd45:
          square = 12'd2025;
        default: square = 12'd2048;
      endcase
    end
  endfunction

  (* ramstyle = "M10K, no_rw_check" *) reg [37:0] strip[0:447];
  reg [37:0] prior;
  wire signed [5:0] dx = dx0 + BANK;
  reg signed [7:0] xq, yq;
  reg [11:0] xx, yy, hemisphere;
  reg [12:0] dist2;
  reg [8:0] addr[0:3];
  reg [9:0] depth0[0:2];
  reg [3:0] life[0:2];
  reg [2:0] small0;
  reg [3:0] strobe, material;
  reg [7:0] key0;
  reg clipped, skip;
  wire [3:0] kx = dx + 8, ky = dy0 + 8;
  assign key = key0;

  // Radial paraboloid, radius 36 quarter pixels. An inner patch of
  // entrained air fades radially as well as in simulation time.
  // Spend adders on the eight constant products. The full-width
  // accumulated scale is important before shifting away low bits.
  wire [12:0] rise = 13'd1360 - dist2;
  wire [15:0] profile5 = {rise, 2'b00} + rise;
  wire [17:0] profile25 = {dist2, 4'b0} + {dist2, 3'b0} + dist2;
  wire [5:0] height = dist2 > 1296 ? 0 : 1 + profile5[15:9];
  wire [4:0] falloff = profile25[15:11];
  wire [3:0] white = life[2] > falloff ? life[2] - falloff : 0;
  reg [11:0] cap;
  reg [3:0] white0;
  reg [9:0] front;
  wire [9:0] old_z = prior[33:24], old_g = prior[15:6];
  wire [7:0] old_t = prior[23:16];
  wire [8:0] thick = old_t + cap[11:6];
  wire [37:0] updated = material[3] ? {prior[37:16],
                                         (front > old_g ? {front, cap[5:0]} : prior[15:0])}
                                      : {(front > old_z ? {white0, front} : prior[37:24]),
                                         (raw        ? (front > old_z ? {cap[5:0], 2'b0} : old_t)
                                          : thick[8] ? 8'hff
                                                     : thick[7:0]),
                                         prior[15:0]};
  integer j;

  always @(posedge clk) begin
    xq <= dx * 4 - $signed(sub[3:2]);
    yq <= dy0 * 4 - $signed(sub[1:0]);
    key0 <= {ky, kx};
    clipped <= dx < -5 || dx > 5;
    xx <= square(xq);
    yy <= square(yq);
    dist2 <= xx + yy;
    if (skip)
      hemisphere <= 0;
    else
      hemisphere <= detail;
    skip <= clipped;
    addr[0] <= group_addr;
    life[0] <= foam;
    depth0[0] <= sd;
    for (j = 1; j < 3; j = j + 1) begin
      addr[j] <= addr[j - 1];
      life[j] <= life[j - 1];
      depth0[j] <= depth0[j - 1];
    end
    addr[3] <= addr[2];
    material <= {material[2:0], grain};
    small0 <= {small0[1:0], fine};
    strobe <= {strobe[2:0], drawing};
    // The opaque layer shares subpixel coverage and the continuous
    // depth envelope. Bit 1 marks eroded castle sand.
    cap <= small0[2]                     ? hemisphere
           : material[2] && dist2 > 1024 ? 0
                                         : {height, 4'b0, material[2] && life[2][1], 1'b0};
    white0 <= small0[2] ? 0 : white;
    front <= depth0[2] + (small0[2] ? hemisphere[11:6] : height);
    prior <= strip[reading ? seq[11:3] : addr[2]];
    if (clearing || (strobe[3] && cap != 0))
      strip[clearing ? seq[8:0] : addr[3]] <= clearing ? 0 : updated;
    if (reset) strobe <= 0;
  end
  assign pixel = prior;
endmodule
