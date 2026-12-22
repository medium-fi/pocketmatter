// Hold both shoulders for 24 refreshes. Red tags denote sticky failures.
// Amber RETRY records the first pattern failing with a successful retest.
module monitor (
    input wire pix, reset, enable,
    input wire [3:0] flags,
    input wire [7:0] peak,
    input wire [12:0] errors,
    input wire [6:0] fps, hz,
    input wire [8:0] x, y,
    input wire [23:0] base,
    output reg [23:0] paint,
    input wire [61:0] detail,
    input wire [3:0] caption
);

  function automatic [15:0] decimal(input [12:0] val);
    integer j, k;
    reg [15:0] a;
    begin
      a = 0;
      for (j = 12; j >= 0; j = j - 1) begin
        for (k = 0; k < 4; k = k + 1)
          if (a[k * 4 +: 4] >= 5) a[k * 4 +: 4] = a[k * 4 +: 4] + 3;
        a = {a[14:0], val[j]};
      end
      decimal = a;
    end
  endfunction

  reg [15:0] fifo, err, frames, steps;

  always @(posedge pix) begin
    fifo <= decimal(peak);
    err <= decimal(errors);
    frames <= decimal(fps);
    steps <= decimal(hz);
  end

  reg font[0:4095];
  initial $readmemb("monitor.hex", font);
  // 0..9, space, A C E F H I L M N O P Q R S T U B D X Y G V W
  function automatic [4:0] hexchar(input [3:0] digit);
    case (digit)
      10: hexchar = 11;
      11: hexchar = 27;
      12: hexchar = 12;
      13: hexchar = 28;
      14: hexchar = 13;
      15: hexchar = 14;
      default: hexchar = digit;
    endcase
  endfunction

  wire [1:0] skew = detail[61:60];
  wire [59:0] data0 = detail[59:0];
  reg [5:0] letter;
  reg [23:0] ink, paper;
  wire [5:0] slot = x[8:3];
  wire [2:0] col = x[2:0];
  wire [3:0] row0 = y[3:0];
  wire alert = |flags[2:0];

  always @* begin
    ink = 24'h8fffe9;
    paper = 24'h0a202e;
    letter = 10;
    if (y < 16 && enable)
      case (slot)
        1: letter = 14;
        2: letter = 21;
        3: letter = 24;
        5: letter = frames[7:4];
        6: letter = frames[3:0];
        9: letter = 24;
        10: letter = 16;
        11: letter = 18;
        13: letter = steps[7:4];
        14: letter = steps[3:0];
        17: letter = 14;
        18: letter = 16;
        19: letter = 14;
        20: letter = 20;
        22: letter = fifo[11:8];
        23: letter = fifo[7:4];
        24: letter = fifo[3:0];
        27: letter = 13;
        28: letter = 23;
        29: letter = 23;
        31: letter = err[15:12];
        32: letter = err[11:8];
        33: letter = err[7:4];
        34: letter = err[3:0];
        38: letter = 8;
        39: letter = 1;
        40: letter = 9;
        41: letter = 2;
        default: ;
      endcase
    else if ((enable && y >= 16 && y < 32) || (!enable && y < 16 && alert)) begin
      if (slot < 6) begin
        if (flags[0]) begin
          ink = 24'hffffff;
          paper = 24'hb40836;
        end
        if (enable || flags[0])
          case (slot)
            1: letter = 18;
            2: letter = 13;
            3: letter = 18;
            default: ;
          endcase
      end else if (slot < 12) begin
        if (flags[1]) begin
          ink = 24'hffffff;
          paper = 24'hb40836;
        end
        if (enable || flags[1])
          case (slot)
            6: letter = 17;
            7: letter = 16;
            8: letter = 19;
            9: letter = 13;
            default: ;
          endcase
      end else if (slot < 19) begin
        if (flags[2]) begin
          ink = 24'hffffff;
          paper = 24'hb40836;
        end
        if (enable || flags[2])
          case (slot)
            12: letter = 22;
            13: letter = 26;
            14: letter = 13;
            15: letter = 26;
            16: letter = 13;
            default: ;
          endcase
      end else if (flags[3] && enable) begin
        ink = 24'hffc469;
        case (slot)
          19: letter = 23;
          20: letter = 13;
          21: letter = 25;
          22: letter = 23;
          23: letter = 30;
          default: ;
        endcase
      end
    end
    if (enable && flags[3] && y >= 32 && y < 48) begin
      ink = 24'hffc469;
      // AT xxx   EXP xxxx   IN xxxx   XOR xxxx   TAP n
      case (slot)
        1: letter = 11;
        2: letter = 25;
        4, 5, 6:
          letter = hexchar(data0[48 + (6 - slot) * 4 +: 4]);
        9: letter = 13;
        10: letter = 29;
        11: letter = 21;
        13, 14, 15, 16:
          letter = hexchar(data0[32 + (16 - slot) * 4 +: 4]);
        19: letter = 16;
        20: letter = 19;
        22, 23, 24, 25:
          letter = hexchar(data0[16 + (25 - slot) * 4 +: 4]);
        28: letter = 29;
        29: letter = 20;
        30: letter = 23;
        32, 33, 34, 35:
          letter = hexchar(data0[(35 - slot) * 4 +: 4]);
        38: letter = 25;
        39: letter = 11;
        40: letter = 21;
        42: letter = skew;
        default: ;
      endcase
    end
    // Use the existing diagnostic glyphs for short, unobtrusive mode labels.
    if (caption != 0 && y >= 368 && y < 384 && slot >= 1 && slot <= 12) begin
      case (caption)
        1:
          case (slot)
            2: letter = 28;
            3: letter = 11;
            4: letter = 18;
            default: ;
          endcase
        2:
          case (slot)
            2: letter = 24;
            3: letter = 11;
            4: letter = 19;
            5: letter = 28;
            6: letter = 12;
            7: letter = 11;
            8: letter = 24;
            9: letter = 25;
            10: letter = 17;
            11: letter = 13;
            default: ;
          endcase
        3:  // WHIRLPOOL
          case (slot)
            2: letter = 33;
            3: letter = 15;
            4: letter = 16;
            5: letter = 23;
            6: letter = 17;
            7: letter = 21;
            8: letter = 20;
            9: letter = 20;
            10: letter = 17;
            default: ;
          endcase
        4:
          case (slot)
            2: letter = 14;
            3: letter = 23;
            4: letter = 13;
            5: letter = 13;
            6: letter = 14;
            7: letter = 11;
            8: letter = 17;
            9: letter = 17;
            default: ;
          endcase
        5:
          case (slot)
            2: letter = 24;
            3: letter = 26;
            4: letter = 23;
            5: letter = 14;
            default: ;
          endcase
        6:
          case (slot)
            2: letter = 12;
            3: letter = 11;
            4: letter = 18;
            5: letter = 13;
            6: letter = 23;
            7: letter = 11;
            default: ;
          endcase
        7:  // FLOAT
          case (slot)
            2: letter = 14;
            3: letter = 17;
            4: letter = 20;
            5: letter = 11;
            6: letter = 25;
            default: ;
          endcase
        8:  // PAUSE
          case (slot)
            2: letter = 21;
            3: letter = 11;
            4: letter = 26;
            5: letter = 24;
            6: letter = 13;
            default: ;
          endcase
        9:  // HEAVY
          case (slot)
            2: letter = 15;
            3: letter = 13;
            4: letter = 11;
            5: letter = 32;
            6: letter = 30;
            default: ;
          endcase
        10:  // SLOW
          case (slot)
            2: letter = 24;
            3: letter = 17;
            4: letter = 20;
            5: letter = 33;
            default: ;
          endcase
        default: ;
      endcase
    end
    if ((enable && (y < 32 || (flags[3] && y < 48))) ||
        (!enable && alert && y < 16 && paper == 24'hb40836) ||
        (caption != 0 && y >= 368 && y < 384 && slot >= 1 && slot <= 12))
      paint =
          col >= 1 && col <= 5 && row0 >= 4 && row0 < 11 && font[{letter, row0[2:0] - 3'd4, col}]
              ? ink
              : paper;
    else
      paint = base;
    if (reset) paint = 0;
  end
endmodule
