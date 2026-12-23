-- SPDX-License-Identifier: BSD-2-Clause
-- Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
-- tb_lockstep: runs a program on cpu09h and prints one register-state line per
-- completed instruction, in the same format as tools/reftrace (VCC HD6309 reference):
--   PC A B E F X Y U S V DP CC MD     (hex)
-- PC is the address of the next opcode fetch; the registers are sampled one clock
-- after that fetch, because cpu09 writes an instruction's result during the next
-- fetch cycle.
-- Memory: 64 KB, asynchronous read, write on the falling clock edge.
-- A write to $FF00 is console output (printed to stdout prefixed with "CON ").
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb_lockstep is
  generic (
    hexfile  : string  := "prog.hex";   -- one "AAAA DD" pair per line
    max_inst : integer := 1000;
    stop_pc  : integer := -1;
    cyclefile: string  := "";        -- if set: clocks per instruction, one per line
    tracefile: string  := "hdl.trace"
  );
end tb_lockstep;

architecture sim of tb_lockstep is
  type mem_t is array(0 to 65535) of std_logic_vector(7 downto 0);
  shared variable mem : mem_t := (others => x"00");

  signal clk      : std_logic := '0';
  signal rst      : std_logic := '1';
  signal vma, rw, lic, ifetch, ba, bs : std_logic;
  signal addr     : std_logic_vector(15 downto 0);
  signal dout, din: std_logic_vector(7 downto 0);
  signal dbg_fetch: std_logic;
  signal dbg_regs : std_logic_vector(135 downto 0);
  signal done     : boolean := false;
  signal irq, firq, nmi : std_logic := '0';

  function hex(v : std_logic_vector) return string is
    constant d : string(1 to 16) := "0123456789ABCDEF";
    variable r : string(1 to v'length/4);
    variable n : integer;
    variable vv: std_logic_vector(v'length-1 downto 0) := v;
  begin
    for i in r'range loop
      n := to_integer(unsigned(vv(vv'left-(i-1)*4 downto vv'left-(i-1)*4-3)));
      r(i) := d(n+1);
    end loop;
    return r;
  end function;

  function hexval(s : string) return integer is
    variable r : integer := 0;
    variable c : character;
  begin
    for i in s'range loop
      c := s(i);
      if c >= '0' and c <= '9' then r := r*16 + character'pos(c) - 48;
      elsif c >= 'A' and c <= 'F' then r := r*16 + character'pos(c) - 55;
      elsif c >= 'a' and c <= 'f' then r := r*16 + character'pos(c) - 87;
      end if;
    end loop;
    return r;
  end function;

begin
  cpu : entity work.cpu09
    port map (clk => clk, rst => rst, vma => vma, lic => lic, ifetch => ifetch,
              ba => ba, bs => bs, addr => addr, rw => rw, data_out => dout,
              data_in => din, irq => irq, firq => firq, nmi => nmi,
              halt => '0', hold => '0', dbg_fetch => dbg_fetch, dbg_regs => dbg_regs);

  clk <= not clk after 10 ns when not done else '0';

  din <= mem(to_integer(unsigned(addr)));

  load_and_write : process
    file f     : text;
    variable l : line;
    variable s : string(1 to 7);
    variable ok: boolean;
  begin
    file_open(f, hexfile, read_mode);
    while not endfile(f) loop
      readline(f, l);
      if l'length >= 7 then
        read(l, s);
        mem(hexval(s(1 to 4))) := std_logic_vector(to_unsigned(hexval(s(6 to 7)), 8));
      end if;
    end loop;
    file_close(f);
    wait for 45 ns;
    rst <= '0';
    loop
      wait until falling_edge(clk);
      if vma = '1' and rw = '0' then
        if addr < x"8000" or (addr >= x"FF00" and addr <= x"FF06") then  -- above $8000 only $FF00-$FF06 writable
          mem(to_integer(unsigned(addr))) := dout;
        end if;
        -- test interrupt register: $FF01/2 IRQ set/clear, $FF03/4 FIRQ, $FF05/6 NMI
        case addr is
          when x"FF01" => irq  <= '1';  when x"FF02" => irq  <= '0';
          when x"FF03" => firq <= '1';  when x"FF04" => firq <= '0';
          when x"FF05" => nmi  <= '1';  when x"FF06" => nmi  <= '0';
          when others => null;
        end case;
        if addr = x"FF00" then
          write(l, string'("CON ") & hex(dout));
          writeline(output, l);
        end if;
      end if;
    end loop;
  end process;

  trace : process
    file tf          : text;
    variable l       : line;
    variable pending : boolean := false;
    variable first   : boolean := true;
    variable pcv     : std_logic_vector(15 downto 0);
    variable n       : integer := 0;
    variable r       : std_logic_vector(135 downto 0);
    file cf          : text;
    variable nclk, lastclk : integer := 0;
  begin
    file_open(tf, tracefile, write_mode);
    if cyclefile'length > 0 then file_open(cf, cyclefile, write_mode); end if;
    wait until rst = '0';
    loop
      wait until rising_edge(clk);
      nclk := nclk + 1;
      if pending then
        r := dbg_regs;
        -- A B E F X Y U S V DP CC MD
        write(l, hex(pcv) & " " & hex(r(135 downto 128)) & " " & hex(r(127 downto 120)) & " " &
                 hex(r(119 downto 112)) & " " & hex(r(111 downto 104)) & " " &
                 hex(r(103 downto 88)) & " " & hex(r(87 downto 72)) & " " &
                 hex(r(71 downto 56)) & " " & hex(r(55 downto 40)) & " " &
                 hex(r(39 downto 24)) & " " & hex(r(23 downto 16)) & " " &
                 hex(r(15 downto 8)) & " " & hex(r(7 downto 0)));
        writeline(tf, l);
        if cyclefile'length > 0 then
          write(l, integer'image(nclk - lastclk)); writeline(cf, l);
        end if;
        lastclk := nclk;
        pending := false;
        n := n + 1;
        if n >= max_inst or to_integer(unsigned(pcv)) = stop_pc then
          done <= true;
          wait;
        end if;
      end if;
      if dbg_fetch = '1' then
        if first then
          first := false;          -- fetch of the very first instruction: no state to report
        else
          pending := true;
          pcv := addr;
        end if;
      end if;
    end loop;
  end process;
end sim;
