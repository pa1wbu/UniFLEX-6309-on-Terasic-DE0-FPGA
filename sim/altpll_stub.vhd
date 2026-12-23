-- SPDX-License-Identifier: BSD-2-Clause
-- Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
-- simulation-only stub so GHDL can check uf_de0.vhd (Quartus uses the real altpll)
library ieee; use ieee.std_logic_1164.all;
entity altpll is
  generic (bandwidth_type, clk0_phase_shift, compensate_clock, intended_device_family, lpm_hint, lpm_type,
           operation_mode, pll_type, port_activeclock, port_areset, port_clkbad0, port_clkbad1, port_clkloss,
           port_clkswitch, port_configupdate, port_fbin, port_inclk0, port_inclk1, port_locked, port_pfdena,
           port_phasecounterselect, port_phasedone, port_phasestep, port_phaseupdown, port_pllena,
           port_scanaclr, port_scanclk, port_scanclkena, port_scandata, port_scandataout, port_scandone,
           port_scanread, port_scanwrite, port_clk0, port_clk1, port_clk2, port_clk3, port_clk4,
           port_extclk0, port_extclk1, port_extclk2, port_extclk3, self_reset_on_loss_lock : string := "";
           clk0_divide_by, clk0_duty_cycle, clk0_multiply_by, inclk0_input_frequency, width_clock,
           clk1_divide_by, clk1_duty_cycle, clk1_multiply_by : natural := 1;
           clk1_phase_shift : string := "");
  port (areset : in std_logic; inclk : in std_logic_vector(1 downto 0);
        clk : out std_logic_vector(4 downto 0); locked : out std_logic);
end altpll;
architecture sim of altpll is
  signal c : std_logic := '0';
begin
  process(inclk(0)) begin if rising_edge(inclk(0)) then c <= not c; end if; end process;
  clk <= "000" & (not c) & c; locked <= '1';
end sim;
