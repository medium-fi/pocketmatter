// 12.288 MHz, 48 kHz stereo. The same datapath visits 32 voices once
// per sample. Only the 32 x 63 bit voice histories need local scratch RAM.
module material_sound (
    input wire clk, reset, frame,
    input wire [98:0] packet,
    input wire [2:0] exposure,
    output wire lrck,
    output reg dac
);
  reg [7:0] sub;
  wire [4:0] slot = sub[7:3];
  wire [2:0] phase = sub[2:0];
  assign lrck = sub[7];

  // A committed page presents one complete set of measurements. Snapshot
  // it at the next audio boundary. A repeated video page cannot re-strike
  // the marble. Positive changes in submerged contacts excite the plunk.
  reg pending, knock;
  reg [98:0] capture;
  reg [13:0] lflow, rflow, sift, previous;
  reg [7:0] splash, spray, grit;
  reg [6:0] entry;
  reg [7:0] crest, spill, burst;

  function automatic [7:0] cap(input [13:0] n);
    cap = |n[13:8] ? 255 : n[7:0];
  endfunction

  wire [13:0] ball = capture[69:56];
  wire [13:0] rise = ball - previous;

  // Short swarms follow a sudden increase in impacts or breaking crests.
  // A quiet frame releases the sound without starting any new bubbles.
  wire [7:0] walls = cap(capture[41:28]), air = cap(capture[55:42]);
  wire [7:0] impact = walls > splash ? walls - splash : 0;
  wire [7:0] breaking = air > spray ? air - spray : 0;
  wire [9:0] swarm = (burst >> 1) + impact + breaking;
  wire [7:0] foam = spray > 50 ? spray - 50 : 0;
  wire [7:0] slap = splash > 84 ? 84 : splash;
  wire [7:0] grain = grit > 10 ? grit - 10 : 0;

  always @(posedge clk) begin
    if (reset) begin
      pending <= 0;
      knock <= 0;
      capture <= 0;
      previous <= 0;
      crest <= 0;
      spill <= 0;
      burst <= 0;
      lflow <= 0;
      rflow <= 0;
      sift <= 0;
      splash <= 0;
      spray <= 0;
      grit <= 0;
      entry <= 0;
    end else begin
      if (sub == 255) begin
        knock <= pending && capture[98];
        pending <= 0;
        if (pending) begin
          lflow <= capture[13:0];
          rflow <= capture[27:14];
          splash <= walls;
          spray <= air;
          crest <= impact;
          spill <= breaking;
          burst <= (walls == 0 && air == 0) ? 0 : swarm > 255 ? 255 : swarm[7:0];
          entry <= ball <= previous ? 0 : rise > 127 ? 127 : rise[6:0];
          previous <= ball;
          sift <= capture[83:70];
          grit <= cap(capture[97:84]);
        end
      end
      if (frame) begin
        pending <= 1;
        capture <= packet;
      end
    end
  end

  // Friction voices use two cascaded low-pass filters. For grains the
  // third word stores a second envelope so each onset builds gradually.
  // Impulse voices reuse those words for phase, pitch and pitch bend.
  (* ramstyle = "MLAB, no_rw_check" *) reg [62:0] bank[0:31];
  reg signed [15:0] a, b, c;
  reg [14:0] env;
  reg first;
  reg [31:0] rng, r;
  wire [31:0] r1 = rng ^ (rng << 13);
  wire [31:0] r2 = r1 ^ (r1 >> 17);
  wire [11:0] pitch = r[31:20];
  wire [9:0] variety = r[19:10] ^ r[29:20];
  wire [13:0] flow = slot[0] ? rflow : lflow;
  wire [16:0] rush = flow + (flow >> 1) + slap * 48 + (crest > 64 ? 64 : crest) * 32 + entry * 80;
  wire [15:0] fizz = spray * 6 + slap * 8 + burst * 10 + entry * 16;
  wire [14:0] sand = (sift >> 3) + grit * 3;
  wire [14:0] goal = slot < 2   ? (rush > 30000 ? 30000 : rush)
                       : slot < 4 ? (fizz > 12000 ? 12000 : fizz)
                                  : (sand > 4096 ? 4096 : sand);

  wire signed [16:0] gap = $signed({1'b0, goal}) - $signed({1'b0, env});
  wire signed [16:0] ramp = gap > 0 ? (gap + 511) >>> 9 : gap >>> 11;
  wire grains = slot >= 24 && slot < 28;
  wire [2:0] speed = slot < 2 ? 4 : slot < 4 ? 2 : grains && slot >= 26 ? 2 : 3;

  // Soft pour. Two pairs of filtered grains with ~1.3 ms attack smoothing.
  wire signed [16:0] distance0 = $signed({1'b0, env}) - c;
  wire signed [15:0] swell = c + (distance0 > 0 ? (distance0 + 63) >>> 6 : distance0 >>> 6);
  wire signed [15:0] level = grains ? c : $signed({1'b0, env});
  wire signed [16:0] da = $signed(r[15:0]) - a, db = a - b, dc = b - c;
  wire signed [15:0] low = a + (da >>> speed), band = b + (db >>> speed),
                       slow = c + (dc >>> (speed + 2));

  // Stochastic excitation. Random bits choose onset, size and energy.
  // No oscillator restarts at a nonzero amplitude. Delay constants are
  // binary shifts. Pitch is in turns/65536 per sample.
  reg [13:0] rate, gain;
  reg [12:0] freq;
  reg [9:0] bend;
  reg [3:0] decay;

  always @* begin
    bend = 0;
    if (slot < 10) begin  // large bubbles
      rate = (slap >> 2) + crest * 3 + (spill >> 1) + entry * 4;
      freq = 190 + (pitch >> 3);
      gain = 670 + variety;
      decay = 9;
      bend = freq >> 3;
    end else if (slot < 18) begin
      rate = foam + slap + burst * 2 + crest * 5 + entry * 8;
      freq = 720 + (pitch >> 2);
      gain = 360 + (variety >> 1) + burst * 2;
      decay = 8;
      bend = freq >> 3;
    end else if (slot < 24) begin
      rate = foam * 3 + slap + burst * 5 + crest * 8 + entry * 10;
      freq = 1570 + pitch;
      gain = 130 + (variety >> 1) + burst;
      decay = 6;
      bend = freq >> 4;
    end else if (slot < 28) begin  // dry grain impacts
      rate = (sift >> 1) + grain * 6;
      freq = 0;
      gain = 190 + (variety >> 2) + grain;
      decay = 8;
    end else if (slot < 30) begin  // immersion or a sharp wave slap
      rate = entry > 20 ? entry * 40 : crest > 27 ? crest * 4 : 0;
      freq = 166 + (pitch >> 4);
      gain = 1600 + variety;
      decay = 10;
      bend = freq >> 3;
    end else begin  // two modes of the tank on a hard landing
      rate = 0;
      freq = slot == 30 ? 348 : 876;
      gain = slot == 30 ? 7150 : 2870;
      decay = slot == 30 ? 10 : 9;
    end
  end

  wire fire = env == 0 && (slot >= 30 ? knock : r[19:0] < rate);
  wire [14:0] next_env = env == 0 ? 0 : env - (env >> decay) - 1'b1;
  wire [15:0] next_phase = a + b - c;
  wire [15:0] next_bend = c == 0 ? 0 : c - 1'b1;
  wire [15:0] magnitude = a < 0 ? -a : a;
  wire signed [16:0] curve = 17'sd32768 - $signed({1'b0, magnitude});
  reg signed [32:0] parabola;
  reg signed [16:0] wave;
  reg signed [32:0] product;
  reg signed [16:0] contribution;
  reg signed [21:0] mix_l, mix_r;
  reg [15:0] shifter, right_word;

  // A lightly damped tank resonance on each channel, about 480 Hz.
  // Phase 6 of the last voice updates the filter. Phase 7 combines the
  // dry and resonant paths. Four extra fractional bits avoid a DC tail.
  wire signed [21:0] colored_l, colored_r;

  tank_mode left(clk, reset, sub == 254, mix_l, colored_l);

  tank_mode right(clk, reset, sub == 254, mix_r, colored_r);

  // Ramp over 512 audio samples per quarter of a dissolve. Apply
  // after the limiter and keep unity gain bit-exact outside fades.
  reg [6:0] volume;
  reg [4:0] audio_step;
  wire [6:0] target = {exposure, 4'b0};

  always @(posedge clk) begin
    if (reset) begin
      volume <= 64;
      audio_step <= 0;
    end else if (sub == 255) begin
      audio_step <= audio_step + 1'b1;
      if (audio_step == 0 && volume != target)
        volume <= volume < target ? volume + 1'b1 : volume - 1'b1;
    end
  end

  function automatic [15:0] scale_output(input signed [15:0] value);
    reg signed [23:0] wide;
    begin
      wide = value * $signed({1'b0, volume});
      scale_output = wide >>> 6;
    end
  endfunction

  // Gentle knee above -12 dBFS. Saturate before narrowing to I2S.
  function automatic [15:0] limit(input signed [21:0] total);
    reg [22:0] m;
    begin
      m = total < 0 ? -total : total;
      if (m > 8192) m = 8192 + ((m - 8192) >> 2);
      if (m > 30000) m = 30000;
      limit = total < 0 ? -m : m;
    end
  endfunction

  always @(posedge clk) begin
    if (reset) begin
      sub <= 0;
      first <= 1;
      rng <= 32'h438bcde1;
      mix_l <= 0;
      mix_r <= 0;
      shifter <= 0;
      right_word <= 0;
      dac <= 0;
    end else begin
      sub <= sub + 1'b1;
      case (phase)
        0: begin
          {a, b, c, env} <= first ? 63'b0 : bank[slot];
          r <= rng;
          rng <= r2 ^ (r2 << 5);
        end
        1: parabola <= a * curve;
        2:
          wave <= slot < 6 ? dc
                  : grains ? b
                           : parabola >>> 13;
        3: begin
          product <= wave * level;
          if (slot < 6) bank[slot] <= {low, band, slow, 15'(env + ramp)};
          // Keep both filters warm even between grain contacts.
          else if (grains)
            bank[slot] <= {low, band, swell, fire ? {1'b0, gain} : next_env};
          else if (fire)
            bank[slot] <= {16'd0, 3'd0, freq, 6'd0, bend, 1'b0, gain};
          else
            bank[slot] <= {next_phase, b, next_bend, next_env};
        end
        4: contribution <= (product + 33'sd32768) >>> 16;
        5: begin
          mix_l <= mix_l + (slot[0] ? contribution >>> 1 : contribution);
          mix_r <= mix_r + (slot[0] ? contribution : contribution >>> 1);
        end
        default: ;
      endcase
      // Hold the second channel of the same instant, with a one-BCLK
      // I2S delay and 16 padding bits following each signed sample.
      if (sub == 255) begin
        shifter <= scale_output(limit(colored_l));
        right_word <= scale_output(limit(colored_r));
        dac <= 0;
        mix_l <= 0;
        mix_r <= 0;
        first <= 0;
      end else if (sub == 127) begin
        shifter <= right_word;
        dac <= 0;
      end else if (sub[1:0] == 3) begin
        dac <= shifter[15];
        shifter <= {shifter[14:0], 1'b0};
      end
    end
  end
endmodule

module tank_mode (
    input wire clk, reset, tick,
    input wire signed [21:0] m,
    output wire signed [21:0] colored
);
  reg signed [27:0] low, ring;
  wire signed [27:0] drive = m * 16;
  wire signed [27:0] velocity = ring + ((drive - low - (ring >>> 1) + 8) >>> 4);

  always @(posedge clk) begin
    if (reset) begin
      ring <= 0;
      low <= 0;
    end else if (tick) begin
      ring <= velocity;
      low <= low + ((velocity + 8) >>> 4);
    end
  end
  assign colored = 2 * m + ((m + 1) >>> 1) + ((ring + 16) >>> 5);
endmodule
