-- SPDX-License-Identifier: BSD-2-Clause
-- Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
-- lcd1602.vhd : HD44780 16x2 LCD driver (8-bit, write only), continuously refreshes
-- 32 characters from 'text' (line 1 = chars 0..15, line 2 = 16..31).
-- DE0 UniFLEX project.  Timing from a 1 us tick; generous delays.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity lcd1602 is
  generic ( CLK_HZ : integer := 25000000 );
  port (
    clk      : in  std_logic;
    rst      : in  std_logic;
    text     : in  std_logic_vector(32*8-1 downto 0);   -- char 0 in bits 255:248
    lcd_data : out std_logic_vector(7 downto 0);
    lcd_rs   : out std_logic;
    lcd_rw   : out std_logic;
    lcd_en   : out std_logic
  );
end lcd1602;

architecture rtl of lcd1602 is
  constant US : integer := CLK_HZ / 1000000;
  signal ucnt  : integer range 0 to US := 0;
  signal tick  : std_logic := '0';
  signal wait_us : integer range 0 to 50000 := 0;
  type st_t is (S_POWER, S_INIT, S_SETUP, S_EHI, S_ELO, S_NEXT);
  signal st    : st_t := S_POWER;
  signal step  : integer range 0 to 63 := 0;
  signal idx   : integer range 0 to 33 := 0;
  signal byte  : std_logic_vector(7 downto 0);
  signal isdat : std_logic;
  signal dly   : integer range 0 to 50000;
  type init_t is array(0 to 6) of std_logic_vector(7 downto 0);
  constant INIT : init_t := (x"38", x"38", x"38", x"38", x"0C", x"01", x"06");
begin
  lcd_rw <= '0';

  process(clk)
  begin
    if rising_edge(clk) then
      tick <= '0';
      if ucnt = US - 1 then ucnt <= 0; tick <= '1'; else ucnt <= ucnt + 1; end if;
      if rst = '1' then
        st <= S_POWER; wait_us <= 50000; step <= 0; idx <= 0; lcd_en <= '0';
      elsif tick = '1' then
        if wait_us /= 0 then
          wait_us <= wait_us - 1;
        else
          case st is
          when S_POWER =>                       -- >40 ms after power-up
            st <= S_INIT; step <= 0;
          when S_INIT =>                        -- init commands
            byte <= INIT(step); isdat <= '0';
            if step = 0 or step = 5 then dly <= 5000; else dly <= 200; end if;
            st <= S_SETUP;
          when S_SETUP =>
            lcd_data <= byte; lcd_rs <= isdat;
            st <= S_EHI;
          when S_EHI =>
            lcd_en <= '1'; st <= S_ELO;
          when S_ELO =>
            lcd_en <= '0'; wait_us <= dly; st <= S_NEXT;
          when S_NEXT =>
            if step < 6 then                    -- still in the init list
              step <= step + 1; st <= S_INIT;
            else
              -- refresh items: 0 = line 1 address, 1..16 = chars 0..15,
              --                17 = line 2 address, 18..33 = chars 16..31
              st <= S_SETUP; dly <= 60;
              if idx = 0 then
                byte <= x"80"; isdat <= '0';
              elsif idx = 17 then
                byte <= x"C0"; isdat <= '0';
              elsif idx < 17 then
                byte <= text(255 - (idx - 1) * 8 downto 248 - (idx - 1) * 8); isdat <= '1';
              else
                byte <= text(255 - (idx - 2) * 8 downto 248 - (idx - 2) * 8); isdat <= '1';
              end if;
              if idx = 33 then idx <= 0; else idx <= idx + 1; end if;
            end if;
          end case;
        end if;
      end if;
    end if;
  end process;
end rtl;
