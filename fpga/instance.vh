// Pocket supplies the simulation clock and the PLL supplies video and I2S.
assign video_rgb_clock    = clk_core_12288;
assign video_rgb_clock_90 = clk_core_12288_90deg;
assign video_skip         = 1'b0;
assign audio_mclk         = clk_core_12288;

wire [15:0] to_ram;
wire drive_ram;
assign dram_dq = drive_ram ? to_ram : 16'hzzzz;

matter tank (
    .clk(clk_74a), .pix(clk_core_12288), .reset_n(reset_n && pll_core_locked),
    .keys(cont1_key[15:0]),
    .rgb(video_rgb), .de(video_de), .hs(video_hs), .vs(video_vs),
    .lrck(audio_lrck), .dac(audio_dac),
    .sdclk(dram_clk), .cke(dram_cke), .addr(dram_a), .ba(dram_ba),
    .cmd({dram_ras_n, dram_cas_n, dram_we_n}), .dqm(dram_dqm),
    .dout(to_ram), .oe(drive_ram), .din(dram_dq)
);
