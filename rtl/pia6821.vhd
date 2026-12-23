-- SPDX-License-Identifier: BSD-2-Clause
-- Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
-- pia6821.vhd : MC6821 PIA, subset sufficient for the CPU09MON board
-- DE0 UniFLEX project
--
-- rs(1:0): 0 = PRA/DDRA (CRA bit 2 selects), 1 = CRA, 2 = PRB/DDRB, 3 = CRB
-- CA1/CB1 are edge-sensitive interrupt inputs (CRx bit 1 selects the active edge,
-- CRx bit 0 enables the IRQ output, CRx bit 7 is the flag, cleared by reading PRx).
-- CA2/CB2 are not implemented (read as inputs without interrupts).
-- On the CPU09MON: port A = ROM page select / timer enable (PA0) / timer bits,
-- CA1 = 100 Hz tick, port B = LIGHTS LEDs, CB1 = memory trap.
library ieee;
use ieee.std_logic_1164.all;

entity pia6821 is
  port (
    clk    : in  std_logic;
    rst    : in  std_logic;
    en     : in  std_logic;                     -- access strobe (one clock)
    rw     : in  std_logic;
    rs     : in  std_logic_vector(1 downto 0);
    din    : in  std_logic_vector(7 downto 0);
    dout   : out std_logic_vector(7 downto 0);
    irqa   : out std_logic;
    irqb   : out std_logic;
    pa_in  : in  std_logic_vector(7 downto 0);
    pa_out : out std_logic_vector(7 downto 0);  -- output register gated by DDR, inputs read '1'
    pb_in  : in  std_logic_vector(7 downto 0);
    pb_out : out std_logic_vector(7 downto 0);
    ca1    : in  std_logic;
    cb1    : in  std_logic
  );
end pia6821;

architecture rtl of pia6821 is
  signal ora, ddra, orb, ddrb : std_logic_vector(7 downto 0);
  signal cra, crb : std_logic_vector(7 downto 0);     -- bit 7 = IRQx1 flag, bit 6 unused (0)
  signal ca1_d, cb1_d : std_logic;
  signal pa_pins, pb_pins : std_logic_vector(7 downto 0);
begin
  pa_pins <= (ora and ddra) or (pa_in and not ddra);
  pb_pins <= (orb and ddrb) or (pb_in and not ddrb);
  pa_out  <= (ora and ddra) or not ddra;
  pb_out  <= (orb and ddrb) or not ddrb;

  irqa <= cra(7) and cra(0);
  irqb <= crb(7) and crb(0);

  -- when CRx bit 2 = 0 the data register address reads the DDR instead
  dout <= pa_pins when rs = "00" and cra(2) = '1' else
          ddra    when rs = "00" else
          cra     when rs = "01" else
          pb_pins when rs = "10" and crb(2) = '1' else
          ddrb    when rs = "10" else
          crb;

  process(clk)
  begin
    if rising_edge(clk) then
      ca1_d <= ca1;
      cb1_d <= cb1;
      if rst = '1' then
        ora <= (others => '0'); ddra <= (others => '0'); cra <= (others => '0');
        orb <= (others => '0'); ddrb <= (others => '0'); crb <= (others => '0');
      else
        -- edge detection on CA1 / CB1
        if (cra(1) = '1' and ca1_d = '0' and ca1 = '1') or (cra(1) = '0' and ca1_d = '1' and ca1 = '0') then
          cra(7) <= '1';
        end if;
        if (crb(1) = '1' and cb1_d = '0' and cb1 = '1') or (crb(1) = '0' and cb1_d = '1' and cb1 = '0') then
          crb(7) <= '1';
        end if;
        if en = '1' then
          case rs is
          when "00" =>
            if rw = '0' then
              if cra(2) = '1' then ora <= din; else ddra <= din; end if;
            elsif cra(2) = '1' then
              cra(7) <= '0';                 -- reading PRA clears the flag
            end if;
          when "01" =>
            if rw = '0' then cra(5 downto 0) <= din(5 downto 0); end if;
          when "10" =>
            if rw = '0' then
              if crb(2) = '1' then orb <= din; else ddrb <= din; end if;
            elsif crb(2) = '1' then
              crb(7) <= '0';
            end if;
          when others =>
            if rw = '0' then crb(5 downto 0) <= din(5 downto 0); end if;
          end case;
        end if;
      end if;
    end if;
  end process;
end rtl;
