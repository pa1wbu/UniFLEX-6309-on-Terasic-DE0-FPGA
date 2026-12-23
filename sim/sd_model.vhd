-- SPDX-License-Identifier: BSD-2-Clause
-- Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
-- sd_model.vhd : behavioural SD card in SPI mode for simulation, backed by the disk
-- image through libufdisk.so.  Supports CMD0/8/55/ACMD41/58/16/17/24, SDHC (block
-- addressing) or SDSC (byte addressing) by generic, an initialisation delay
-- (ACMD41 answers "idle" a few times), read latency and write busy time.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity sd_model is
  generic (sdhc      : boolean := true;
           idle_loops: integer := 3;     -- ACMD41 answers 01 this many times
           rd_wait   : integer := 20;    -- FF bytes before the data token
           wr_busy   : integer := 40;    -- busy (00) bytes after a write
           trace     : boolean := true);
  port (sck : in std_logic; cs_n : in std_logic; mosi : in std_logic; miso : out std_logic := '1');
end sd_model;

architecture sim of sd_model is
  function disk_open return integer is begin return 0; end function;
  attribute foreign of disk_open : function is "VHPIDIRECT ./libufdisk.so disk_open";
  function disk_rd(pos : integer) return integer is begin return 0; end function;
  attribute foreign of disk_rd : function is "VHPIDIRECT ./libufdisk.so disk_rd";
  function disk_wr(pos : integer; v : integer) return integer is begin return 0; end function;
  attribute foreign of disk_wr : function is "VHPIDIRECT ./libufdisk.so disk_wr";
begin
  process
    type q_t is array(0 to 1023) of integer range 0 to 255;
    variable q : q_t;
    variable qh, qt : integer := 0;
    variable obyte, ibyte : integer;
    variable cmdb : q_t;
    variable ncmd : integer := 0;
    variable idle : boolean := true;
    variable acmd : boolean := false;
    variable loops : integer := 0;
    variable mode : integer := 0;          -- 0 cmd, 1 wait token, 2 write data
    variable wcnt, wlba, busy, arg, n : integer := 0;
    variable wbuf : q_t;
    variable l : line;
    variable crcok : boolean;

    procedure push(v : integer) is
    begin q(qt) := v; qt := (qt + 1) mod 1024; end procedure;
  begin
    n := disk_open;
    loop
      -- one byte, MSB first; MISO changes while SCK is low
      if qh /= qt then obyte := q(qh); qh := (qh + 1) mod 1024;
      elsif busy > 0 then obyte := 0; busy := busy - 1;
      else obyte := 255; end if;
      ibyte := 0;
      for b in 7 downto 0 loop
        if (obyte / 2**b) mod 2 = 1 then miso <= '1'; else miso <= '0'; end if;
        wait until rising_edge(sck) and cs_n = '0';
        if mosi = '1' then ibyte := ibyte + 2**b; end if;
        wait until falling_edge(sck) or cs_n = '1';
      end loop;

      if mode = 2 then                                  -- write data block
        if wcnt < 512 then wbuf(wcnt) := ibyte; end if;
        wcnt := wcnt + 1;
        if wcnt = 514 then
          for i in 0 to 511 loop n := disk_wr(wlba * 512 + i, wbuf(i)); end loop;
          if trace then
            write(l, string'("SD   write LBA ") & integer'image(wlba) & string'("  at ") & time'image(now));
            writeline(output, l);
          end if;
          push(16#E5#);                                 -- data accepted (xxx00101)
          busy := wr_busy; mode := 0;
        end if;
      elsif mode = 1 then
        if ibyte = 16#FE# then mode := 2; wcnt := 0; end if;
      elsif ncmd = 0 and ibyte / 64 = 1 then
        cmdb(0) := ibyte; ncmd := 1;
      elsif ncmd > 0 then
        cmdb(ncmd) := ibyte; ncmd := ncmd + 1;
        if ncmd = 6 then
          ncmd := 0;
          arg := cmdb(1) * 2**24 + cmdb(2) * 2**16 + cmdb(3) * 2**8 + cmdb(4);
          if cmdb(1) >= 128 then arg := (cmdb(1) - 128) * 2**24 + cmdb(2) * 2**16 + cmdb(3) * 2**8 + cmdb(4); end if;
          push(255);                                    -- NCR
          case cmdb(0) mod 64 is
          when 0  => idle := true; loops := 0;
                     if cmdb(5) = 16#95# then push(1); else push(9); end if;   -- CRC checked on CMD0
          when 8  => if cmdb(5) = 16#87# then push(1); push(0); push(0); push(1); push(cmdb(4));
                     else push(9); end if;
          when 55 => if idle then push(1); else push(0); end if; acmd := true;
          when 41 => if acmd then
                       if loops < idle_loops then loops := loops + 1; push(1);
                       else idle := false; push(0); end if;
                     else push(4); end if;
          when 58 => push(0);
                     if sdhc then push(16#C0#); else push(16#80#); end if;
                     push(16#FF#); push(16#80#); push(0);
          when 16 => push(0);
          when 17 => if idle then push(1);
                     else
                       if sdhc then wlba := arg; else wlba := arg / 512; end if;
                       push(0);
                       for i in 1 to rd_wait loop push(255); end loop;
                       push(16#FE#);
                       for i in 0 to 511 loop push(disk_rd(wlba * 512 + i)); end loop;
                       push(16#12#); push(16#34#);
                       if trace then
                         write(l, string'("SD   read  LBA ") & integer'image(wlba) & string'("  at ") & time'image(now));
                         writeline(output, l);
                       end if;
                     end if;
          when 24 => if idle then push(1);
                     else
                       if sdhc then wlba := arg; else wlba := arg / 512; end if;
                       push(0); mode := 1;
                     end if;
          when others => push(4);                       -- illegal command
          end case;
          if cmdb(0) mod 64 /= 55 then acmd := false; end if;
        end if;
      end if;
    end loop;
  end process;
end sim;
