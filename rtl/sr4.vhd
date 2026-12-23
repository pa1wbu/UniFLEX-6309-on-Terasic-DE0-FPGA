-- SPDX-License-Identifier: BSD-2-Clause
-- Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
-- sr4.vhd : CPU09SR4 quad serial board (C. Schoenmakers), as jumpered for UniFLEX
-- tty01..tty04 at $F010 (physical $FF010-$FF01F):
--
--   +0/+1  ACIA 1      +2/+3  latch A        latch A: D2..D0 rate ACIA 1, D6..D4 ACIA 2
--   +4/+5  ACIA 2      +6/+7  latch A        latch B: D2..D0 rate ACIA 3, D6..D4 ACIA 4
--   +8/+9  ACIA 3      +A/+B  latch B        rate 000 = 300 ... 111 = 38400 baud
--   +C/+D  ACIA 4      +E/+F  latch B        (D3/D7 = CTS override; no CTS here)
--
-- The latches are write-only on the real board; here they read back.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity sr4 is
  generic (CLK_HZ : integer := 25000000);
  port (
    clk   : in  std_logic;
    rst   : in  std_logic;
    en    : in  std_logic;                     -- access strobe, one clock
    rw    : in  std_logic;
    rs    : in  std_logic_vector(3 downto 0);  -- A3..A0
    din   : in  std_logic_vector(7 downto 0);
    dout  : out std_logic_vector(7 downto 0);
    irq   : out std_logic;
    txd   : out std_logic_vector(3 downto 0);
    rxd   : in  std_logic_vector(3 downto 0)
  );
end sr4;

architecture rtl of sr4 is
  type q4_t is array(0 to 3) of std_logic_vector(7 downto 0);
  signal q    : q4_t;
  signal ien  : std_logic_vector(3 downto 0);
  signal irqs : std_logic_vector(3 downto 0);
  type lat_t is array(0 to 1) of std_logic_vector(7 downto 0);
  signal lat  : lat_t := (others => (others => '0'));   -- 0 = latch A, 1 = latch B
  signal bsel : std_logic_vector(11 downto 0);
  signal ch   : integer range 0 to 3;
begin
  ch <= to_integer(unsigned(rs(3 downto 2)));
  bsel <= lat(1)(6 downto 4) & lat(1)(2 downto 0) & lat(0)(6 downto 4) & lat(0)(2 downto 0);

  g : for i in 0 to 3 generate
    ien(i) <= en when ch = i and rs(1) = '0' else '0';
    u : entity work.acia6850
      generic map (CLK_HZ => CLK_HZ, BAUD => 9600, PROG => true)
      port map (clk => clk, rst => rst, en => ien(i), rw => rw, rs => rs(0),
                din => din, dout => q(i), irq => irqs(i),
                txd => txd(i), rxd => rxd(i), bsel => bsel(3 * i + 2 downto 3 * i));
  end generate;
  irq <= irqs(0) or irqs(1) or irqs(2) or irqs(3);

  process(clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        lat <= (others => (others => '0'));
      elsif en = '1' and rw = '0' and rs(1) = '1' then
        lat(to_integer(unsigned(rs(3 downto 3)))) <= din;
      end if;
    end if;
  end process;

  dout <= q(ch) when rs(1) = '0' else lat(to_integer(unsigned(rs(3 downto 3))));
end rtl;
