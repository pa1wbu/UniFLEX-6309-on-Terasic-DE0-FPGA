-- SPDX-License-Identifier: BSD-2-Clause
-- Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
-- disk_model.vhd : simulation block device for ide_card, backed by a disk image
-- through sim/disk/libufdisk.so (VHPIDIRECT).  Read: fills the 512-byte buffer one
-- byte per clock, then pulses blk_done.  Write: copies the buffer to the image.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity disk_model is
  generic (latency : integer := 200;        -- clocks before data (a crude seek time)
           trace   : boolean := true);
  port (
    clk      : in  std_logic;
    blk_req  : in  std_logic;
    blk_wr   : in  std_logic;
    blk_lba  : in  std_logic_vector(27 downto 0);
    blk_done : out std_logic := '0';
    buf_a    : out std_logic_vector(8 downto 0) := (others => '0');
    buf_wd   : out std_logic_vector(7 downto 0) := (others => '0');
    buf_we   : out std_logic := '0';
    buf_rd   : in  std_logic_vector(7 downto 0)
  );
end disk_model;

architecture sim of disk_model is
  function disk_open return integer is begin return 0; end function;
  attribute foreign of disk_open : function is "VHPIDIRECT ./libufdisk.so disk_open";
  function disk_rd(pos : integer) return integer is begin return 0; end function;
  attribute foreign of disk_rd : function is "VHPIDIRECT ./libufdisk.so disk_rd";
  function disk_wr(pos : integer; v : integer) return integer is begin return 0; end function;
  attribute foreign of disk_wr : function is "VHPIDIRECT ./libufdisk.so disk_wr";
begin
  process
    variable nsec, lba, r : integer;
    variable l : line;
    variable nrd, nwr : integer := 0;
  begin
    nsec := disk_open;
    loop
      wait until rising_edge(clk) and blk_req = '1';
      lba := to_integer(unsigned(blk_lba));
      for i in 1 to latency loop wait until rising_edge(clk); end loop;
      if blk_wr = '0' then
        nrd := nrd + 1;
        for i in 0 to 511 loop
          buf_a  <= std_logic_vector(to_unsigned(i, 9));
          buf_wd <= std_logic_vector(to_unsigned(disk_rd(lba * 512 + i), 8));
          buf_we <= '1';
          wait until rising_edge(clk);
        end loop;
        buf_we <= '0';
      else
        nwr := nwr + 1;
        for i in 0 to 511 loop
          buf_a <= std_logic_vector(to_unsigned(i, 9));
          wait until rising_edge(clk);      -- address registered
          wait until rising_edge(clk);      -- data out
          r := disk_wr(lba * 512 + i, to_integer(unsigned(buf_rd)));
        end loop;
      end if;
      if trace then
        if blk_wr = '0' then write(l, string'("DISK read  LBA ")); else write(l, string'("DISK write LBA ")); end if;
        write(l, integer'image(lba) & string'("  at ") & time'image(now));
        writeline(output, l);
      end if;
      blk_done <= '1';
      wait until rising_edge(clk);
      blk_done <= '0';
    end loop;
  end process;
end sim;
