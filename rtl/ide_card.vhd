-- SPDX-License-Identifier: BSD-2-Clause
-- Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
-- ide_card.vhd : CPU09IDE (Kees Schoenmakers) register and DMA emulation with an
-- emulated IDE drive behind it.  DE0 UniFLEX project.
--
-- Register map (offset from the board base, $F100 in UniFLEX):
--   $00-$0F  IDE task file, register n at offset 2n; the 8-bit value is in the odd
--            byte (the even byte is the discarded upper half of the 16-bit access)
--            0 data (PIO, not used)   1 error / features   2 sector count
--            3 LBA 7..0   4 LBA 15..8   5 LBA 23..16   6 drive/head (LBA 27..24,
--            DEV bit 4)   7 status / command
--   $10/$11  DMA address A15..A8 / A7..A0 (counter, wraps within 64K)
--   $13      latch: b3..0 A19..A16, b4 CSEL/reset, b5 IRQ enable, b6 DMA enable,
--            b7 DMA direction (1 = disk to memory)
--   $18      status buffer: b0 IOCS16, b1 IORDY, b2 IRQ, b6 DMARQ, b7 INTRQ
--   $1C-$1F  alternate status (read) / device control (write, ignored)
-- Emulated drive: drive 0 only (drive 1 reads status 0 = absent); commands
--   $C8 READ DMA, $CA WRITE DMA (1..256 sectors, LBA), $1x recalibrate,
--   $91/$EF/$E0-$E7 accepted; anything else aborts (ERR, error = $04).
-- Sector data comes from / goes to a block device through a 512-byte buffer:
--   blk_req/blk_wr/blk_lba -> backend; backend accesses buffer port B and pulses blk_done.
-- DMA: one byte per dma_req/dma_ack handshake with the system bus; sector byte i
--   goes to address+i (the disk images are in 6809 memory order).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ide_card is
  port (
    clk       : in  std_logic;
    rst       : in  std_logic;
    -- CPU register access (one-clock strobe)
    en        : in  std_logic;
    rw        : in  std_logic;
    rs        : in  std_logic_vector(4 downto 0);
    din       : in  std_logic_vector(7 downto 0);
    dout      : out std_logic_vector(7 downto 0);
    irq       : out std_logic;
    active    : out std_logic;                     -- activity (LED)
    -- DMA master
    dma_req   : out std_logic;
    dma_we    : out std_logic;
    dma_addr  : out std_logic_vector(19 downto 0);
    dma_wdata : out std_logic_vector(7 downto 0);
    dma_rdata : in  std_logic_vector(7 downto 0);
    dma_ack   : in  std_logic;
    -- block device backend
    blk_req   : out std_logic;
    blk_wr    : out std_logic;
    blk_lba   : out std_logic_vector(27 downto 0);
    blk_done  : in  std_logic;
    blk_err   : in  std_logic := '0';
    buf_a     : in  std_logic_vector(8 downto 0);
    buf_wd    : in  std_logic_vector(7 downto 0);
    buf_we    : in  std_logic;
    buf_rd    : out std_logic_vector(7 downto 0)
  );
end ide_card;

architecture rtl of ide_card is
  signal features, scnt, lba0, lba1, lba2, devhd, errreg : std_logic_vector(7 downto 0) := (others => '0');
  signal status  : std_logic_vector(7 downto 0) := x"50";
  signal intrq   : std_logic := '0';
  signal latch   : std_logic_vector(7 downto 0) := (others => '0');
  signal dcnt    : unsigned(15 downto 0) := (others => '0');

  type st_t is (S_IDLE, S_SEC, S_BLKWAIT, S_DMA_RD0, S_DMA_RDA, S_DMA_RD1, S_DMA_RDW,
                S_DMA_WR, S_DMA_WRW, S_NEXT, S_DONE);
  signal st      : st_t := S_IDLE;
  signal is_wr   : std_logic := '0';
  signal nsec    : unsigned(8 downto 0);
  signal lba     : unsigned(27 downto 0);
  signal idx     : unsigned(9 downto 0);
  signal delay   : integer range 0 to 255 := 0;

  type buf_t is array(0 to 511) of std_logic_vector(7 downto 0);
  signal buf     : buf_t;
  signal bq_a    : std_logic_vector(7 downto 0);
  signal ba_we   : std_logic := '0';
  signal ba_wd   : std_logic_vector(7 downto 0);
  signal ba_a    : unsigned(8 downto 0);
  signal ram_we  : std_logic;
  signal ram_wa, ram_ra : unsigned(8 downto 0);
  signal ram_wd, ram_q  : std_logic_vector(7 downto 0);
  signal drv1    : std_logic;
  signal st_rd   : std_logic_vector(7 downto 0);
  signal sbuf    : std_logic_vector(7 downto 0);
begin
  drv1  <= devhd(4);
  st_rd <= x"00" when drv1 = '1' else status;
  sbuf  <= intrq & '0' & "000" & (intrq and latch(5)) & '1' & '0';
  irq   <= intrq and latch(5);
  active <= '0' when st = S_IDLE else '1';
  dma_addr <= latch(3 downto 0) & std_logic_vector(dcnt);
  blk_lba  <= std_logic_vector(lba);

  -- register read mux (odd byte carries the 8-bit value)
  process(rs, errreg, scnt, lba0, lba1, lba2, devhd, st_rd, dcnt, latch, sbuf)
  begin
    dout <= x"00";
    if rs(4) = '0' then
      if rs(0) = '1' then
        case rs(3 downto 1) is
        when "001" => dout <= errreg;
        when "010" => dout <= scnt;
        when "011" => dout <= lba0;
        when "100" => dout <= lba1;
        when "101" => dout <= lba2;
        when "110" => dout <= devhd;
        when "111" => dout <= st_rd;
        when others => dout <= x"00";
        end case;
      end if;
    else
      case rs(3 downto 0) is
      when "0000" => dout <= std_logic_vector(dcnt(15 downto 8));
      when "0001" => dout <= std_logic_vector(dcnt(7 downto 0));
      when "0011" => dout <= latch;
      when "1000" => dout <= sbuf;
      when "1100" | "1101" | "1110" | "1111" => dout <= st_rd;   -- alternate status
      when others => dout <= x"FF";
      end case;
    end if;
  end process;

  -- sector buffer: one write port and one read port (one M9K).  The DMA side and the
  -- block-device backend never use it at the same time, so their addresses are muxed:
  -- the DMA side owns it in its DMA states, the backend otherwise.
  ram_we <= ba_we or buf_we;
  ram_wa <= ba_a  when ba_we = '1' else unsigned(buf_a);
  ram_wd <= ba_wd when ba_we = '1' else buf_wd;
  ram_ra <= ba_a  when st = S_DMA_RD0 or st = S_DMA_RDA or st = S_DMA_RD1 else unsigned(buf_a);
  bufp : process(clk)
  begin
    if rising_edge(clk) then
      if ram_we = '1' then
        buf(to_integer(ram_wa)) <= ram_wd;
      end if;
      ram_q <= buf(to_integer(ram_ra));
    end if;
  end process;
  bq_a   <= ram_q;
  buf_rd <= ram_q;

  main : process(clk)
  begin
    if rising_edge(clk) then
      blk_req <= '0';
      dma_req <= '0';
      ba_we   <= '0';
      if rst = '1' then
        st <= S_IDLE; status <= x"50"; intrq <= '0'; latch <= (others => '0');
        errreg <= x"01"; scnt <= x"01"; lba0 <= x"01"; lba1 <= x"00"; lba2 <= x"00"; devhd <= x"00";
        dcnt <= (others => '0');
      else
        -- ------------------------------------------------ CPU register access
        if en = '1' then
          if rw = '0' then
            if rs(4) = '0' then
              if rs(0) = '1' then
                case rs(3 downto 1) is
                when "001" => features <= din;
                when "010" => scnt <= din;
                when "011" => lba0 <= din;
                when "100" => lba1 <= din;
                when "101" => lba2 <= din;
                when "110" => devhd <= din;
                when "111" =>                        -- command
                  if st = S_IDLE and drv1 = '0' then
                    intrq  <= '0';
                    errreg <= x"00";
                    lba    <= unsigned(std_logic_vector'(devhd(3 downto 0) & lba2 & lba1 & lba0));
                    if scnt = x"00" then nsec <= to_unsigned(256, 9);
                    else nsec <= unsigned('0' & scnt); end if;
                    case din is
                    when x"C8" => is_wr <= '0'; status <= x"D0"; st <= S_SEC;   -- READ DMA
                    when x"CA" => is_wr <= '1'; status <= x"D8"; st <= S_SEC;   -- WRITE DMA
                    when x"10" | x"11" | x"12" | x"13" | x"14" | x"15" | x"16" | x"17" |
                         x"18" | x"19" | x"1A" | x"1B" | x"1C" | x"1D" | x"1E" | x"1F" |
                         x"91" | x"EF" | x"E0" | x"E1" | x"E2" | x"E3" | x"E4" | x"E5" |
                         x"E6" | x"E7" =>
                      status <= x"D0"; delay <= 50; st <= S_DONE;
                    when others =>                      -- abort
                      status <= x"51"; errreg <= x"04"; intrq <= '1';
                    end case;
                  end if;
                when others => null;
                end case;
              end if;
            else
              case rs(3 downto 0) is
              when "0000" => dcnt(15 downto 8) <= unsigned(din);
              when "0001" => dcnt(7 downto 0)  <= unsigned(din);
              when "0011" => latch <= din;
              when others => null;
              end case;
            end if;
          elsif rs = "01111" then                 -- reading the status register clears INTRQ
            intrq <= '0';
          end if;
        end if;

        -- ------------------------------------------------ command engine
        case st is
        when S_IDLE => null;
        when S_SEC =>                              -- start a sector
          idx <= (others => '0');
          if is_wr = '1' then
            st <= S_DMA_WR;                        -- memory -> buffer first
          else
            blk_wr <= '0'; blk_req <= '1'; st <= S_BLKWAIT;
          end if;
        when S_BLKWAIT =>
          if blk_done = '1' then
            if blk_err = '1' then
              status <= x"51"; errreg <= x"40"; intrq <= '1'; st <= S_IDLE;
            elsif is_wr = '1' then
              st <= S_NEXT;
            else
              st <= S_DMA_RD0;
            end if;
          end if;
        -- disk -> memory: read buffer byte idx, then DMA write it
        when S_DMA_RD0 =>
          ba_a <= idx(8 downto 0);
          st   <= S_DMA_RDA;
        when S_DMA_RDA =>                          -- RAM output register loads
          st   <= S_DMA_RD1;
        when S_DMA_RD1 =>                          -- buffer data valid now
          if latch(6) = '1' and latch(7) = '1' then
            dma_wdata <= bq_a; dma_we <= '1'; dma_req <= '1';
            st <= S_DMA_RDW;
          else
            st <= S_NEXT;                          -- DMA not enabled: data is dropped
          end if;
        when S_DMA_RDW =>
          if dma_ack = '1' then
            dcnt <= dcnt + 1;
            if idx = 511 then
              st <= S_NEXT;
            else
              idx <= idx + 1; st <= S_DMA_RD0;
            end if;
          end if;
        -- memory -> disk: DMA read byte idx into the buffer, then write the block
        when S_DMA_WR =>
          if latch(6) = '1' and latch(7) = '0' then
            dma_we <= '0'; dma_req <= '1';
            st <= S_DMA_WRW;
          else
            blk_wr <= '1'; blk_req <= '1'; st <= S_BLKWAIT;
          end if;
        when S_DMA_WRW =>
          if dma_ack = '1' then
            ba_a <= idx(8 downto 0); ba_wd <= dma_rdata; ba_we <= '1';
            dcnt <= dcnt + 1;
            if idx = 511 then
              blk_wr <= '1'; blk_req <= '1'; st <= S_BLKWAIT;
            else
              idx <= idx + 1; st <= S_DMA_WR;
            end if;
          end if;
        when S_NEXT =>
          lba  <= lba + 1;
          nsec <= nsec - 1;
          if nsec = 1 then
            delay <= 4; st <= S_DONE;
          else
            st <= S_SEC;
          end if;
        when S_DONE =>
          if delay /= 0 then
            delay <= delay - 1;
          else
            status <= x"50"; intrq <= '1'; st <= S_IDLE;
            scnt <= x"00";
          end if;
        end case;
      end if;
    end if;
  end process;
end rtl;
