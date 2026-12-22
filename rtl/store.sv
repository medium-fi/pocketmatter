// Bank 0 holds three RGB565 pages spaced 4096 blocks apart.
// Test 64 blocks across all three pages before rendering. During playback,
// scanout takes priority at a burst boundary.
module store (
    input wire clk, reset, pix,
    input wire [1:0] write_page,
    input wire we,
    input wire [17:0] address,
    input wire [15:0] color,
    input wire line,
    input wire [10:0] lineId,
    input wire [9:0] readAt,
    output reg [15:0] palette,
    output reg ready,
    output wire drained,
    output wire stall,
    output reg [3:0] flags,
    output reg [7:0] peak,
    output reg [12:0] errors,
    output wire sdclk, cke,
    output wire [12:0] addr,
    output wire [1:0] ba,
    output wire [2:0] cmd,
    output wire [1:0] dqm,
    output wire [15:0] dout,
    output wire oe,
    input wire [15:0] din,
    output wire [61:0] detail
);
  localparam MAKE = 0, CHECK = 1, SCREEN = 2, SAVE = 5;
  reg [2:0] task0, job;
  reg [13:0] blockNo;
  reg request;
  wire take, complete, valid;
  wire [5:0] index, slot;
  wire [15:0] word0;
  reg [10:0] boot;

  // Pair block zero with each single address bit, including the third page.
  // Keep 48 strided samples and the last block (2 * 4096 + 392 * 7 - 1).
  wire [11:0] offset = boot[4:0] * 86 + (boot[5] ? 77 : 0);
  wire [13:0] probe = boot < 14 ? (14'd1 << boot[3:0])
                     : boot == 14 ? 14'd0
                     : boot == 15 ? 14'd10935
                                  : {1'b0, boot[5], offset};
  reg [12:0] pos;

  // Compare every returned word, including the last one. If the first
  // pass fails, wait two ms with refresh still enabled, invert and repeat.
  // Keep the first failure visible in diagnostics even after recovery.
  reg [17:0] quiet;
  reg bad;
  wire [15:0] mask = flags[3] ? 16'h5aa5 : 16'ha55a;
  wire [15:0] generated = {pos[7:0], 4'b0, pos[11:8]} ^ mask;
  wire [15:0] expected = {boot[1:0], slot, 4'b0, boot[5:2]} ^ mask;

  // Train only if *every* interior word agrees on the same offset.
  // Any alternate timing must then pass an inverted, full readback.
  reg early, late;
  reg [1:0] skew;
  reg [11:0] first_error;
  reg [15:0] wanted, seen, lanes;
  reg [6:0] words;
  wire [15:0] ahead_word = {boot[1:0], slot + 6'd1, 4'b0, boot[5:2]} ^ mask;
  wire [15:0] behind_word = {boot[1:0], slot - 6'd1, 4'b0, boot[5:2]} ^ mask;
  wire spaced = flags[3] && skew == 0;
  assign detail = {skew, first_error, wanted, seen, lanes};
  reg [15:0] lines[0:1023];
  reg [2:0] lineSync;
  reg [2:0] fetch;
  reg [10:0] scan;
  reg [11:0] firstBlock;

  always @(posedge pix)
    palette <= lines[readAt];
  reg [15:0] fifo[0:8191];
  reg [11:0] head, tail;
  wire [11:0] occupied = tail - head;
  reg [15:0] current, mixed;

  // Reserve half the FIFO for a full strip (56 blocks) and in-flight
  // pixels. The zero padding after the last strip can stall at any pixel.
  assign stall = occupied >= 64;
  assign drained = head == tail && !we;
  wire [5:0] ahead = index + 1'b1;

  always @(posedge clk) begin
    if (!ready && pos < 4096)
      fifo[pos] <= generated;
    else if (we)
      fifo[address[12:0]] <= color;
    current <= fifo[{ready ? head[6:0] : boot[6:0], ahead}];
    mixed <= current;
    if (valid && job == SCREEN) lines[{scan[0], fetch, slot}] <= word0;
  end

  mobile bus(clk, reset, request, task0 == MAKE || task0 == SAVE, blockNo, take, complete, index,
      mixed, valid, slot, word0, sdclk, cke, addr, ba, cmd, dqm, dout, oe, din, spaced,
      skew);

  reg checkMode;

  always @* begin
    request = 1;
    if (!ready) begin
      request = quiet == 0;
      task0 = checkMode ? CHECK : MAKE;
      blockNo = probe;
    end else if (fetch < 7) begin
      task0 = SCREEN;
      blockNo = {scan[10:9], firstBlock} + fetch;
    end else if (head != tail) begin
      task0 = SAVE;
      blockNo = {write_page, head};
    end else begin
      task0 = 0;
      blockNo = 0;
      request = 0;
    end
  end

  always @(posedge clk) begin
    lineSync <= {lineSync[1:0], line};
    if (take) job <= task0;
    if (we && address[5:0] == 63) tail <= tail + 1'b1;
    if (we && occupied >= 128) flags[2] <= 1;
    if (occupied > peak) peak <= occupied > 255 ? 255 : occupied[7:0];
    if (quiet != 0) quiet <= quiet - 1'b1;
    if (!ready && pos < 4096) pos <= pos + 1'b1;
    if (take) words <= 0;
    if (valid && job == CHECK) begin
      words <= words + 1'b1;
      if (slot != 63 && word0 != ahead_word) early <= 0;
      if (slot != 0 && word0 != behind_word) late <= 0;
    end
    if (valid && job == CHECK && expected != word0) begin
      if (errors == 0) begin
        first_error <= {boot[5:0], slot};
        wanted <= expected;
        seen <= word0;
      end
      lanes <= lanes | (expected ^ word0);
      bad <= 1;
      if (!(&errors)) errors <= errors + 1'b1;
    end
    if (complete)
      case (job)
        MAKE, CHECK: begin
          if (job == CHECK && words != 64) begin
            bad <= 1;
            early <= 0;
            late <= 0;
          end
          boot <= boot + 1'b1;
          if (boot == 63) begin
            boot <= 0;
            checkMode <= 1;
            if (checkMode) begin
              if ((bad || words != 64) && !flags[3]) begin
                skew <= words != 64 || early == late ? 0 : early ? 1 : 2;
                pos <= 0;
                quiet <= 148500;
                flags[3] <= 1;
                bad <= 0;
                checkMode <= 0;
              end else begin
                ready <= 1;
                flags[0] <= bad || words != 64;
                if (bad || words != 64) skew <= 0;
              end
            end
          end
        end
        SCREEN:
          fetch <= fetch + 1'b1;
        SAVE: begin
          head <= head + 1'b1;
          if (head == 2743) begin
            head <= 0;
            tail <= 0;
          end
        end
        default: ;
      endcase
    if (lineSync[2] != lineSync[1]) begin
      if (fetch < 7) flags[1] <= 1;
      scan <= lineId;
      firstBlock <= lineId[8:0] * 7;
      fetch <= 0;
    end
    if (reset) begin
      early <= 1;
      late <= 1;
      skew <= 0;
      first_error <= 0;
      wanted <= 0;
      seen <= 0;
      lanes <= 0;
      words <= 0;
      lineSync <= 0;
      ready <= 0;
      flags <= 0;
      checkMode <= 0;
      boot <= 0;
      pos <= 0;
      quiet <= 74250;
      peak <= 0;
      bad <= 0;
      errors <= 0;
      head <= 0;
      tail <= 0;
      fetch <= 7;
      job <= 0;
      scan <= 0;
      firstBlock <= 0;
    end
  end
endmodule
