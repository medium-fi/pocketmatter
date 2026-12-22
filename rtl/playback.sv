// Refresh-clocked controls. The solver always receives ordinary tool,
// lift and marble inputs, whether a player or the showcase drives them.
module playback (
    input wire clk, reset, tick,
    input wire [15:0] keys, old,
    input wire page_current,
    output reg [2:0] scene,
    output reg paused, automatic0, raw, guard0,
    output wire [8:0] yaw,
    output wire [6:0] pitch,
    output wire auto_tool, auto_flight,
    output wire request, cut, step, slow,
    output reg buoyant, weight_only,
    output reg [2:0] light
);
  wire [15:0] tap = keys & ~old;
  // A tap advances one step. After a 200 ms hold, repeat every
  // fourth refresh without slowing the orbit or the display clock.
  reg [3:0] held;
  assign slow = paused && keys[4] && held >= 12;
  assign step = paused && (tap[4] || (keys[4] && held == 12));
  wire change_ball = keys[9] && !keys[8];

  reg [5:0] select_time;
  reg [11:0] idle;
  reg [8:0] beat;
  reg [2:0] target;
  reg closing, rebuild;
  wire next_scene = !keys[14] && old[14] && select_time < 30;
  wire restart = keys[14] && select_time == 29;
  wire directions = |keys[3:0];
  wire action = |(keys & 16'hc33f);  // X is a view toggle even in the show.
  wire takeover = action || tap[7];
  wire enter_show = tap[7] && !automatic0;
  wire quiet = !(|keys) && !paused && !automatic0 && !closing && light == 4;
  wire wake = quiet && idle == 2699;
  wire finish = beat == (scene == 0 ? 419 : scene == 3 ? 319 : 479);
  wire loop_show = automatic0 && finish && (scene == 0 || scene == 1) && !takeover;
  wire cancel = rebuild && takeover;
  assign request = next_scene || restart;
  assign cut = (closing && light == 2 && !request && !cancel) || (request && light <= 1);

  // Scene order: Surf (4), Sandcastle (1), Dam (0), Whirlpool (2), Freefall (3).
  // Repeated Select taps advance from the queued scene.
  wire [2:0] from_scene = closing ? target : scene;
  wire [2:0] following = from_scene == 4   ? 1
                           : from_scene == 1 ? 0
                           : from_scene == 0 ? 2
                           : from_scene == 2 ? 3
                                             : 4;

  // The Surf paddle already alternates on the solver's 80-step rhythm.
  // Castle breaches, the dam releases, the whirlpool lifts the marble and
  // Freefall gathers briefly before coasting for the rest of each arc.
  assign auto_tool = automatic0 &&
                     (scene == 4 || (scene == 1 && beat >= 54 && beat < 295) ||
                      (scene == 0 && ((beat >= 72 && beat < 86) || (beat >= 210 && beat < 224))) ||
                      (scene == 2 && ((beat >= 74 && beat < 170) || (beat >= 201 && beat < 203) ||
                                      (beat >= 322 && beat < 406))) ||
                      (scene == 3 && ((beat >= 36 && beat < 70) || (beat >= 196 && beat < 230))));
  assign auto_flight = automatic0 && (scene == 4 || scene == 3 || (scene == 1 && beat >= 125) ||
                                      (scene == 0 && beat >= 136));

  // Quarter-table steps retain the original three-index yaw speed.
  // Six refreshes to full speed, at most five to coast to rest.
  reg [10:0] az;
  reg [8:0] el;
  reg signed [4:0] vx, vy;
  assign yaw = az[10:2];
  assign pitch = el[8:2];
  wire camera = (keys[8] && !keys[9]) || paused;
  wire coasting = !directions || guard0 || (|old[9:8]);
  wire signed [4:0] want_x = !camera || keys[3] == keys[2] ? 0 : keys[3] ? 12 : -12;
  wire signed [4:0] want_y = !camera || keys[0] == keys[1] ? 0 : keys[0] ? 4 : -4;
  wire signed [4:0] dx = vx < want_x ? vx + 2 : vx > want_x ? vx - 2 : vx;
  wire signed [4:0] dy = vy < want_y ? vy + 1 : vy > want_y ? vy - 1 : vy;
  wire high = beat >= 96 && beat < 288;
  wire watch_jet = (beat >= 56 && beat < 158) || (beat >= 302 && beat < 394);
  wire [6:0] aim = scene == 4   ? (high ? 42 : 32)
                     : scene == 1 ? (high ? 56 : 37)
                     : scene == 0 ? (high ? 46 : 30)
                     : scene == 2 ? (watch_jet ? 34 : 69)
                                  : (high ? 60 : 35);

  wire signed [4:0] orbit = scene == 4   ? 2
                              : scene == 1 ? -1
                              : scene == 0 ? 1
                              : scene == 2 ? -2
                                           : 3;
  wire cruising = automatic0 && !takeover;
  wire manual_move = camera || coasting;
  wire signed [4:0] sx = cruising ? orbit : manual_move ? dx : 0;
  wire signed [4:0] slew = scene == 2 ? 2 : beat[0] ? 1 : 0;
  wire signed [4:0] sy = cruising ? (pitch == aim ? 0 : pitch < aim ? slew : -slew)
                                   : manual_move ? dy : 0;
  wire [8:0] height = el + {{4{sy[4]}}, sy};

  always @(posedge clk) begin
    if (reset) begin
      select_time <= 0;
      held <= 0;
      buoyant <= 1;
      weight_only <= 0;
      scene <= 4;
      target <= 4;
      paused <= 0;
      guard0 <= 0;
      raw <= 0;
      idle <= 0;
      automatic0 <= 0;
      beat <= 0;
      light <= 4;
      closing <= 0;
      rebuild <= 0;
      az <= 1952;
      el <= 132;
      vx <= 0;
      vy <= 0;
    end else if (tick) begin
      if (!keys[14])
        select_time <= 0;
      else if (select_time < 30)
        select_time <= select_time + 1'b1;
      if (!directions)
        guard0 <= 0;
      else if (((|old[9:8]) && !(|keys[9:8])) || request || cut ||
               (paused && (tap[15] || tap[7])))
        guard0 <= 1;
      // A paused weight change must not become a grab on resume.
      if (!keys[9])
        weight_only <= 0;
      else if (tap[6] && change_ball && (paused || tap[15]))
        weight_only <= 1;
      if (tap[6]) begin
        if (change_ball)
          buoyant <= !buoyant;
        else
          raw <= !raw;
      end
      if (!paused || !keys[4] || request || tap[15] || tap[7])
        held <= 0;
      else if (tap[4] || held != 0)
        held <= held == 15 ? 12 : held + 1'b1;
      if (tap[15])
        paused <= !paused;
      else if (tap[7])
        paused <= 0;
      idle <= quiet && !wake ? idle + 1'b1 : 0;
      if (action || request)
        automatic0 <= 0;
      else if (tap[7])
        automatic0 <= !automatic0;
      else if (wake)
        automatic0 <= 1;
      if (!automatic0 || takeover || finish || closing)
        beat <= 0;
      else
        beat <= beat + 1'b1;

      vx <= cruising || !manual_move || request || enter_show ? 0 : dx;
      vy <= cruising || !manual_move || request || enter_show ? 0 : dy;
      az <= az + {{6{sx[4]}}, sx};
      if (cut && (next_scene ? following : from_scene) == 2) begin
        az <= 1820;
        el <= 277;
      end else
        el <= height < 100 ? 100 : height > 380 ? 380 : height;

      // Four steps down and four up. Stay dark until the new render
      // reaches the front buffer, even if the previous render ran late.
      if (request || loop_show) begin
        closing <= !cut;
        rebuild <= loop_show;
        target <= next_scene ? following : from_scene;
        light <= cut ? 0 : light == 4 ? 3 : light;
        if (cut) begin
          scene <= next_scene ? following : from_scene;
          beat <= 0;
        end
        if (request) paused <= 0;
      end else if (cancel && closing && light >= 2) begin
        closing <= 0;
        rebuild <= 0;
        light <= light + 1'b1;
      end else if (closing) begin
        if (cut) begin
          scene <= target;
          beat <= 0;
        end
        if (light == 1) begin
          closing <= 0;
          rebuild <= 0;
        end
        light <= light - 1'b1;
      end else if (light < 4 && (light != 0 || page_current))
        light <= light + 1'b1;
    end
  end
endmodule
