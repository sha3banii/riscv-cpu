module NV_CLK_gate_power (clk, reset_, clk_en, clk_gated); input clk, reset_, clk_en; output clk_gated; assign clk_gated = clk; endmodule
