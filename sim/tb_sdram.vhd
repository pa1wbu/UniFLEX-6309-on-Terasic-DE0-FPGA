-- SPDX-License-Identifier: BSD-2-Clause
-- Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
-- tb_sdram: random byte read/write exerciser for sdram_ctrl + sdram_model over 1 MB,
-- checked against a shadow copy.  Requests are issued the way uf_soc does
-- (one at a time, byte lane by DQM).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.textio.all;

entity tb_sdram is
  generic (n_ops : integer := 20000);
end tb_sdram;

architecture sim of tb_sdram is
  signal clk, sdclk : std_logic := '0';
  signal rst : std_logic := '1';
  signal req, we, ack, ready : std_logic := '0';
  signal addr : std_logic_vector(21 downto 0);
  signal wdata, rdata : std_logic_vector(15 downto 0);
  signal wmask : std_logic_vector(1 downto 0);
  signal a : std_logic_vector(12 downto 0);
  signal ba, dqm : std_logic_vector(1 downto 0);
  signal cs_n, ras_n, cas_n, we_n, cke : std_logic;
  signal dq : std_logic_vector(15 downto 0);
  signal done : boolean := false;
begin
  clk <= not clk after 20 ns when not done else '0';
  sdclk <= not clk after 1.5 ns;
  rst <= '0' after 100 ns;

  dut : entity work.sdram_ctrl
    port map (clk => clk, rst => rst, req => req, we => we, addr => addr, wdata => wdata,
              wmask => wmask, rdata => rdata, ack => ack, ready => ready,
              sd_addr => a, sd_ba => ba, sd_cs_n => cs_n, sd_ras_n => ras_n, sd_cas_n => cas_n,
              sd_we_n => we_n, sd_cke => cke, sd_dqm => dqm, sd_dq => dq);
  chip : entity work.sdram_model
    port map (clk => sdclk, cke => cke, cs_n => cs_n, ras_n => ras_n, cas_n => cas_n,
              we_n => we_n, ba => ba, a => a, dqm => dqm, dq => dq);

  stim : process
    type shadow_t is array(0 to 1048575) of integer range 0 to 255;
    variable shadow : shadow_t := (others => 0);
    variable s1, s2 : positive := 7;
    variable r : real;
    variable pa, v, got, errs, nrd : integer := 0;
    variable l : line;
  begin
    wait until ready = '1';
    for i in 0 to n_ops - 1 loop
      wait until rising_edge(clk);
      uniform(s1, s2, r); pa := integer(trunc(r * 1048576.0)) mod 1048576;
      if i mod 4 = 0 then pa := pa mod 4096; end if;           -- some locality
      uniform(s1, s2, r);
      addr  <= "000" & std_logic_vector(to_unsigned(pa / 2, 19));
      if r < 0.5 then                                            -- write a byte
        uniform(s1, s2, r); v := integer(trunc(r * 256.0)) mod 256;
        we <= '1';
        wdata <= std_logic_vector(to_unsigned(v, 8)) & std_logic_vector(to_unsigned(v, 8));
        if pa mod 2 = 0 then wmask <= "10"; else wmask <= "01"; end if;
        shadow(pa) := v;
      else
        we <= '0';
      end if;
      req <= '1';
      wait until rising_edge(clk);
      req <= '0';
      wait until ack = '1' and rising_edge(clk);
      if we = '0' then
        nrd := nrd + 1;
        if pa mod 2 = 0 then got := to_integer(unsigned(rdata(7 downto 0)));
        else got := to_integer(unsigned(rdata(15 downto 8))); end if;
        if got /= shadow(pa) then
          errs := errs + 1;
          if errs < 10 then
            write(l, string'("MISMATCH at ") & integer'image(pa) & string'(": got ") &
                     integer'image(got) & string'(" expected ") & integer'image(shadow(pa)));
            writeline(output, l);
          end if;
        end if;
      end if;
    end loop;
    write(l, string'("SDRAM test: ") & integer'image(n_ops) & string'(" operations, ") &
             integer'image(nrd) & string'(" reads checked, ") & integer'image(errs) & string'(" mismatches"));
    writeline(output, l);
    done <= true;
    wait;
  end process;
end sim;
