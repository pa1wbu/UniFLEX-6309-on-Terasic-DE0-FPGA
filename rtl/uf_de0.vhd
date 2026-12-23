-- SPDX-License-Identifier: BSD-2-Clause
-- Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
-- uf_de0.vhd : Terasic DE0 (Cyclone III EP3C16F484C6) top level
-- DE0 UniFLEX project
--
--   CLOCK_50 -> PLL -> 25 MHz system clock, and the same inverted for DRAM_CLK
--   SDRAM    1 MB of the 8 MB chip as UniFLEX RAM ($00000-$F7FFF)
--   KEY[0]   reset (press)            KEY[1]  NMI (press)
--   UART     console ACIA on the on-board ADM3202 (RS-232 levels), 19200 8N1
--   LEDG[7:0] PIA port B (kernel LIGHTS)   LEDG[8] user state   LEDG[9] trap seen
--   HEX3..0  SW[1:0] = 00 CPU address, 01 physical address A15..A0,
--                      10 state counter / map / task, 11 physical page + LIGHTS
--   SD card  CPU09IDE emulation at $F100, drive 0 = raw SD card (SPI mode, image at sector 0)
--            HEX0 dp = disk busy, HEX1 dp = SD card initialised, HEX2 dp = SD error seen
--   LCD      line 1: "A=cpu  P=phys   "  line 2: "S=s T=tt K L=ll !"
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity uf_de0 is
  port (
    CLOCK_50  : in  std_logic;
    KEY       : in  std_logic_vector(2 downto 0);
    SW        : in  std_logic_vector(9 downto 0);
    LEDG      : out std_logic_vector(9 downto 0);
    HEX0      : out std_logic_vector(7 downto 0);   -- segments a..g, dp (active low)
    HEX1      : out std_logic_vector(7 downto 0);
    HEX2      : out std_logic_vector(7 downto 0);
    HEX3      : out std_logic_vector(7 downto 0);
    UART_RXD  : in  std_logic;
    UART_TXD  : out std_logic;
    UART_RTS  : out std_logic;
    UART_CTS  : in  std_logic;
    LCD_DATA  : out std_logic_vector(7 downto 0);
    LCD_RS    : out std_logic;
    LCD_RW    : out std_logic;
    LCD_EN    : out std_logic;
    LCD_BLON  : out std_logic;
    DRAM_CLK  : out std_logic;
    DRAM_CKE  : out std_logic;
    DRAM_CS_N, DRAM_RAS_N, DRAM_CAS_N, DRAM_WE_N : out std_logic;
    DRAM_BA   : out std_logic_vector(1 downto 0);
    DRAM_ADDR : out std_logic_vector(12 downto 0);
    DRAM_LDQM, DRAM_UDQM : out std_logic;
    DRAM_DQ   : inout std_logic_vector(15 downto 0);
    SD_CLK    : out std_logic;
    SD_CMD    : out std_logic;                      -- MOSI
    SD_DAT0   : in  std_logic;                      -- MISO
    SD_DAT3   : out std_logic                       -- CS_n
  );
end uf_de0;

architecture rtl of uf_de0 is
  component altpll
    generic (
      bandwidth_type          : string;
      clk0_divide_by          : natural;
      clk1_divide_by          : natural;
      clk1_duty_cycle         : natural;
      clk1_multiply_by        : natural;
      clk1_phase_shift        : string;
      clk0_duty_cycle         : natural;
      clk0_multiply_by        : natural;
      clk0_phase_shift        : string;
      compensate_clock        : string;
      inclk0_input_frequency  : natural;
      intended_device_family  : string;
      lpm_hint                : string;
      lpm_type                : string;
      operation_mode          : string;
      pll_type                : string;
      port_activeclock        : string; port_areset      : string;
      port_clkbad0            : string; port_clkbad1     : string;
      port_clkloss            : string; port_clkswitch   : string;
      port_configupdate       : string; port_fbin        : string;
      port_inclk0             : string; port_inclk1      : string;
      port_locked             : string; port_pfdena      : string;
      port_phasecounterselect : string; port_phasedone   : string;
      port_phasestep          : string; port_phaseupdown : string;
      port_pllena             : string; port_scanaclr    : string;
      port_scanclk            : string; port_scanclkena  : string;
      port_scandata           : string; port_scandataout : string;
      port_scandone           : string; port_scanread    : string;
      port_scanwrite          : string;
      port_clk0 : string; port_clk1 : string; port_clk2 : string;
      port_clk3 : string; port_clk4 : string;
      port_extclk0 : string; port_extclk1 : string; port_extclk2 : string; port_extclk3 : string;
      self_reset_on_loss_lock : string;
      width_clock             : natural
    );
    port (
      areset : in  std_logic;
      inclk  : in  std_logic_vector(1 downto 0);
      clk    : out std_logic_vector(4 downto 0);
      locked : out std_logic
    );
  end component;

  signal pll_clk  : std_logic_vector(4 downto 0);
  signal pll_in   : std_logic_vector(1 downto 0);
  signal clk      : std_logic;
  signal locked   : std_logic;
  signal rst_sr   : std_logic_vector(3 downto 0) := (others => '1');
  signal rst      : std_logic := '1';
  signal nmi_s    : std_logic_vector(1 downto 0) := "00";
  signal rxd_s    : std_logic_vector(1 downto 0) := "11";

  signal lights   : std_logic_vector(7 downto 0);
  signal st_addr  : std_logic_vector(15 downto 0);
  signal st_phys  : std_logic_vector(19 downto 0);
  signal st_count : std_logic_vector(3 downto 0);
  signal st_umap, st_trap : std_logic;
  signal st_task  : std_logic_vector(5 downto 0);
  signal hexval   : std_logic_vector(15 downto 0);
  signal text     : std_logic_vector(255 downto 0);
  signal mapc, trapc : std_logic_vector(7 downto 0);
  signal sd_dqm   : std_logic_vector(1 downto 0);
  signal blk_req, blk_wr, blk_done, blk_err, buf_we, ide_led : std_logic;
  signal blk_lba  : std_logic_vector(27 downto 0);
  signal buf_a    : std_logic_vector(8 downto 0);
  signal buf_wd, buf_rd : std_logic_vector(7 downto 0);
  signal sd_rdy, sd_busy, miso_s, sd_errseen : std_logic := '0';

  function seg7(v : std_logic_vector(3 downto 0)) return std_logic_vector is
  begin  -- returns g..a, active low
    case v is
    when x"0" => return "1000000"; when x"1" => return "1111001";
    when x"2" => return "0100100"; when x"3" => return "0110000";
    when x"4" => return "0011001"; when x"5" => return "0010010";
    when x"6" => return "0000010"; when x"7" => return "1111000";
    when x"8" => return "0000000"; when x"9" => return "0010000";
    when x"A" => return "0001000"; when x"B" => return "0000011";
    when x"C" => return "1000110"; when x"D" => return "0100001";
    when x"E" => return "0000110"; when others => return "0001110";
    end case;
  end function;

  function hexc(v : std_logic_vector(3 downto 0)) return std_logic_vector is
  begin
    if unsigned(v) < 10 then
      return std_logic_vector(to_unsigned(48 + to_integer(unsigned(v)), 8));
    else
      return std_logic_vector(to_unsigned(55 + to_integer(unsigned(v)), 8));
    end if;
  end function;

  function ch(c : character) return std_logic_vector is
  begin
    return std_logic_vector(to_unsigned(character'pos(c), 8));
  end function;
begin
  -- ---------------------------------------------------------------- clock / reset
  pll : altpll
    generic map (
      bandwidth_type => "AUTO", clk0_divide_by => 2, clk0_duty_cycle => 50,
      clk0_multiply_by => 1, clk0_phase_shift => "0", compensate_clock => "CLK0",
      clk1_divide_by => 2, clk1_duty_cycle => 50, clk1_multiply_by => 1,
      clk1_phase_shift => "20000",                        -- 180 deg at 25 MHz: SDRAM clock
      inclk0_input_frequency => 20000, intended_device_family => "Cyclone III",
      lpm_hint => "CBX_MODULE_PREFIX=uf_pll", lpm_type => "altpll",
      operation_mode => "NORMAL", pll_type => "AUTO",
      port_activeclock => "PORT_UNUSED", port_areset => "PORT_UNUSED",
      port_clkbad0 => "PORT_UNUSED", port_clkbad1 => "PORT_UNUSED",
      port_clkloss => "PORT_UNUSED", port_clkswitch => "PORT_UNUSED",
      port_configupdate => "PORT_UNUSED", port_fbin => "PORT_UNUSED",
      port_inclk0 => "PORT_USED", port_inclk1 => "PORT_UNUSED",
      port_locked => "PORT_USED", port_pfdena => "PORT_UNUSED",
      port_phasecounterselect => "PORT_UNUSED", port_phasedone => "PORT_UNUSED",
      port_phasestep => "PORT_UNUSED", port_phaseupdown => "PORT_UNUSED",
      port_pllena => "PORT_UNUSED", port_scanaclr => "PORT_UNUSED",
      port_scanclk => "PORT_UNUSED", port_scanclkena => "PORT_UNUSED",
      port_scandata => "PORT_UNUSED", port_scandataout => "PORT_UNUSED",
      port_scandone => "PORT_UNUSED", port_scanread => "PORT_UNUSED",
      port_scanwrite => "PORT_UNUSED",
      port_clk0 => "PORT_USED", port_clk1 => "PORT_USED", port_clk2 => "PORT_UNUSED",
      port_clk3 => "PORT_UNUSED", port_clk4 => "PORT_UNUSED",
      port_extclk0 => "PORT_UNUSED", port_extclk1 => "PORT_UNUSED",
      port_extclk2 => "PORT_UNUSED", port_extclk3 => "PORT_UNUSED",
      self_reset_on_loss_lock => "OFF", width_clock => 5)
    port map (areset => '0', inclk => pll_in, clk => pll_clk, locked => locked);
  pll_in <= '0' & CLOCK_50;
  clk <= pll_clk(0);
  DRAM_CLK <= pll_clk(1);

  process(clk)
  begin
    if rising_edge(clk) then
      if locked = '0' or KEY(0) = '0' then
        rst_sr <= (others => '1');
      else
        rst_sr <= rst_sr(2 downto 0) & '0';
      end if;
      rst   <= rst_sr(3);
      nmi_s <= nmi_s(0) & not KEY(1);
      rxd_s <= rxd_s(0) & UART_RXD;
    end if;
  end process;

  -- ---------------------------------------------------------------- the system
  soc : entity work.uf_soc
    generic map (CLK_HZ => 25000000, BAUD => 19200, USE_SDRAM => true, RAM_PAGES => 8, TIMER_HZ => 100)
    port map (clk => clk, rst => rst, uart_txd => UART_TXD, uart_rxd => rxd_s(1),
              lights => lights, ext_irq => '0', ext_firq => '0', ext_nmi => nmi_s(1),
              st_addr => st_addr, st_phys => st_phys, st_count => st_count,
              st_umap => st_umap, st_task => st_task, st_trap => st_trap,
              sd_addr => DRAM_ADDR, sd_ba => DRAM_BA, sd_cs_n => DRAM_CS_N, sd_ras_n => DRAM_RAS_N,
              sd_cas_n => DRAM_CAS_N, sd_we_n => DRAM_WE_N, sd_cke => DRAM_CKE, sd_dqm => sd_dqm,
              sd_dq => DRAM_DQ,
              blk_req => blk_req, blk_wr => blk_wr, blk_lba => blk_lba, blk_done => blk_done,
              blk_err => blk_err, buf_a => buf_a, buf_wd => buf_wd, buf_we => buf_we,
              buf_rd => buf_rd, ide_led => ide_led);

  -- ---------------------------------------------------------------- SD card
  sdc : entity work.sd_spi
    generic map (SLOW_DIV => 32, FAST_DIV => 1, LBA_OFFSET => 0)
    port map (clk => clk, rst => rst, blk_req => blk_req, blk_wr => blk_wr, blk_lba => blk_lba,
              blk_done => blk_done, blk_err => blk_err, buf_a => buf_a, buf_wd => buf_wd,
              buf_we => buf_we, buf_rd => buf_rd, sd_clk => SD_CLK, sd_cs_n => SD_DAT3,
              sd_mosi => SD_CMD, sd_miso => miso_s, ready => sd_rdy, sdhc => open, busy => sd_busy);
  miso_s <= SD_DAT0;
  process(clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then sd_errseen <= '0';
      elsif blk_done = '1' and blk_err = '1' then sd_errseen <= '1'; end if;
    end if;
  end process;
  DRAM_LDQM <= sd_dqm(0);
  DRAM_UDQM <= sd_dqm(1);

  UART_RTS <= '0';            -- asserted on the RS-232 side (the ADM3202 inverts)

  -- ---------------------------------------------------------------- LEDs / 7-segment
  LEDG(7 downto 0) <= lights;
  LEDG(8) <= '1' when st_count = "1111" else '0';
  LEDG(9) <= st_trap;

  with SW(1 downto 0) select hexval <=
    st_addr                                             when "00",
    st_phys(15 downto 0)                                when "01",
    st_count & "000" & st_umap & "00" & st_task         when "10",
    st_phys(19 downto 12) & lights                      when others;

  HEX0 <= not ide_led    & seg7(hexval(3 downto 0));
  HEX1 <= not sd_rdy     & seg7(hexval(7 downto 4));
  HEX2 <= not sd_errseen & seg7(hexval(11 downto 8));
  HEX3 <= '1' & seg7(hexval(15 downto 12));

  -- ---------------------------------------------------------------- LCD
  text <= ch('A') & ch('=') & hexc(st_addr(15 downto 12)) & hexc(st_addr(11 downto 8)) &
          hexc(st_addr(7 downto 4)) & hexc(st_addr(3 downto 0)) & ch(' ') & ch(' ') &
          ch('P') & ch('=') & hexc(st_phys(19 downto 16)) & hexc(st_phys(15 downto 12)) &
          hexc(st_phys(11 downto 8)) & hexc(st_phys(7 downto 4)) & hexc(st_phys(3 downto 0)) & ch(' ') &
          ch('S') & ch('=') & hexc(st_count) & ch(' ') &
          ch('T') & ch('=') & hexc("00" & st_task(5 downto 4)) & hexc(st_task(3 downto 0)) & ch(' ') &
          mapc & ch(' ') & ch('L') & ch('=') & hexc(lights(7 downto 4)) & hexc(lights(3 downto 0)) &
          trapc;
  mapc  <= ch('U') when st_umap = '1' else ch('K');
  trapc <= ch('!') when st_trap = '1' else ch(' ');
  LCD_BLON <= '1';
  lcd : entity work.lcd1602
    generic map (CLK_HZ => 25000000)
    port map (clk => clk, rst => rst,
              text => text,
              lcd_data => LCD_DATA, lcd_rs => LCD_RS, lcd_rw => LCD_RW, lcd_en => LCD_EN);
end rtl;
