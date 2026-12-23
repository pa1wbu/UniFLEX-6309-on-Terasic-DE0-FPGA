-- SPDX-License-Identifier: BSD-2-Clause
-- Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
-- acia6850.vhd : MC6850 / HD63B50 ACIA, register compatible subset (8N1 only)
-- DE0 UniFLEX project (CPU09MON console port)
--
-- Registers:  rs=0 read status / write control, rs=1 read rx data / write tx data
-- Status:     b0 RDRF, b1 TDRE, b2 /DCD (0), b3 /CTS (0), b4 FE, b5 OVRN, b6 PE (0), b7 IRQ
-- Control:    b1:0 = 11 master reset, b6:5 = 01 TX irq enable, b7 RX irq enable.
--             Word select and clock divide bits are stored but the line format is
--             always 8N1 at BAUD (the CPU09MON baud rate jumper equivalent).
-- Bus access: 'en' is a one-clock strobe per CPU cycle; read side effects
--             (clear RDRF/OVRN on data read) happen on that strobe.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity acia6850 is
  generic (
    CLK_HZ : integer := 25000000;
    BAUD   : integer := 19200;
    PROG   : boolean := false                  -- true: rate from bsel (CPU09SR4 latch)
  );
  port (
    clk   : in  std_logic;
    rst   : in  std_logic;
    en    : in  std_logic;                     -- access strobe (chip selected, one clock)
    rw    : in  std_logic;                     -- '1' read
    rs    : in  std_logic;                     -- register select (A0)
    din   : in  std_logic_vector(7 downto 0);
    dout  : out std_logic_vector(7 downto 0);  -- valid while rs/rw are presented
    irq   : out std_logic;
    txd   : out std_logic;
    rxd   : in  std_logic;
    bsel  : in  std_logic_vector(2 downto 0) := "111"  -- 000 = 300 ... 111 = 38400 baud
  );
end acia6850;

architecture rtl of acia6850 is
  constant DIV16 : integer := CLK_HZ / (BAUD * 16);   -- clocks per 1/16 bit
  signal tick16  : std_logic;
  signal divcnt  : integer range 0 to 8191 := 0;
  signal divsel  : integer range 1 to 8191;
  -- divisors for 300 * 2**n baud, computed at elaboration (a constant table, no divider)
  type div_t is array(0 to 7) of integer;
  function mkdiv return div_t is
    variable t : div_t;
  begin
    for n in 0 to 7 loop
      t(n) := (CLK_HZ + 300 * 8 * 2**n) / (300 * 16 * 2**n);
    end loop;
    return t;
  end function;
  constant RDIV : div_t := mkdiv;

  signal cr      : std_logic_vector(7 downto 0) := "00000011";
  signal rdrf, tdre, ovrn, fe : std_logic;
  signal rdr, tdr : std_logic_vector(7 downto 0);

  -- transmitter
  signal tx_busy : std_logic;
  signal tx_sh   : std_logic_vector(9 downto 0);
  signal tx_bit  : integer range 0 to 10;
  signal tx_sub  : unsigned(3 downto 0);

  -- receiver
  signal rx_s1, rx_s2 : std_logic := '1';
  signal rx_busy : std_logic;
  signal rx_sub  : unsigned(3 downto 0);
  signal rx_bit  : integer range 0 to 9;
  signal rx_sh   : std_logic_vector(7 downto 0);

  signal mreset  : std_logic;
  signal status  : std_logic_vector(7 downto 0);
  signal irq_i   : std_logic;
begin
  mreset <= '1' when cr(1 downto 0) = "11" else '0';

  irq_i <= (cr(7) and (rdrf or ovrn)) or
           ((not cr(6)) and cr(5) and tdre);
  irq   <= irq_i and not mreset;
  -- in master reset the 6850 status reads 00 (UniFLEX ttconf probes for exactly this)
  status <= x"00" when mreset = '1' else irq_i & '0' & ovrn & fe & "00" & tdre & rdrf;
  dout  <= status when rs = '0' else rdr;

  divsel <= RDIV(to_integer(unsigned(bsel))) when PROG else DIV16;

  baudgen : process(clk)
  begin
    if rising_edge(clk) then
      tick16 <= '0';
      if divcnt >= divsel - 1 then
        divcnt <= 0;
        tick16 <= '1';
      else
        divcnt <= divcnt + 1;
      end if;
    end if;
  end process;

  main : process(clk)
  begin
    if rising_edge(clk) then
      rx_s1 <= rxd;
      rx_s2 <= rx_s1;
      if rst = '1' then
        cr <= "00000011";
        rdrf <= '0'; tdre <= '1'; ovrn <= '0'; fe <= '0';
        tx_busy <= '0'; txd <= '1'; rx_busy <= '0';
        rdr <= (others => '0'); tdr <= (others => '0');
      else
        -- ---------------- CPU access
        if en = '1' then
          if rw = '0' then
            if rs = '0' then
              cr <= din;
            else
              tdr  <= din;
              tdre <= '0';
            end if;
          elsif rs = '1' then            -- data read clears RDRF and OVRN
            rdrf <= '0';
            ovrn <= '0';
          end if;
        end if;
        if mreset = '1' then
          rdrf <= '0'; tdre <= '1'; ovrn <= '0'; fe <= '0';
          tx_busy <= '0'; txd <= '1'; rx_busy <= '0';
        else
          -- ---------------- transmitter
          if tx_busy = '0' then
            txd <= '1';
            if tdre = '0' and not (en = '1' and rw = '0' and rs = '1') then
              tx_sh   <= '1' & tdr & '0';     -- stop, data (lsb first), start
              tdre    <= '1';
              tx_busy <= '1';
              tx_bit  <= 0;
              tx_sub  <= (others => '0');
            end if;
          elsif tick16 = '1' then
            txd <= tx_sh(0);
            if tx_sub = 15 then
              tx_sub <= (others => '0');
              tx_sh  <= '1' & tx_sh(9 downto 1);
              if tx_bit = 9 then
                tx_busy <= '0';
              else
                tx_bit <= tx_bit + 1;
              end if;
            else
              tx_sub <= tx_sub + 1;
            end if;
          end if;
          -- ---------------- receiver (16x oversampling, sample mid-bit)
          if tick16 = '1' then
            if rx_busy = '0' then
              if rx_s2 = '0' then
                rx_busy <= '1';
                rx_sub  <= (others => '0');
                rx_bit  <= 0;
              end if;
            else
              rx_sub <= rx_sub + 1;
              if rx_sub = 7 then
                if rx_bit = 0 then
                  if rx_s2 = '1' then         -- false start bit
                    rx_busy <= '0';
                  end if;
                elsif rx_bit <= 8 then
                  rx_sh <= rx_s2 & rx_sh(7 downto 1);
                else                          -- stop bit
                  rx_busy <= '0';
                  fe      <= not rx_s2;
                  if rdrf = '1' then
                    ovrn <= '1';
                  else
                    rdr  <= rx_sh;
                    rdrf <= '1';
                  end if;
                end if;
                if rx_bit /= 9 then
                  rx_bit <= rx_bit + 1;
                end if;
              end if;
            end if;
          end if;
        end if;
      end if;
    end if;
  end process;
end rtl;
