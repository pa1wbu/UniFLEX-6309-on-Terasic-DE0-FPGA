-- SPDX-License-Identifier: BSD-2-Clause
-- Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
-- uf_soc.vhd : CPU09 UniFLEX system on chip
-- DE0 UniFLEX project
--
-- Reproduces, at register level, Kees Schoenmakers' CPU09 system
-- (github.com/kees1948/UniFLEX, GPL V3):
--   CPU09MM3 : HD6309 (cpu09h), DATBOX MMU (64 tasks x 16 pages of 4K, CPU side
--              $F400-$F7FF), system/user state counter + fuse, stack depth counter,
--              kernel/user map select ($FE02), task latch ($FE03), vector split
--              ($FFF0 kernel map / $FFE0 user map), ROM window $FE00-$FFFF in
--              system state ("XFEXX").  Equations from CPU_1/2/3.PDS.
--   CPU09MON : 2K UniBUG ROM at $FF800 (+ XFEXX), RAM from $00000, console ACIA at
--              $FF000, PIA at $FF004 (timer on port A / CA1, LIGHTS on port B,
--              memory trap on CB1), whitehole $FCxxx (00), blackhole $FDxxx (3F).
--              Equations from MON_1/2/3.PDS.
--
-- Bus timing (one clock 'clk', CPU registers on the falling edge, everything else
-- on the rising edge): every CPU cycle takes two clocks.
--   R0 (first rising edge, ph=0): decode the CPU address, DATBOX lookup, DATBOX
--                                 CPU-side access, state counter update
--   R1 (second rising edge, ph=1): physical access (RAM/ROM/IO), local registers
--   The CPU is held (hold='1') at the falling edge between R0 and R1 and samples
--   data_in at the falling edge after R1.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.unibug_e_pkg.all;

entity uf_soc is
  generic (
    CLK_HZ     : integer := 25000000;
    BAUD       : integer := 19200;
    USE_SDRAM  : boolean := false;      -- true: RAM $00000-$F7FFF in SDRAM (sdram_ctrl)
    RAM_PAGES  : integer := 8;          -- on-chip RAM (USE_SDRAM false), 4K pages from $00000
    TIMER_HZ   : integer := 100;        -- CA1 tick (PA7); PA4..PA6 are 8x, 4x, 2x
    USE_CACHE  : boolean := true        -- 16 KB read cache in front of the SDRAM
  );
  port (
    clk       : in  std_logic;
    rst       : in  std_logic;          -- synchronous, active high
    uart_txd  : out std_logic;
    uart_rxd  : in  std_logic;
    lights    : out std_logic_vector(7 downto 0);   -- PIA port B (kernel LIGHTS)
    ext_irq   : in  std_logic := '0';
    ext_firq  : in  std_logic := '0';
    ext_nmi   : in  std_logic := '0';
    -- status for displays
    st_addr   : out std_logic_vector(15 downto 0);  -- CPU address of the last cycle
    st_pc     : out std_logic_vector(15 downto 0);  -- address of the last opcode fetch (debug)
    st_ill    : out std_logic;                      -- 6309 illegal-op trap seen (debug)
    st_illpc  : out std_logic_vector(15 downto 0);  -- last opcode fetch before the first one
    st_mtrap  : out std_logic;                      -- PIA memory trap seen (debug)
    st_phys   : out std_logic_vector(19 downto 0);  -- physical address of the last bus cycle
    st_count  : out std_logic_vector(3 downto 0);   -- system/user state counter (F = user)
    st_umap   : out std_logic;                      -- user map selected
    st_task   : out std_logic_vector(5 downto 0);
    st_trap   : out std_logic;                      -- MD.IL or blackhole trap seen (sticky)
    -- SDRAM pins (USE_SDRAM)
    sd_addr   : out std_logic_vector(12 downto 0);
    sd_ba     : out std_logic_vector(1 downto 0);
    sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n, sd_cke : out std_logic;
    sd_dqm    : out std_logic_vector(1 downto 0);
    sd_dq     : inout std_logic_vector(15 downto 0) := (others => 'Z');
    -- CPU09IDE emulation: block device backend (SD card controller or simulation model)
    blk_req   : out std_logic;
    blk_wr    : out std_logic;
    blk_lba   : out std_logic_vector(27 downto 0);
    blk_done  : in  std_logic := '0';
    blk_err   : in  std_logic := '0';
    buf_a     : in  std_logic_vector(8 downto 0) := (others => '0');
    buf_wd    : in  std_logic_vector(7 downto 0) := (others => '0');
    buf_we    : in  std_logic := '0';
    buf_rd    : out std_logic_vector(7 downto 0);
    ide_led   : out std_logic;
    ser_txd   : out std_logic_vector(3 downto 0);   -- CPU09SR4 tty01..tty04
    ser_rxd   : in  std_logic_vector(3 downto 0) := "1111"
  );
end uf_soc;

architecture rtl of uf_soc is
  -- CPU
  signal cpu_addr  : std_logic_vector(15 downto 0);
  signal cpu_dout, cpu_din : std_logic_vector(7 downto 0);
  signal cpu_rw, cpu_vma, cpu_ba, cpu_bs, cpu_lic, cpu_ifetch : std_logic;
  signal cpu_irq, cpu_firq, cpu_nmi : std_logic;
  signal dbg_fetch : std_logic;
  signal pc_q      : std_logic_vector(15 downto 0) := (others => '0');
  signal ill_seen, mtrap_seen : std_logic := '0';
  signal dbg_regs  : std_logic_vector(135 downto 0);
  signal hold     : std_logic := '0';
  -- bus sequencer: R0 = first half (decode, DATBOX), R1 = second half (access),
  -- WT = waiting for the SDRAM
  type bst_t is (B_R0, B_R1, B_WT, B_SB, B_DMA, B_DMA2);   -- B_SB: SDRAM busy with a posted write
  signal bst      : bst_t := B_R0;
  signal r0, r1   : std_logic;
  signal sd_req, sd_ack, sd_ready, sd_byte : std_logic := '0';
  signal sd_rdata : std_logic_vector(15 downto 0);
  signal sd_q     : std_logic_vector(7 downto 0);
  signal sd_waddr : std_logic_vector(21 downto 0);
  signal sd_wmask : std_logic_vector(1 downto 0);
  signal sd_wr    : std_logic;
  -- stage 6: posted writes and early read release
  signal sd_busy, sd_rnext, sd_free, dma_go : std_logic;
  signal sd_rdq   : std_logic_vector(15 downto 0);
  signal sw_addr  : std_logic_vector(21 downto 0) := (others => '0');   -- CPU request, latched at R1
  signal sw_mask  : std_logic_vector(1 downto 0) := "11";
  signal sw_data  : std_logic_vector(15 downto 0) := (others => '0');
  signal sw_we    : std_logic := '0';
  -- IDE card and its DMA
  signal ide_en, ide_irq : std_logic;
  signal ide_q    : std_logic_vector(7 downto 0);
  signal dma_req, dma_we, dma_ack, dma_pend, dsel : std_logic := '0';
  signal dma_addr : std_logic_vector(19 downto 0);
  signal dma_wdata, dma_rdata : std_logic_vector(7 downto 0);
  signal ram_addr : std_logic_vector(19 downto 0);
  signal ram_wd   : std_logic_vector(7 downto 0);
  signal ram_we, ram_go : std_logic;
  signal sd_wd    : std_logic_vector(15 downto 0);

  -- CPU09MM3 state
  signal cnt      : unsigned(3 downto 0) := "0000";   -- 74HC193: F = user state
  signal fuse     : std_logic := '0';
  signal iack_prev: std_logic := '0';
  signal umap     : std_logic := '0';                 -- $FE02 bit 7: 1 = user map
  signal task     : std_logic_vector(5 downto 0) := (others => '0');
  signal stkcnt   : unsigned(7 downto 0) := (others => '0');

  -- decode (combinational, used at R0)
  signal cnt_eff  : unsigned(3 downto 0);
  signal sys, iack, a_hi, lclio, xfexx, datsel, busacc : std_logic;
  signal rom_a_cpu: std_logic_vector(10 downto 0);

  -- latched at R0 for the R1 half
  signal c_vma, c_rw, c_lclio, c_xfexx, c_dat, c_bus, c_user : std_logic := '0';
  signal c_addr   : std_logic_vector(15 downto 0);
  signal c_rom_a  : std_logic_vector(10 downto 0);
  signal phys     : std_logic_vector(19 downto 0);

  -- memories
  type ram_t is array(0 to RAM_PAGES*4096-1) of std_logic_vector(7 downto 0);
  signal ram      : ram_t;
  signal ram_q    : std_logic_vector(7 downto 0);
  signal rom_q    : std_logic_vector(7 downto 0);
  signal rom_addr : std_logic_vector(10 downto 0);
  type dat_t is array(0 to 1023) of std_logic_vector(7 downto 0);
  signal dat      : dat_t;
  signal dat_qa, dat_qb : std_logic_vector(7 downto 0);
  signal dat_idx  : std_logic_vector(9 downto 0);

  -- data-in source (selected at R1)
  type src_t is (SRC_FF, SRC_RAM, SRC_SD, SRC_ROM, SRC_DAT, SRC_IO, SRC_CACHE);

  -- SDRAM read cache: 4 ways x 2048 lines x 16 bits, indexed by A11-A1 (the CPU address:
  -- the DATBOX does not translate below A12), tagged with the physical page A19-A12
  -- (DATBOX output).  Lookup in the same R0/R1 as the DATBOX: a hit costs 2 clocks.
  -- Write-through, no allocate on write; disk DMA writes invalidate the set.
  constant CACHE_ON : boolean := USE_CACHE and USE_SDRAM;
  type ctag_t is array(0 to 3) of std_logic_vector(8 downto 0);
  type cdat_t is array(0 to 3) of std_logic_vector(7 downto 0);
  signal ct_q          : ctag_t;
  signal cd0_q, cd1_q  : cdat_t;
  signal cw_a          : std_logic_vector(10 downto 0);
  signal cw_tag        : std_logic_vector(8 downto 0);
  signal cw_d0, cw_d1  : std_logic_vector(7 downto 0);
  signal cw_wet, cw_we0, cw_we1, c_hitv, c_inval : std_logic_vector(3 downto 0);
  signal c_hit         : std_logic;
  signal c_hbyte       : std_logic_vector(7 downto 0);
  signal cache_q       : std_logic_vector(7 downto 0);
  signal c_victim, c_rr, c_pick : unsigned(1 downto 0) := "00";
  signal c_fill        : std_logic := '0';
  signal c_sweep       : std_logic := '1';
  signal c_swi         : unsigned(10 downto 0) := (others => '0');
  signal c_enable      : std_logic;
  signal src      : src_t := SRC_FF;
  signal io_q     : std_logic_vector(7 downto 0);

  -- IO
  signal acia_en, pia_en, sr4_en, sr4_irq : std_logic;
  signal sr4_q : std_logic_vector(7 downto 0);
  signal acia_q, pia_q : std_logic_vector(7 downto 0);
  signal acia_irq, pia_irqa, pia_irqb : std_logic;
  signal pa_in, pa_out, pb_out : std_logic_vector(7 downto 0);
  signal ca1, cb1, trap_pulse : std_logic := '0';
  signal tdiv     : integer range 0 to CLK_HZ := 0;
  signal tbits    : unsigned(3 downto 0) := "0000";
  signal trap_seen: std_logic := '0';

  function is_ram(p : std_logic_vector(19 downto 0)) return boolean is
  begin
    if USE_SDRAM then
      return unsigned(p(19 downto 15)) /= "11111";       -- $00000-$F7FFF (MON RAM range)
    else
      return to_integer(unsigned(p(19 downto 12))) < RAM_PAGES;
    end if;
  end function;
begin
  -- ===================================================================== CPU
  cpu : entity work.cpu09
    port map (clk => clk, rst => rst, vma => cpu_vma, lic => cpu_lic, ifetch => cpu_ifetch,
              ba => cpu_ba, bs => cpu_bs, addr => cpu_addr, rw => cpu_rw,
              data_out => cpu_dout, data_in => cpu_din,
              irq => cpu_irq, firq => cpu_firq, nmi => cpu_nmi,
              halt => '0', hold => hold, dbg_fetch => dbg_fetch, dbg_regs => dbg_regs);

  cpu_irq  <= acia_irq or pia_irqa or pia_irqb or ide_irq or sr4_irq or ext_irq;
  cpu_firq <= ext_firq;
  cpu_nmi  <= ext_nmi;
  r0 <= '1' when bst = B_R0 else '0';
  r1 <= '1' when bst = B_R1 else '0';

  -- ===================================================================== decode (R0)
  -- the 74HC193 counts up at the end of IACK (BS=1, BA=0 vector fetch)
  iack    <= cpu_bs and not cpu_ba;
  cnt_eff <= cnt + 1 when iack_prev = '1' and iack = '0' else cnt;
  sys     <= '0' when cnt_eff = "1111" else '1';
  a_hi    <= '1' when cpu_addr(15 downto 9) = "1111111" else '0';
  -- CPU_3: local IO $FE00-$FE0F, system state only
  lclio   <= '1' when sys = '1' and cpu_addr(15 downto 4) = x"FE0" and cpu_ba = '0' else '0';
  -- CPU_3: ROM forced for IACK, and for $FE00-$FFFF in system state (fuse: one more cycle)
  xfexx   <= '1' when iack = '1' or ((sys = '1' or fuse = '1') and a_hi = '1' and lclio = '0' and cpu_ba = '0') else '0';
  -- CPU_3: DATBOX $F400-$F7FF, system state and kernel map only
  datsel  <= '1' when sys = '1' and cpu_addr(15 downto 10) = "111101" and cpu_ba = '0' and umap = '0' else '0';
  -- CPU_3 IVMA: nothing on the bus above $FDFF, nor for local DATBOX access
  busacc  <= '1' when a_hi = '0' and datsel = '0' else '0';
  -- CPU_3: A4 forced low during IACK in the user map -> user vectors at $FFE0
  rom_a_cpu <= cpu_addr(10 downto 5) & (cpu_addr(4) and (not umap or not iack)) & cpu_addr(3 downto 0);
  -- DATBOX bus side: task 0 in the kernel map
  dat_idx <= (task & cpu_addr(15 downto 12)) when umap = '1' else ("000000" & cpu_addr(15 downto 12));

  -- ===================================================================== bus sequencer
  seq : process(clk)
  begin
    if rising_edge(clk) then
      sd_req <= '0';
      dma_ack <= '0';
      if dma_req = '1' then dma_pend <= '1'; end if;
      if rst = '1' then
        bst <= B_R0; hold <= '0'; dma_pend <= '0'; dsel <= '0';
        cnt <= "0000"; fuse <= '0'; iack_prev <= '0';
        umap <= '0'; task <= (others => '0'); stkcnt <= (others => '0');
        c_vma <= '0'; src <= SRC_FF; trap_pulse <= '0'; c_fill <= '0';
      elsif dma_go = '1' then
        -- ---------------- DMA byte (the CPU is held, as by the real card's bus grant)
        hold <= '1';
        dsel <= '1';
        bst  <= B_DMA;
        if USE_SDRAM then
          sd_req <= '1';
        end if;
      elsif bst = B_DMA then
        if not USE_SDRAM then
          bst <= B_DMA2;                       -- on-chip RAM: accessed at this edge
        elsif sd_ack = '1' then
          if dma_addr(0) = '0' then dma_rdata <= sd_rdata(7 downto 0); else dma_rdata <= sd_rdata(15 downto 8); end if;
          dma_ack <= '1'; dma_pend <= '0'; dsel <= '0';
          bst <= B_R0;
        end if;
      elsif bst = B_DMA2 then
        dma_rdata <= ram_q;
        dma_ack <= '1'; dma_pend <= '0'; dsel <= '0';
        bst <= B_R0;
      elsif bst = B_R0 then
        -- ---------------- R0
        bst  <= B_R1;
        hold <= '1';
        trap_pulse <= '0';
        cnt <= cnt_eff;
        iack_prev <= iack;
        if fuse = '1' and cpu_vma = '1' then
          fuse <= '0';                      -- the RTI opcode fetch used it
        end if;
        -- stack depth counter (74HC590): counts the writes of the interrupt stacking
        -- in user state; any other read clears it; frozen in system state
        if cnt_eff = "1111" and cpu_vma = '1' then
          if cpu_rw = '0' then
            stkcnt <= stkcnt + 1;
          elsif iack = '0' then
            stkcnt <= (others => '0');
          end if;
        end if;
        c_vma   <= cpu_vma;
        c_rw    <= cpu_rw;
        c_addr  <= cpu_addr;
        c_lclio <= lclio;
        c_xfexx <= xfexx;
        c_dat   <= datsel;
        c_bus   <= busacc;
        c_user  <= not sys;
        c_rom_a <= rom_a_cpu;
      elsif bst = B_WT then
        -- ---------------- waiting for the SDRAM
        if sd_rnext = '1' then                 -- the data is in sd_rdata after this edge
          bst  <= B_R0;
          hold <= '0';
          if c_fill = '1' then c_rr <= c_rr + 1; end if;   -- the line was written this clock
          c_fill <= '0';
        end if;
      elsif bst = B_SB then
        -- ---------------- the SDRAM is still busy (posted write or refresh)
        if sd_free = '1' then
          sd_req <= '1';
          if sw_we = '0' then
            bst <= B_WT;
          else
            bst <= B_R0; hold <= '0';          -- write: posted
          end if;
        end if;
      else
        -- ---------------- R1
        bst  <= B_R0;
        hold <= '0';
        src <= SRC_FF;
        if c_vma = '1' then
          if c_xfexx = '1' then
            src <= SRC_ROM;
          elsif c_lclio = '1' then
            src <= SRC_IO;
            if c_rw = '0' then
              case c_addr(3 downto 0) is
              when "0001" =>                   -- $FE01 count down / fuse
                cnt <= cnt - 1;
                if cnt = "0000" then fuse <= '1'; end if;
              when "0010" => umap <= cpu_dout(7);          -- $FE02
              when "0011" => task <= cpu_dout(5 downto 0); -- $FE03
              when others => null;
              end case;
            end if;
          elsif c_dat = '1' then
            src <= SRC_DAT;
          elsif c_bus = '1' then
            if is_ram(phys) and USE_SDRAM and c_rw = '1' and c_hit = '1' then
              src     <= SRC_CACHE;            -- cache hit: done in 2 clocks
              cache_q <= c_hbyte;
            elsif is_ram(phys) and USE_SDRAM then
              -- the request is latched here: a posted write lets the CPU run on
              sw_addr <= "000" & phys(19 downto 1);
              if phys(0) = '0' then sw_mask <= "10"; else sw_mask <= "01"; end if;
              sw_data <= cpu_dout & cpu_dout;
              sw_we   <= not c_rw;
              sd_byte <= phys(0);
              if c_rw = '1' then
                src <= SRC_SD;
                if c_enable = '1' then
                  c_fill   <= '1';             -- read miss: fill when the data arrives
                  c_victim <= c_pick;
                end if;
              end if;
              if sd_free = '0' then
                bst  <= B_SB;                  -- wait for the previous access
                hold <= '1';
              else
                sd_req <= '1';
                if c_rw = '1' then
                  bst  <= B_WT;
                  hold <= '1';
                end if;                        -- write: posted, the CPU continues
              end if;
            elsif is_ram(phys) then
              src <= SRC_RAM;
            elsif phys(19 downto 12) = x"FC" or phys(19 downto 12) = x"FD" then
              src <= SRC_IO;                   -- white hole 00 / black hole 3F
              if phys(12) = '1' and c_user = '1' then
                trap_pulse <= '1';             -- MON_3 BHIRQ: user access to the black hole
              end if;
            elsif phys(19 downto 11) = "111111111" then
              src <= SRC_ROM;                  -- $FF800-$FFFFF
            elsif phys(19 downto 3) = x"FF00" & '0' then
              src <= SRC_IO;                   -- ACIA $FF000-$FF003, PIA $FF004-$FF007
            elsif phys(19 downto 5) = x"FF1" & "000" then
              src <= SRC_IO;                   -- IDE card $FF100-$FF11F
            elsif phys(19 downto 4) = x"FF01" then
              src <= SRC_IO;                   -- CPU09SR4 $FF010-$FF01F
            end if;
          end if;
        end if;
      end if;
    end if;
  end process;

  phys <= dat_qb & c_addr(11 downto 0);

  -- IO read data, captured at R1
  io_mux : process(clk)
  begin
    if rising_edge(clk) then
      if r1 = '1' then
        if c_lclio = '1' then
          if c_addr(3 downto 0) = "0000" then
            io_q <= std_logic_vector(stkcnt);           -- $FE00 stack depth
          else
            io_q <= x"FF";
          end if;
        elsif phys(19 downto 12) = x"FC" then
          io_q <= x"00";
        elsif phys(19 downto 12) = x"FD" then
          io_q <= x"3F";
        elsif phys(8) = '1' then
          io_q <= ide_q;
        elsif phys(4) = '1' then
          io_q <= sr4_q;
        elsif phys(2) = '0' then
          io_q <= acia_q;
        else
          io_q <= pia_q;
        end if;
      end if;
    end if;
  end process;

  acia_en <= '1' when r1 = '1' and c_vma = '1' and c_bus = '1' and phys(19 downto 2) = x"FF00" & "00" else '0';
  ide_en  <= '1' when r1 = '1' and c_vma = '1' and c_bus = '1' and phys(19 downto 5) = x"FF1" & "000" else '0';
  sr4_en  <= '1' when r1 = '1' and c_vma = '1' and c_bus = '1' and phys(19 downto 4) = x"FF01" else '0';
  pia_en  <= '1' when r1 = '1' and c_vma = '1' and c_bus = '1' and phys(19 downto 2) = x"FF00" & "01" else '0';

  sd_q <= sd_rdata(7 downto 0) when sd_byte = '0' else sd_rdata(15 downto 8);

  with src select cpu_din <=
    ram_q  when SRC_RAM,
    sd_q   when SRC_SD,
    rom_q  when SRC_ROM,
    dat_qa when SRC_DAT,
    io_q   when SRC_IO,
    cache_q when SRC_CACHE,
    x"FF"  when others;

  -- ===================================================================== memories
  -- DATBOX (CY7C130 dual port): port A = CPU side, port B = translation; both at R0
  datbox : process(clk)
  begin
    if rising_edge(clk) then
      if r0 = '1' then
        if datsel = '1' and cpu_vma = '1' and cpu_rw = '0' then
          dat(to_integer(unsigned(cpu_addr(9 downto 0)))) <= cpu_dout;
        end if;
        dat_qa <= dat(to_integer(unsigned(cpu_addr(9 downto 0))));
        dat_qb <= dat(to_integer(unsigned(dat_idx)));
      end if;
    end if;
  end process;

  -- RAM, physical $00000 up, at R1
  ram_p : process(clk)
    variable a : integer range 0 to RAM_PAGES*4096-1;
  begin
    if rising_edge(clk) then
      if not USE_SDRAM and (r1 = '1' or bst = B_DMA) then
        a := to_integer(unsigned(ram_addr)) mod (RAM_PAGES*4096);
        if bst = B_DMA then
          if dma_we = '1' then ram(a) <= dma_wdata; end if;
        elsif c_vma = '1' and c_bus = '1' and c_rw = '0' and is_ram(phys) then
          ram(a) <= cpu_dout;
        end if;
        ram_q <= ram(a);
      end if;
    end if;
  end process;

  -- UniBUG ROM (2K), at R1: XFEXX window or physical $FF800
  rom_addr <= c_rom_a when c_xfexx = '1' else phys(10 downto 0);
  rom_p : process(clk)
  begin
    if rising_edge(clk) then
      if r1 = '1' then
        rom_q <= ROM_INIT(to_integer(unsigned(rom_addr)));
      end if;
    end if;
  end process;

  -- ===================================================================== SDRAM cache
  g_cache : if CACHE_ON generate
    ways : for i in 0 to 3 generate
      w : entity work.cache_way
        port map (clk => clk, re => r0, ra => cpu_addr(11 downto 1), wa => cw_a,
                  we_tag => cw_wet(i), wtag => cw_tag, we0 => cw_we0(i), we1 => cw_we1(i),
                  wd0 => cw_d0, wd1 => cw_d1, q_tag => ct_q(i), q0 => cd0_q(i), q1 => cd1_q(i));
      c_hitv(i)  <= '1' when c_enable = '1' and ct_q(i)(8) = '1' and ct_q(i)(7 downto 0) = dat_qb else '0';
      c_inval(i) <= not ct_q(i)(8);
    end generate;
    c_hit <= c_hitv(0) or c_hitv(1) or c_hitv(2) or c_hitv(3);
    process(c_hitv, cd0_q, cd1_q, c_addr)
      variable b : std_logic_vector(7 downto 0);
    begin
      b := x"FF";
      for i in 0 to 3 loop
        if c_hitv(i) = '1' then
          if c_addr(0) = '0' then b := cd0_q(i); else b := cd1_q(i); end if;
        end if;
      end loop;
      c_hbyte <= b;
    end process;
    -- victim: an invalid way if there is one, else round robin
    c_pick <= "00" when c_inval(0) = '1' else "01" when c_inval(1) = '1' else
              "10" when c_inval(2) = '1' else "11" when c_inval(3) = '1' else c_rr;

    -- tags are cleared after every reset (the SDRAM is not refreshed during a long reset)
    sweep : process(clk)
    begin
      if rising_edge(clk) then
        if rst = '1' then
          c_sweep <= '1'; c_swi <= (others => '0');
        elsif c_sweep = '1' then
          c_swi <= c_swi + 1;
          if c_swi = 2047 then c_sweep <= '0'; end if;
        end if;
      end if;
    end process;
    c_enable <= not c_sweep;

    -- the write port: sweep, DMA invalidate, fill, write-through update (exclusive)
    process(c_sweep, c_swi, bst, dma_go, dma_we, dma_addr, sd_rnext, c_fill, c_victim,
            c_addr, dat_qb, sd_rdq, r1, c_vma, c_bus, c_rw, phys, c_hitv, cpu_dout)
    begin
      cw_a <= c_addr(11 downto 1); cw_tag <= '1' & dat_qb;
      cw_d0 <= cpu_dout; cw_d1 <= cpu_dout;
      cw_wet <= "0000"; cw_we0 <= "0000"; cw_we1 <= "0000";
      if c_sweep = '1' then
        cw_a <= std_logic_vector(c_swi); cw_tag <= (others => '0'); cw_wet <= "1111";
      elsif dma_go = '1' then
        if dma_we = '1' then                   -- disk -> memory: drop the line in all ways
          cw_a <= dma_addr(11 downto 1); cw_tag <= (others => '0'); cw_wet <= "1111";
        end if;
      elsif bst = B_WT and sd_rnext = '1' and c_fill = '1' then
        cw_d0 <= sd_rdq(7 downto 0); cw_d1 <= sd_rdq(15 downto 8);   -- the pins, captured with rdata
        for i in 0 to 3 loop
          if c_victim = to_unsigned(i, 2) then
            cw_wet(i) <= '1'; cw_we0(i) <= '1'; cw_we1(i) <= '1';
          end if;
        end loop;
      elsif r1 = '1' and c_vma = '1' and c_bus = '1' and c_rw = '0' and is_ram(phys) then
        for i in 0 to 3 loop                   -- write hit: update the byte (write-through)
          if c_hitv(i) = '1' then
            if c_addr(0) = '0' then cw_we0(i) <= '1'; else cw_we1(i) <= '1'; end if;
          end if;
        end loop;
      end if;
    end process;
  end generate;
  g_nocache : if not CACHE_ON generate
    c_hit <= '0'; c_hbyte <= x"FF"; c_pick <= "00"; c_enable <= '0';
  end generate;

  -- ===================================================================== SDRAM
  -- word address: bank 0, row = phys(19:9), column = phys(8:1); byte lane = phys(0)
  sd_free  <= not (sd_busy or sd_req);
  dma_go   <= '1' when bst = B_R0 and dma_pend = '1' and sd_free = '1' else '0';
  ram_addr <= dma_addr when dsel = '1' or dma_go = '1' else phys;
  ram_wd   <= dma_wdata when dsel = '1' or dma_go = '1' else cpu_dout;
  -- DMA requests come straight from the IDE card (it waits for ack); CPU requests are
  -- latched at R1 (sw_*), because the CPU runs on during a posted write
  sd_waddr <= "000" & dma_addr(19 downto 1) when dsel = '1' or dma_go = '1' else sw_addr;
  sd_wmask <= sw_mask when dsel = '0' and dma_go = '0' else
              "10" when dma_addr(0) = '0' else "01";
  sd_wr    <= dma_we when dsel = '1' or dma_go = '1' else sw_we;
  sd_wd    <= dma_wdata & dma_wdata when dsel = '1' or dma_go = '1' else sw_data;
  gen_sd : if USE_SDRAM generate
    sdc : entity work.sdram_ctrl
      generic map (CLK_HZ => CLK_HZ, REFRESH_CLKS => (CLK_HZ / 1000000) * 15 - 10,
                   INIT_CLKS => (CLK_HZ / 1000000) * 210)
      port map (clk => clk, rst => rst, req => sd_req, we => sd_wr, addr => sd_waddr,
                wdata => sd_wd, wmask => sd_wmask, rdata => sd_rdata, ack => sd_ack, ready => sd_ready,
                busy => sd_busy, rnext => sd_rnext, rdq => sd_rdq,
                sd_addr => sd_addr, sd_ba => sd_ba, sd_cs_n => sd_cs_n, sd_ras_n => sd_ras_n,
                sd_cas_n => sd_cas_n, sd_we_n => sd_we_n, sd_cke => sd_cke, sd_dqm => sd_dqm,
                sd_dq => sd_dq);
  end generate;
  gen_nosd : if not USE_SDRAM generate
    sd_addr <= (others => '0'); sd_ba <= "00"; sd_cs_n <= '1'; sd_ras_n <= '1';
    sd_cas_n <= '1'; sd_we_n <= '1'; sd_cke <= '0'; sd_dqm <= "11";
    sd_busy <= '0'; sd_rnext <= '0'; sd_rdq <= (others => '0'); sd_ack <= '0'; sd_rdata <= (others => '0');
  end generate;

  -- ===================================================================== IDE (CPU09IDE)
  ide : entity work.ide_card
    port map (clk => clk, rst => rst, en => ide_en, rw => c_rw, rs => phys(4 downto 0),
              din => cpu_dout, dout => ide_q, irq => ide_irq, active => ide_led,
              dma_req => dma_req, dma_we => dma_we, dma_addr => dma_addr,
              dma_wdata => dma_wdata, dma_rdata => dma_rdata, dma_ack => dma_ack,
              blk_req => blk_req, blk_wr => blk_wr, blk_lba => blk_lba, blk_done => blk_done,
              blk_err => blk_err, buf_a => buf_a, buf_wd => buf_wd, buf_we => buf_we,
              buf_rd => buf_rd);

  -- ===================================================================== IO
  acia : entity work.acia6850
    generic map (CLK_HZ => CLK_HZ, BAUD => BAUD)
    port map (clk => clk, rst => rst, en => acia_en, rw => c_rw, rs => c_addr(0),
              din => cpu_dout, dout => acia_q, irq => acia_irq,
              txd => uart_txd, rxd => uart_rxd);

  serial4 : entity work.sr4
    generic map (CLK_HZ => CLK_HZ)
    port map (clk => clk, rst => rst, en => sr4_en, rw => c_rw, rs => phys(3 downto 0),
              din => cpu_dout, dout => sr4_q, irq => sr4_irq, txd => ser_txd, rxd => ser_rxd);

  pia : entity work.pia6821
    port map (clk => clk, rst => rst, en => pia_en, rw => c_rw, rs => c_addr(1 downto 0),
              din => cpu_dout, dout => pia_q, irqa => pia_irqa, irqb => pia_irqb,
              pa_in => pa_in, pa_out => pa_out, pb_in => x"FF", pb_out => pb_out,
              ca1 => ca1, cb1 => cb1);

  -- timer: PA0 = 0 enables; PA4..PA7 = 8x, 4x, 2x, 1x TIMER_HZ square waves; CA1 = PA7
  timer : process(clk)
  begin
    if rising_edge(clk) then
      if pa_out(0) = '1' then
        tdiv <= 0;
        tbits <= "0000";
      elsif tdiv = CLK_HZ / (TIMER_HZ * 16) - 1 then
        tdiv <= 0;
        tbits <= tbits + 1;
      else
        tdiv <= tdiv + 1;
      end if;
    end if;
  end process;
  pa_in <= std_logic_vector(tbits) & "1111";
  ca1   <= tbits(3);
  cb1   <= not trap_pulse;                -- falling edge = memory trap

  lights <= pb_out;

  -- ===================================================================== status
  status : process(clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        trap_seen <= '0'; ill_seen <= '0'; mtrap_seen <= '0';
      else
        if trap_pulse = '1' or dbg_regs(6) = '1' then trap_seen <= '1'; end if;
        if trap_pulse = '1' then mtrap_seen <= '1'; end if;
        if dbg_regs(6) = '1' and ill_seen = '0' then
          ill_seen <= '1'; st_illpc <= pc_q;
        end if;
      end if;
      if r1 = '1' and c_vma = '1' then
        if dbg_fetch = '1' then pc_q <= c_addr; end if;
        st_addr <= c_addr;
        if c_bus = '1' then
          st_phys <= phys;
        end if;
      end if;
    end if;
  end process;
  st_count <= std_logic_vector(cnt);
  st_pc    <= pc_q;
  st_ill   <= ill_seen;
  st_mtrap <= mtrap_seen;
  st_umap  <= umap;
  st_task  <= task;
  st_trap  <= trap_seen;
  -- synthesis translate_off
  -- simulation only: bus statistics, printed every 100 ms of simulated time
  stats : process(clk)
    variable clocks, cyc, rhit, rmiss, wr, wt_r, wt_w, dmac, other : natural := 0;
    variable wtrd : boolean := false;
    type rows_t is array(0 to 3) of integer;
    variable orow : rows_t := (others => -1);       -- open row per bank, bank = phys(10:9)
    variable orow1 : integer := -1;                 -- single bank, row = phys(19:9)
    variable rh4, rh1, sdacc : natural := 0;
    variable b, r : integer;
  begin
    if rising_edge(clk) then
      clocks := clocks + 1;
      if bst = B_R1 then
        cyc := cyc + 1;
        if c_vma = '1' and c_bus = '1' and c_xfexx = '0' and c_lclio = '0' and c_dat = '0' and is_ram(phys) then
          if c_rw = '0' then wr := wr + 1; wtrd := false;
          elsif c_hit = '1' then rhit := rhit + 1;
          else rmiss := rmiss + 1; wtrd := true; end if;
          if c_rw = '0' or c_hit = '0' then       -- an SDRAM access: would the row be open?
            sdacc := sdacc + 1;
            b := to_integer(unsigned(phys(10 downto 9))); r := to_integer(unsigned(phys(19 downto 11)));
            if orow(b) = r then rh4 := rh4 + 1; end if;
            orow(b) := r;
            r := to_integer(unsigned(phys(19 downto 9)));
            if orow1 = r then rh1 := rh1 + 1; end if;
            orow1 := r;
          end if;
        end if;
      elsif bst = B_WT then
        if wtrd then wt_r := wt_r + 1; else wt_w := wt_w + 1; end if;
      elsif bst = B_SB then
        wt_w := wt_w + 1;                       -- waiting for a posted write (or refresh)
      elsif bst = B_DMA or bst = B_DMA2 then
        dmac := dmac + 1;
      end if;
      if clocks mod 370 = 0 then orow := (others => -1); orow1 := -1; end if;   -- refresh closes all rows
      if clocks mod (CLK_HZ / 10) = 0 then
        report "STATS clk=" & integer'image(clocks) & " cyc=" & integer'image(cyc) &
               " rhit=" & integer'image(rhit) & " rmiss=" & integer'image(rmiss) &
               " wr=" & integer'image(wr) & " wt_rd=" & integer'image(wt_r) &
               " wt_wr=" & integer'image(wt_w) & " dma=" & integer'image(dmac) &
               " sdacc=" & integer'image(sdacc) & " rowhit4=" & integer'image(rh4) & " rowhit1=" & integer'image(rh1);
      end if;
    end if;
  end process;
  -- synthesis translate_on

end rtl;
