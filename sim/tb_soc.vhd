-- SPDX-License-Identifier: BSD-2-Clause
-- Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
-- tb_soc: system testbench for uf_soc.  Decodes the console output and prints it
-- line by line ("CON| ..."); after the n-th prompt ('%') it types the next command
-- from 'commands' (commands separated by '/'; '^' sends a carriage return).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb_soc is
  generic (
    BAUD     : integer := 781250;          -- fast UART for simulation (25 MHz / 32)
    commands : string  := "";              -- e.g. "K/E 0100"
    run_ms   : integer := 200;
    sdram    : boolean := false;
    cache    : boolean := true;            -- SDRAM read cache (with sdram only)
    ram_pages: integer := 8;               -- on-chip RAM size when sdram = false (248 = 992K)
    timer_hz : integer := 20000;
    sample_us   : integer := 0;
    sample_from : integer := 0;
    sdcard   : boolean := false;           -- true: sd_spi + SD card model instead of disk_model
    sdsc     : boolean := false;           -- SD card model is byte addressed (SDSC)
    utrace   : integer := 0                -- print up to this many user-state opcode fetches
  );
end tb_soc;

architecture sim of tb_soc is
  constant CLK_HZ : integer := 25000000;
  constant TBIT   : time := 1 sec / BAUD;
  signal clk  : std_logic := '0';
  signal rst  : std_logic := '1';
  signal txd, rxd : std_logic := '1';
  signal lights : std_logic_vector(7 downto 0);
  signal st_addr, st_pc, st_illpc : std_logic_vector(15 downto 0);
  signal st_ill, st_mtrap : std_logic;
  signal st_phys : std_logic_vector(19 downto 0);
  signal st_count: std_logic_vector(3 downto 0);
  signal st_umap, st_trap : std_logic;
  signal st_task : std_logic_vector(5 downto 0);
  signal prompts : integer := 0;
  signal sd_addr : std_logic_vector(12 downto 0);
  signal sd_ba, sd_dqm : std_logic_vector(1 downto 0);
  signal sd_cs_n, sd_ras_n, sd_cas_n, sd_we_n, sd_cke, sd_clk : std_logic;
  signal sd_dq : std_logic_vector(15 downto 0);
  signal blk_req, blk_wr, blk_done, buf_we, ide_led : std_logic;
  signal blk_lba : std_logic_vector(27 downto 0);
  signal buf_a : std_logic_vector(8 downto 0);
  signal buf_wd, buf_rd : std_logic_vector(7 downto 0);
  signal done : boolean := false;
  signal blk_err : std_logic := '0';
  signal mc_clk, mc_cs, mc_mosi, mc_miso : std_logic;
begin
  dut : entity work.uf_soc
    generic map (CLK_HZ => CLK_HZ, BAUD => BAUD, USE_SDRAM => sdram, RAM_PAGES => ram_pages, TIMER_HZ => timer_hz,
                 USE_CACHE => cache)
    port map (clk => clk, rst => rst, uart_txd => txd, uart_rxd => rxd, lights => lights,
              st_addr => st_addr, st_pc => st_pc, st_ill => st_ill, st_illpc => st_illpc,
              st_mtrap => st_mtrap, st_phys => st_phys, st_count => st_count,
              st_umap => st_umap, st_task => st_task, st_trap => st_trap,
              sd_addr => sd_addr, sd_ba => sd_ba, sd_cs_n => sd_cs_n, sd_ras_n => sd_ras_n,
              sd_cas_n => sd_cas_n, sd_we_n => sd_we_n, sd_cke => sd_cke, sd_dqm => sd_dqm,
              sd_dq => sd_dq,
              blk_req => blk_req, blk_wr => blk_wr, blk_lba => blk_lba, blk_done => blk_done, blk_err => blk_err,
              buf_a => buf_a, buf_wd => buf_wd, buf_we => buf_we, buf_rd => buf_rd, ide_led => ide_led);

  g_disk : if not sdcard generate
    disk : entity work.disk_model
      port map (clk => clk, blk_req => blk_req, blk_wr => blk_wr, blk_lba => blk_lba,
                blk_done => blk_done, buf_a => buf_a, buf_wd => buf_wd, buf_we => buf_we, buf_rd => buf_rd);
  end generate;
  g_sd : if sdcard generate
    sdc : entity work.sd_spi
      port map (clk => clk, rst => rst, blk_req => blk_req, blk_wr => blk_wr, blk_lba => blk_lba,
                blk_done => blk_done, blk_err => blk_err, buf_a => buf_a, buf_wd => buf_wd,
                buf_we => buf_we, buf_rd => buf_rd, sd_clk => mc_clk, sd_cs_n => mc_cs,
                sd_mosi => mc_mosi, sd_miso => mc_miso, ready => open, sdhc => open, busy => open);
    card : entity work.sd_model
      generic map (sdhc => not sdsc)
      port map (sck => mc_clk, cs_n => mc_cs, mosi => mc_mosi, miso => mc_miso);
  end generate;

  -- SDRAM chip, clocked with the inverted system clock (as DRAM_CLK on the DE0),
  -- plus 1.5 ns of board delay each way
  sd_clk <= not clk after 1.5 ns;
  sdm : entity work.sdram_model
    port map (clk => sd_clk, cke => sd_cke, cs_n => sd_cs_n, ras_n => sd_ras_n,
              cas_n => sd_cas_n, we_n => sd_we_n, ba => sd_ba, a => sd_addr,
              dqm => sd_dqm, dq => sd_dq);

  clk <= not clk after 20 ns when not done else '0';
  rst <= '0' after 200 ns;

  -- console receiver: print characters, one line per CR/LF
  rx : process
    variable l   : line;
    variable c   : std_logic_vector(7 downto 0);
    variable ch  : character;
  begin
    write(l, string'("CON| "));
    loop
      wait until txd = '0' for 5 ms;            -- flush a partial line (prompt) after a pause
      if txd /= '0' then
        if l'length > 5 then
          write(l, string'(" <~   [") & integer'image(now / 1 ms) & string'(" ms]"));
          writeline(output, l);
          write(l, string'("CON| "));
        end if;
        wait until txd = '0';
      end if;
      wait for TBIT / 2;
      for i in 0 to 7 loop
        wait for TBIT;
        c(i) := txd;
      end loop;
      wait for TBIT;
      ch := character'val(to_integer(unsigned(c)));
      if ch = CR or ch = LF then
        if l'length > 5 then
          write(l, string'("   [") & integer'image(now / 1 ms) & string'(" ms]"));
          writeline(output, l);
          write(l, string'("CON| "));
        end if;
      elsif ch >= ' ' and ch <= '~' then
        if ch = '%' and l'length = 5 then   -- a prompt starts a line
          prompts <= prompts + 1;
        end if;
        if ch = '+' and l'length = 6 and l(6) = '+' then   -- UniFLEX shell prompt "++"
          prompts <= prompts + 1;
        end if;
        write(l, ch);
      else
        write(l, string'("<") & integer'image(character'pos(ch)) & string'(">"));
      end if;
    end loop;
  end process;

  -- type commands after each prompt
  tx : process
    variable k : integer := commands'low;
    procedure sendc(ch : character) is
      variable v : std_logic_vector(7 downto 0);
    begin
      v := std_logic_vector(to_unsigned(character'pos(ch), 8));
      rxd <= '0'; wait for TBIT;
      for i in 0 to 7 loop rxd <= v(i); wait for TBIT; end loop;
      rxd <= '1'; wait for TBIT * 40 + 1 ms;   -- human-like gap: UniBUG and the UniFLEX tty driver echo each character
    end procedure;
    variable seen : integer := 0;
  begin
    loop
      wait until prompts > seen;
      seen := prompts;
      wait for 50 us;
      exit when k > commands'high;
      while k <= commands'high and commands(k) /= '/' loop
        if commands(k) = '^' then sendc(CR); else sendc(commands(k)); end if;
        k := k + 1;
      end loop;
      k := k + 1;
    end loop;
    wait;
  end process;

  -- optional user-state instruction trace: each new opcode fetch address in user state
  ut : process
    variable l : line;
    variable n : integer := 0;
    variable lastpc : std_logic_vector(15 downto 0) := x"0000";
    variable lastu : boolean := false;
  begin
    if utrace = 0 then wait; end if;
    loop
      wait on st_pc, st_count, st_mtrap;
      if st_count = "1111" and (st_pc /= lastpc or not lastu) then
        write(l, string'("U t") & integer'image(to_integer(unsigned(st_task))) & string'(" ") &
                 integer'image(to_integer(unsigned(st_pc))) & string'(" ") & integer'image(now / 1 us));
        writeline(output, l);
        n := n + 1;
      elsif st_count /= "1111" and lastu then
        write(l, string'("K enter at ") & integer'image(now / 1 us) & string'(" addr ") &
                 integer'image(to_integer(unsigned(st_addr))));
        writeline(output, l);
      end if;
      if st_mtrap'event and st_mtrap = '1' then
        write(l, string'("MTRAP pc ") & integer'image(to_integer(unsigned(st_pc))) & string'(" addr ") &
                 integer'image(to_integer(unsigned(st_addr))) & string'(" t ") & integer'image(now / 1 us));
        writeline(output, l);
      end if;
      lastpc := st_pc; lastu := st_count = "1111";
      exit when n >= utrace;
    end loop;
    wait;
  end process;

  -- optional address sampler (sample_us > 0): prints the CPU address periodically
  sampler : process
    variable l : line;
  begin
    if sample_us = 0 then wait; end if;
    wait for sample_from * 1 ms;
    loop
      wait for sample_us * 1 us;
      write(l, string'("PC ") & integer'image(to_integer(unsigned(st_pc))) &
               string'(" phys ") & integer'image(to_integer(unsigned(st_phys))) &
               string'(" cnt ") & integer'image(to_integer(unsigned(st_count))) &
               string'(" ill ") & std_logic'image(st_ill) & string'("@") &
               integer'image(to_integer(unsigned(st_illpc))) & string'(" mtrap ") & std_logic'image(st_mtrap) &
               string'(" t ") & integer'image(now / 1 ms) & string'("ms"));
      writeline(output, l);
    end loop;
  end process;

  stop : process
    variable l : line;
  begin
    wait for run_ms * 1 ms;
    write(l, string'("END state=") & integer'image(to_integer(unsigned(st_count))) &
             string'(" umap=") & std_logic'image(st_umap) &
             string'(" lights=") & integer'image(to_integer(unsigned(lights))) &
             string'(" trap=") & std_logic'image(st_trap) &
             string'(" last addr=") & integer'image(to_integer(unsigned(st_addr))));
    writeline(output, l);
    done <= true;
    wait;
  end process;
end sim;
