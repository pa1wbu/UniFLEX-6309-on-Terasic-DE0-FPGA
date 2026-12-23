-- SPDX-License-Identifier: BSD-2-Clause
-- Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
-- tb_de0: top-level check of uf_de0 (with sim/altpll_stub.vhd): console at 19200 baud,
-- and the text the LCD driver writes (one 32-character frame printed at the end).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb_de0 is
  generic (run_ms : integer := 120;
           boot_ms : integer := 0);            -- >0: type "D<CR>" at this time (SD boot)
end tb_de0;

architecture sim of tb_de0 is
  constant TBIT : time := 1 sec / 19200;
  signal clk50 : std_logic := '0';
  signal key   : std_logic_vector(2 downto 0) := "110";
  signal sw    : std_logic_vector(9 downto 0) := (others => '0');
  signal ledg  : std_logic_vector(9 downto 0);
  signal h0, h1, h2, h3 : std_logic_vector(7 downto 0);
  signal txd, rts, en, rs, rw, blon : std_logic;
  signal ldata : std_logic_vector(7 downto 0);
  signal dclk, dcke, dcs, dras, dcas, dwe, dldqm, dudqm : std_logic;
  signal dba : std_logic_vector(1 downto 0);
  signal daddr : std_logic_vector(12 downto 0);
  signal ddq : std_logic_vector(15 downto 0);
  signal dclk_board : std_logic;
  signal done  : boolean := false;
  signal rxd   : std_logic := '1';
  signal sdclk, sdcmd, sddat0, sddat3 : std_logic;
  type frame_t is array(0 to 33) of character;
  signal frame : frame_t := (others => '.');
begin
  dut : entity work.uf_de0
    port map (CLOCK_50 => clk50, KEY => key, SW => sw, LEDG => ledg,
              HEX0 => h0, HEX1 => h1, HEX2 => h2, HEX3 => h3,
              UART_RXD => rxd, UART_TXD => txd, UART_RTS => rts, UART_CTS => '0',
              LCD_DATA => ldata, LCD_RS => rs, LCD_RW => rw, LCD_EN => en, LCD_BLON => blon,
              DRAM_CLK => dclk, DRAM_CKE => dcke, DRAM_CS_N => dcs, DRAM_RAS_N => dras,
              DRAM_CAS_N => dcas, DRAM_WE_N => dwe, DRAM_BA => dba, DRAM_ADDR => daddr,
              DRAM_LDQM => dldqm, DRAM_UDQM => dudqm, DRAM_DQ => ddq,
              SD_CLK => sdclk, SD_CMD => sdcmd, SD_DAT0 => sddat0, SD_DAT3 => sddat3);
  card : entity work.sd_model
    port map (sck => sdclk, cs_n => sddat3, mosi => sdcmd, miso => sddat0);
  typer : process
    procedure txc(c : character) is
      variable v : std_logic_vector(7 downto 0);
    begin
      v := std_logic_vector(to_unsigned(character'pos(c), 8));
      rxd <= '0'; wait for TBIT;
      for i in 0 to 7 loop rxd <= v(i); wait for TBIT; end loop;
      rxd <= '1'; wait for 2 * TBIT;
    end procedure;
  begin
    if boot_ms = 0 then wait; end if;
    wait for boot_ms * 1 ms;
    txc('D'); txc(CR);
    wait;
  end process;
  dclk_board <= dclk after 1.5 ns;
  chip : entity work.sdram_model
    port map (clk => dclk_board, cke => dcke, cs_n => dcs, ras_n => dras, cas_n => dcas,
              we_n => dwe, ba => dba, a => daddr, dqm(0) => dldqm, dqm(1) => dudqm, dq => ddq);

  clk50 <= not clk50 after 10 ns when not done else '0';
  key(0) <= '1' after 1 us;

  rx : process
    variable l : line; variable c : std_logic_vector(7 downto 0); variable ch : character;
  begin
    write(l, string'("CON| "));
    loop
      wait until txd = '0'; wait for TBIT / 2;
      for i in 0 to 7 loop wait for TBIT; c(i) := txd; end loop;
      wait for TBIT;
      ch := character'val(to_integer(unsigned(c)));
      if ch = CR or ch = LF then
        if l'length > 5 then writeline(output, l); write(l, string'("CON| ")); end if;
      elsif ch >= ' ' and ch <= '~' then write(l, ch);
      end if;
    end loop;
  end process;

  -- LCD: follow the address commands ($80 line 1, $C0 line 2) and record characters
  lcdmon : process
    variable pos : integer := 0; variable n : integer := 0; variable l : line;
  begin
    loop
      wait until falling_edge(en);
      if rs = '0' then
        if ldata = x"80" then pos := 0; elsif ldata = x"C0" then pos := 16; end if;
      else
        if pos < 32 then frame(pos) <= character'val(to_integer(unsigned(ldata))); end if;
        pos := pos + 1;
      end if;
    end loop;
  end process;

  stop : process
    variable l : line;
  begin
    wait for run_ms * 1 ms;
    write(l, string'("LCD1| ")); for i in 0 to 15 loop write(l, frame(i)); end loop; writeline(output, l);
    write(l, string'("LCD2| ")); for i in 16 to 31 loop write(l, frame(i)); end loop; writeline(output, l);
    write(l, string'("LEDG=") & integer'image(to_integer(unsigned(ledg))) &
             string'(" RTS=") & std_logic'image(rts) & string'(" BLON=") & std_logic'image(blon) &
             string'(" dp(busy,sdrdy,sderr)=") & std_logic'image(h0(7)) & std_logic'image(h1(7)) & std_logic'image(h2(7)));
    writeline(output, l);
    done <= true; wait;
  end process;
end sim;
