-- SPDX-License-Identifier: BSD-2-Clause
-- Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
-- sdram_ctrl.vhd : simple single-access SDRAM controller for the DE0
-- (Zentel A3V64S40ETP, 4 banks x 4096 rows x 256 columns x 16 bit)
-- DE0 UniFLEX project
--
-- * runs on the system clock (25 MHz); the SDRAM clock pin is driven with the
--   inverted clock (180 deg), so commands/data change mid-period at the chip
-- * one access per request, ACTIVE -> READ/WRITE with auto-precharge, burst 1, CL 2
-- * refresh every REFRESH_CLKS clocks (4096 rows / 64 ms -> 15.6 us)
-- * request interface: 'req' is a one-clock strobe, only while 'busy' = '0'; 'ack' is a
--   one-clock pulse when the write has been issued or the read data is in 'rdata';
--   'rnext' is high in the clock before the read data is captured (stage 6: the CPU is
--   released at that edge, and writes are posted, the CPU does not wait for them)
-- At 25 MHz (40 ns) every SDRAM minimum time (tRCD, tRP, tRC, tWR, tRFC, tMRD)
-- is covered by one or two clocks.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity sdram_ctrl is
  generic (
    CLK_HZ       : integer := 25000000;
    REFRESH_CLKS : integer := 370;         -- < 15.6 us at 25 MHz
    INIT_CLKS    : integer := 5000         -- 200 us power-up wait at 25 MHz
  );
  port (
    clk     : in  std_logic;
    rst     : in  std_logic;
    -- request side
    req     : in  std_logic;
    we      : in  std_logic;
    addr    : in  std_logic_vector(21 downto 0);   -- word address: bank(21:20) row(19:8) col(7:0)
    wdata   : in  std_logic_vector(15 downto 0);
    wmask   : in  std_logic_vector(1 downto 0);    -- '1' = byte not written (DQM); (1)=upper
    rdata   : out std_logic_vector(15 downto 0);
    ack     : out std_logic;
    ready   : out std_logic;                       -- initialisation done
    busy    : out std_logic;                       -- an access or refresh is pending or running
    rnext   : out std_logic;                       -- read data is captured into rdata at the next edge
    rdq     : out std_logic_vector(15 downto 0);   -- the DQ pins (for a cache fill at that same edge)
    -- SDRAM pins
    sd_addr : out std_logic_vector(12 downto 0);
    sd_ba   : out std_logic_vector(1 downto 0);
    sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n : out std_logic;
    sd_cke  : out std_logic;
    sd_dqm  : out std_logic_vector(1 downto 0);
    sd_dq   : inout std_logic_vector(15 downto 0)
  );
end sdram_ctrl;

architecture rtl of sdram_ctrl is
  -- command = cs_n ras_n cas_n we_n
  constant CMD_NOP   : std_logic_vector(3 downto 0) := "0111";
  constant CMD_ACT   : std_logic_vector(3 downto 0) := "0011";
  constant CMD_READ  : std_logic_vector(3 downto 0) := "0101";
  constant CMD_WRITE : std_logic_vector(3 downto 0) := "0100";
  constant CMD_PRE   : std_logic_vector(3 downto 0) := "0010";
  constant CMD_REF   : std_logic_vector(3 downto 0) := "0001";
  constant CMD_MRS   : std_logic_vector(3 downto 0) := "0000";
  -- mode register: burst length 1, sequential, CAS latency 2, burst write = single
  constant MODE      : std_logic_vector(12 downto 0) := "0000000100000";

  type st_t is (S_INIT_WAIT, S_INIT_PRE, S_INIT_REF, S_INIT_MRS, S_IDLE,
                S_RW, S_RD1, S_RD2, S_RD3, S_WR1, S_WR2, S_REF1, S_REF2, S_WAIT);
  signal st      : st_t := S_INIT_WAIT;
  signal cnt     : integer range 0 to INIT_CLKS := 0;
  signal nref    : integer range 0 to 8 := 0;
  signal refcnt  : integer range 0 to REFRESH_CLKS := 0;
  signal ref_due : std_logic := '0';
  signal cmd     : std_logic_vector(3 downto 0) := CMD_NOP;
  signal pend    : std_logic := '0';
  signal p_we    : std_logic;
  signal p_addr  : std_logic_vector(21 downto 0);
  signal p_wdata : std_logic_vector(15 downto 0);
  signal p_mask  : std_logic_vector(1 downto 0);
  signal dq_oe   : std_logic := '0';
  signal dq_out  : std_logic_vector(15 downto 0);
begin
  sd_cs_n  <= cmd(3);
  sd_ras_n <= cmd(2);
  sd_cas_n <= cmd(1);
  sd_we_n  <= cmd(0);
  sd_cke   <= '1';
  sd_dq    <= dq_out when dq_oe = '1' else (others => 'Z');
  busy     <= '0' when st = S_IDLE and pend = '0' else '1';
  rnext    <= '1' when st = S_RD3 else '0';
  rdq      <= sd_dq;

  process(clk)
  begin
    if rising_edge(clk) then
      ack   <= '0';
      cmd   <= CMD_NOP;
      dq_oe <= '0';
      -- refresh timer
      if refcnt = REFRESH_CLKS - 1 then
        refcnt <= 0; ref_due <= '1';
      else
        refcnt <= refcnt + 1;
      end if;
      -- latch a request (the CPU waits for ack, so at most one is pending)
      if req = '1' then
        pend <= '1'; p_we <= we; p_addr <= addr; p_wdata <= wdata; p_mask <= wmask;
      end if;

      if rst = '1' then
        st <= S_INIT_WAIT; cnt <= 0; pend <= '0'; ready <= '0'; sd_dqm <= "11";
      else
        case st is
        -- ---------------------------------------------------- power-up
        when S_INIT_WAIT =>
          sd_dqm <= "11";
          if cnt = INIT_CLKS - 1 then
            cnt <= 0; st <= S_INIT_PRE;
          else
            cnt <= cnt + 1;
          end if;
        when S_INIT_PRE =>
          cmd <= CMD_PRE; sd_addr <= (10 => '1', others => '0');   -- precharge all
          nref <= 0; cnt <= 0; st <= S_INIT_REF;
        when S_INIT_REF =>                       -- 8 auto refresh, 3 clocks apart
          if cnt = 0 then
            cmd <= CMD_REF;
            nref <= nref + 1;
          end if;
          if cnt = 2 then
            cnt <= 0;
            if nref = 8 then st <= S_INIT_MRS; end if;
          else
            cnt <= cnt + 1;
          end if;
        when S_INIT_MRS =>
          cmd <= CMD_MRS; sd_addr <= MODE; sd_ba <= "00";
          cnt <= 0; st <= S_WAIT;
          ready <= '1';
        -- ---------------------------------------------------- operation
        when S_IDLE =>
          sd_dqm <= "11";
          if ref_due = '1' then
            cmd <= CMD_REF; ref_due <= '0'; st <= S_REF1;
          elsif pend = '1' or req = '1' then
            if req = '1' then             -- use the strobe directly (saves a clock)
              sd_ba   <= addr(21 downto 20);
              sd_addr <= '0' & addr(19 downto 8);
            else
              sd_ba   <= p_addr(21 downto 20);
              sd_addr <= '0' & p_addr(19 downto 8);
            end if;
            cmd <= CMD_ACT; st <= S_RW;
          end if;
        when S_RW =>                             -- tRCD (20 ns) < 1 clock
          sd_addr <= "001" & "00" & p_addr(7 downto 0);   -- A10 = 1: auto precharge
          sd_ba   <= p_addr(21 downto 20);
          pend    <= '0';
          if p_we = '1' then
            cmd <= CMD_WRITE; dq_out <= p_wdata; dq_oe <= '1';
            sd_dqm <= p_mask;
            st  <= S_WR1;
          else
            cmd <= CMD_READ;
            sd_dqm <= "00";
            st  <= S_RD1;
          end if;
        -- READ is registered at edge E0 and reaches the chip at E0 + T/2.  With CL 2 the
        -- data is valid from E0 + T/2 + 2T + tAC until E0 + T/2 + 3T + tOH, so it is
        -- captured at E3 = E0 + 3T (here, in S_RD3).
        when S_RD1 =>
          st <= S_RD2;
        when S_RD2 =>
          st <= S_RD3;
        when S_RD3 =>
          rdata <= sd_dq;
          ack   <= '1';
          st    <= S_IDLE;
        when S_WR1 =>                            -- write recovery + auto precharge
          sd_dqm <= "11";
          ack <= '1';
          st  <= S_WR2;
        when S_WR2 =>
          st <= S_IDLE;
        when S_REF1 =>                           -- tRFC ~70 ns: 2 clocks
          st <= S_REF2;
        when S_REF2 =>
          st <= S_IDLE;
        when S_WAIT =>                           -- tMRD after the mode register set
          if cnt = 0 then
            cnt <= 1;
          else
            st <= S_IDLE;
          end if;
        end case;
      end if;
    end if;
  end process;
end rtl;
