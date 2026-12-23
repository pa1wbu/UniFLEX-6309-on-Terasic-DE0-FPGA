-- SPDX-License-Identifier: BSD-2-Clause
-- Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
-- sdram_model.vhd : behavioural model of a 4M x 16 SDR SDRAM (A3V64S40-like) for
-- simulation, with protocol and timing checks.  Only the rows used by the DE0 UniFLEX
-- system (bank 0, rows 0..2047 = 1 MB) are stored; other rows are an error.
-- Checks: 100 us before the first command, precharge-all + refreshes + MRS (CL2,
-- BL1) before use, ACT only to an idle bank, READ/WRITE only to an active bank,
-- tRCD, tRP, tRC, tRFC, refresh interval (15.6 us), REF only with all banks idle.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity sdram_model is
  generic (
    tAC  : time := 5.4 ns;    -- clock to data out (CL2)
    tOH  : time := 2.7 ns;    -- data out hold after the next clock
    tRCD : time := 18 ns;
    tRP  : time := 18 ns;
    tRC  : time := 60 ns;
    tRFC : time := 60 ns;
    tREFI: time := 15.6 us
  );
  port (
    clk  : in    std_logic;
    cke  : in    std_logic;
    cs_n, ras_n, cas_n, we_n : in std_logic;
    ba   : in    std_logic_vector(1 downto 0);
    a    : in    std_logic_vector(12 downto 0);
    dqm  : in    std_logic_vector(1 downto 0);
    dq   : inout std_logic_vector(15 downto 0)
  );
end sdram_model;

architecture behav of sdram_model is
  type mem_t is array(0 to 2048*256-1) of integer range 0 to 65535;
  signal dq_drv : std_logic_vector(15 downto 0) := (others => 'Z');
  signal errors : integer := 0;
begin
  dq <= dq_drv;

  process
    type t_arr is array(0 to 3) of time;
    type i_arr is array(0 to 3) of integer;
    variable mem      : mem_t := (others => 0);
    variable active   : std_logic_vector(3 downto 0) := "0000";
    variable row      : integer;
    variable rows     : i_arr := (others => 0);
    variable t_act    : t_arr := (others => -1 sec);
    variable t_pre    : t_arr := (others => -1 sec);
    variable t_ref    : time := 0 ns;
    variable t_refdone: time := 0 ns;
    variable inited   : boolean := false;
    variable nref     : integer := 0;
    variable cl, bl   : integer := 0;
    variable cmd      : std_logic_vector(3 downto 0);
    variable b        : integer;
    variable idx      : integer;
    variable v        : unsigned(15 downto 0);
    variable rd_pipe  : integer := -1;     -- word index to output, -1 = none
    variable rd_pipe2 : integer := -1;
    procedure err(msg : string) is
    begin
      report "SDRAM MODEL ERROR at " & time'image(now) & ": " & msg severity error;
    end procedure;
  begin
    wait until rising_edge(clk);
    -- read data pipeline (CL 2): data of a READ at edge n appears tAC after edge n+2
    if rd_pipe2 >= 0 then
      v := to_unsigned(mem(rd_pipe2), 16);
      dq_drv <= (others => 'X'), std_logic_vector(v) after tAC;
    else
      dq_drv <= (others => 'Z') after tOH;
    end if;
    rd_pipe2 := rd_pipe;
    rd_pipe := -1;

    if cke = '1' and cs_n = '0' then
      cmd := cs_n & ras_n & cas_n & we_n;
      b := to_integer(unsigned(ba));
      if cmd(2 downto 0) /= "111" then            -- NOP is always allowed
        if now < 100 us then
          err("command within 100 us of power-up");
        end if;
        if now - t_refdone < 0 ns then
          err("command during tRFC");
        end if;
      end if;
      case cmd(2 downto 0) is
      when "011" =>                                   -- ACTIVE
        if active(b) = '1' then err("ACT to an active bank"); end if;
        if now - t_pre(b) < tRP then err("tRP violated"); end if;
        if now - t_act(b) < tRC then err("tRC violated"); end if;
        if not inited then err("ACT before initialisation"); end if;
        active(b) := '1'; t_act(b) := now;
        rows(b) := to_integer(unsigned(a(11 downto 0)));
      when "101" | "100" =>                           -- READ / WRITE
        if active(b) = '0' then err("READ/WRITE to an idle bank"); end if;
        if now - t_act(b) < tRCD then err("tRCD violated"); end if;
        if b /= 0 or rows(b) >= 2048 then
          err("access outside the modelled 1 MB (bank " & integer'image(b) & " row " & integer'image(rows(b)) & ")");
        else
          idx := rows(b) * 256 + to_integer(unsigned(a(7 downto 0)));
          if cmd(0) = '1' then                        -- READ
            rd_pipe := idx;
          else                                        -- WRITE (DQM masks bytes)
            v := to_unsigned(mem(idx), 16);
            if dqm(0) = '0' then v(7 downto 0)  := unsigned(dq(7 downto 0));  end if;
            if dqm(1) = '0' then v(15 downto 8) := unsigned(dq(15 downto 8)); end if;
            if is_x(dq) and dqm /= "11" then err("WRITE with undefined data"); end if;
            mem(idx) := to_integer(v);
          end if;
        end if;
        if a(10) = '1' then                           -- auto precharge
          active(b) := '0';
          if cmd(0) = '1' then t_pre(b) := now + 0 ns;    -- BL1: precharge starts next clock
          else t_pre(b) := now + 15 ns; end if;           -- write recovery
        else
          err("access without auto precharge (controller always uses it)");
        end if;
      when "010" =>                                   -- PRECHARGE
        if a(10) = '1' then active := "0000"; for i in 0 to 3 loop t_pre(i) := now; end loop;
        else active(b) := '0'; t_pre(b) := now; end if;
      when "001" =>                                   -- AUTO REFRESH
        if active /= "0000" then err("REFRESH with an active bank"); end if;
        if inited and now - t_ref > tREFI then
          err("refresh interval " & time'image(now - t_ref) & " > 15.6 us");
        end if;
        t_ref := now; t_refdone := now + tRFC; nref := nref + 1;
      when "000" =>                                   -- MODE REGISTER SET
        cl := to_integer(unsigned(a(6 downto 4)));
        bl := to_integer(unsigned(a(2 downto 0)));
        if cl /= 2 or bl /= 0 then err("mode register: CL/BL not 2/1"); end if;
        if nref < 2 then err("MRS before 2 refreshes"); end if;
        inited := true;
        t_ref := now;
        report "SDRAM MODEL: initialised (CL2, BL1) at " & time'image(now) severity note;
      when others =>
        null;
      end case;
    end if;
  end process;
end behav;
