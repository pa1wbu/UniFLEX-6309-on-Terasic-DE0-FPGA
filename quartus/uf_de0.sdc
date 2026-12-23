# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
# DE0 UniFLEX stage 2 timing constraints
create_clock -name CLOCK_50 -period 20.000 [get_ports {CLOCK_50}]
derive_pll_clocks
derive_clock_uncertainty

# SDRAM: the chip is clocked by PLL output 1 (25 MHz, 180 deg) through DRAM_CLK
create_generated_clock -name sdram_clk -source [get_pins {pll|auto_generated|pll1|clk[1]}] [get_ports {DRAM_CLK}]
# chip input setup/hold (tIS 1.5 ns, tIH 0.8 ns) plus ~0.5 ns board skew
set_output_delay -clock sdram_clk -max  2.0 [get_ports {DRAM_ADDR[*] DRAM_BA[*] DRAM_CS_N DRAM_RAS_N DRAM_CAS_N DRAM_WE_N DRAM_CKE DRAM_LDQM DRAM_UDQM DRAM_DQ[*]}]
set_output_delay -clock sdram_clk -min -1.3 [get_ports {DRAM_ADDR[*] DRAM_BA[*] DRAM_CS_N DRAM_RAS_N DRAM_CAS_N DRAM_WE_N DRAM_CKE DRAM_LDQM DRAM_UDQM DRAM_DQ[*]}]
# chip data out: tAC 5.4 ns max (CL2), tOH 2.7 ns min, plus board delay
set_input_delay  -clock sdram_clk -max  6.5 [get_ports {DRAM_DQ[*]}]
set_input_delay  -clock sdram_clk -min  2.7 [get_ports {DRAM_DQ[*]}]

# asynchronous / slow board I/O
set_false_path -from [get_ports {KEY[*] SW[*] UART_RXD UART_CTS}]
set_false_path -to   [get_ports {LEDG[*] HEX0[*] HEX1[*] HEX2[*] HEX3[*] UART_TXD UART_RTS LCD_*}]

# SD card: SCK = 6.25 MHz, MISO sampled two system clocks
# after the card's output edge -- no tight timing, so keep it out of the analysis
set_false_path -to   [get_ports {SD_CLK SD_CMD SD_DAT3}]
set_false_path -from [get_ports {SD_DAT0}]
