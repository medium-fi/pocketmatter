// 64-word service quantum, eight sequential BL8 commands, last one closes
// the row. All state runs at clk_74a. The SDRAM sees a divided pin clock.
// Outputs change on the falling half and the input register captures just
// before the *next* rising edge on the board (one full SDR period after launch).
module mobile (
    input wire clk, reset, request, wr,
    input wire [13:0] blockNo,
    output wire take,
    output reg complete,
    output wire [5:0] index,
    input wire [15:0] data,
    output reg valid,
    output reg [5:0] slot,
    output reg [15:0] result,
    output reg sdclk, cke,
    output reg [12:0] addr,
    output reg [1:0] ba,
    output reg [2:0] cmd,
    output reg [1:0] dqm,
    output reg [15:0] dout,
    output reg oe,
    input wire [15:0] din,
    input wire spaced,
    input wire [1:0] skew
);
  localparam NOP = 7, ACT = 3, RD = 5, WR = 4, PRE = 2, REF = 1, MODE = 0;
  reg [13:0] boot;
  reg [8:0] age;
  reg [6:0] n;
  reg store;
  reg [3:0] column;
  wire init = boot < 8240;

  // Read-valid markers follow the actual command stream, including a
  // possible idle clock between bursts. The DQ register still captures
  // only on every second core edge, with the original I/O constraints.
  reg [5:0] reads;
  reg [5:0] count;
  reg gap;
  wire bubble = spaced && !store && !gap && n > 3 && n < 67 && n[2:0] == 3;
  wire sample = skew == 1 ? reads[3] : skew == 2 ? reads[5] : reads[4];

  // No simultaneous clear and enable on the I/O data register. OE
  // stays low during reset and outside the active write beats.
  always @(posedge clk)
    if (sdclk) dout <= data;
  assign take = sdclk && !reset && !init && n == 0 && age < 190 && request;
  assign index = n - 7'd3;

  always @(posedge clk) begin
    sdclk <= !sdclk;
    valid <= 0;
    complete <= 0;
    if (reset) begin
      sdclk <= 0;
      boot <= 0;
      n <= 0;
      age <= 0;
      store <= 0;
      cmd <= NOP;
      addr <= 0;
      oe <= 0;
      cke <= 0;
      dqm <= 3;
      ba <= 0;
      reads <= 0;
      count <= 0;
      gap <= 0;
    end else if (sdclk) begin
      cmd <= NOP;
      ba <= 0;
      oe <= 0;
      addr <= 0;
      cke <= 1;
      reads <= {reads[4:0], !store && n >= 3 && n < 67 && !bubble};
      gap <= bubble;
      if (init) begin
        boot <= boot + 1'b1;
        case (boot)
          8192: begin
            cmd <= PRE;
            addr[10] <= 1;
          end
          8200, 8208:
            cmd <= REF;
          8216: begin
            cmd <= MODE;
            addr <= 13'h033;
          end  // CL3, sequential, BL8
          8224: begin
            cmd <= MODE;
            ba <= 2;
          end  // extended mode, full array
          8232: dqm <= 0;
          default: ;
        endcase
      end else begin
        age <= age + 1'b1;
        if (n == 0) begin
          if (age >= 190) begin
            cmd <= REF;
            age <= 0;
            n <= 76;
          end else if (request) begin
            cmd <= ACT;
            addr <= {3'b0, blockNo[13:4]};
            column <= blockNo[3:0];
            store <= wr;
            n <= 1;
            count <= 0;
          end
        end else if (n >= 76)
          n <= n == 80 ? 0 : n + 1'b1;
        else begin
          if (!bubble) n <= n == 74 ? 0 : n + 1'b1;
          complete <= n == 74;
          if (n >= 3 && n < 67 && !bubble) begin
            if (n[2:0] == 3) begin
              cmd <= store ? WR : RD;
              addr <= {2'd0, n == 59, column, index};
            end
            oe <= store;
          end
        end
      end
    end else if (sample) begin
      result <= din;
      slot <= count;
      count <= count + 1'b1;
      valid <= 1;
    end
  end
endmodule
