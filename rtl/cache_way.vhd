-- SPDX-License-Identifier: BSD-2-Clause
-- Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
-- cache_way.vhd : one way of the SDRAM read cache: 2048 lines of one 16-bit word.
-- Tag RAM (valid + physical page A19-A12) and two byte-lane data RAMs, each a simple
-- dual-port M9K: one read port (address latched with re), one write port.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity cache_way is
  port (
    clk    : in  std_logic;
    re     : in  std_logic;
    ra     : in  std_logic_vector(10 downto 0);
    wa     : in  std_logic_vector(10 downto 0);
    we_tag : in  std_logic;
    wtag   : in  std_logic_vector(8 downto 0);     -- valid & page
    we0    : in  std_logic;                        -- even byte (A0 = 0)
    we1    : in  std_logic;                        -- odd byte
    wd0    : in  std_logic_vector(7 downto 0);
    wd1    : in  std_logic_vector(7 downto 0);
    q_tag  : out std_logic_vector(8 downto 0);
    q0     : out std_logic_vector(7 downto 0);
    q1     : out std_logic_vector(7 downto 0)
  );
end cache_way;

architecture rtl of cache_way is
  type tag_t is array(0 to 2047) of std_logic_vector(8 downto 0);
  type dat_t is array(0 to 2047) of std_logic_vector(7 downto 0);
  signal tags : tag_t := (others => (others => '0'));
  signal d0, d1 : dat_t;
begin
  ptag : process(clk)
  begin
    if rising_edge(clk) then
      if we_tag = '1' then tags(to_integer(unsigned(wa))) <= wtag; end if;
      if re = '1' then q_tag <= tags(to_integer(unsigned(ra))); end if;
    end if;
  end process;
  pd0 : process(clk)
  begin
    if rising_edge(clk) then
      if we0 = '1' then d0(to_integer(unsigned(wa))) <= wd0; end if;
      if re = '1' then q0 <= d0(to_integer(unsigned(ra))); end if;
    end if;
  end process;
  pd1 : process(clk)
  begin
    if rising_edge(clk) then
      if we1 = '1' then d1(to_integer(unsigned(wa))) <= wd1; end if;
      if re = '1' then q1 <= d1(to_integer(unsigned(ra))); end if;
    end if;
  end process;
end rtl;
