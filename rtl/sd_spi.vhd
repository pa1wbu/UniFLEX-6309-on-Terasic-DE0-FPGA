-- SPDX-License-Identifier: BSD-2-Clause
-- Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
-- sd_spi.vhd : SD / SDHC / SDXC card in SPI mode as the block device behind ide_card.
--
-- Same block interface as the simulation disk model: on blk_req a 512-byte block
-- is read from the card into the sector buffer (buf_we/buf_a/buf_wd) or written
-- from it (buf_a -> buf_rd, one clock latency), then blk_done pulses (with blk_err
-- on failure).  The card is initialised on the first request (and again after any
-- error), so it can be inserted after power-up.
--
--   init : >74 clocks CS high, CMD0, CMD8, (CMD55+ACMD41 HCS) until ready, CMD58
--          (CCS = block addressing), CMD16 512 for byte-addressed cards; ~380 kHz
--   data : CMD17 / CMD24 single block, SCK = clk/(2*(FAST_DIV+1)) = 6.25 MHz at 25 MHz
--
-- LBA_OFFSET is added to every block number, so the UniFLEX image may sit at an
-- offset on the card (0 = image written to the raw card from sector 0).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity sd_spi is
  generic (
    SLOW_DIV   : integer := 32;      -- SCK half period in clocks during init
    FAST_DIV   : integer := 1;       -- SCK half period in clocks afterwards
    LBA_OFFSET : integer := 0
  );
  port (
    clk      : in  std_logic;
    rst      : in  std_logic;
    blk_req  : in  std_logic;
    blk_wr   : in  std_logic;
    blk_lba  : in  std_logic_vector(27 downto 0);
    blk_done : out std_logic;
    blk_err  : out std_logic;
    buf_a    : out std_logic_vector(8 downto 0);
    buf_wd   : out std_logic_vector(7 downto 0);
    buf_we   : out std_logic;
    buf_rd   : in  std_logic_vector(7 downto 0);
    sd_clk   : out std_logic;
    sd_cs_n  : out std_logic;
    sd_mosi  : out std_logic;
    sd_miso  : in  std_logic;
    ready    : out std_logic;        -- card initialised
    sdhc     : out std_logic;        -- block-addressed card
    busy     : out std_logic         -- for an activity LED
  );
end sd_spi;

architecture rtl of sd_spi is
  -- ------------------------------------------------------------ byte engine
  signal div      : integer range 0 to 255 := SLOW_DIV;
  signal cnt      : integer range 0 to 255 := 0;
  signal x_start  : std_logic := '0';
  signal x_tx     : std_logic_vector(7 downto 0) := x"FF";
  signal x_rx     : std_logic_vector(7 downto 0) := x"FF";
  signal x_done   : std_logic := '0';
  signal x_busy   : std_logic := '0';
  signal sh_tx    : std_logic_vector(7 downto 0) := x"FF";
  signal sh_rx    : std_logic_vector(7 downto 0) := x"FF";
  signal nbit     : integer range 0 to 7 := 0;
  signal sck      : std_logic := '0';

  -- ------------------------------------------------------------ sequencer
  type st_t is (S_RESET, S_IDLE, S_PWRUP, S_CMD0, S_CMD0R, S_CMD8, S_CMD8R, S_CMD8D,
                S_CMD55, S_CMD55R, S_ACMD41, S_ACMD41R, S_CMD58, S_CMD58R, S_CMD58D,
                S_CMD16, S_CMD16R, S_GO,
                S_RD, S_RDR, S_RDTOK, S_RDDATA, S_RDCRC,
                S_WR, S_WRR, S_WRGAP, S_WRTOK, S_WRSET, S_WRW1, S_WRBYTE, S_WRCRC,
                S_WRRESP, S_WRBUSY,
                S_FINISH, S_FAIL,
                -- subroutines
                C_SEND, C_BYTES, C_POLL, C_XFER);
  signal st, ret  : st_t := S_RESET;
  signal cmd      : std_logic_vector(47 downto 0);
  signal nby      : integer range 0 to 7 := 0;
  signal r1       : std_logic_vector(7 downto 0);
  signal tries    : integer range 0 to 65535 := 0;
  signal tmo      : integer range 0 to 1048575 := 0;
  signal idx      : unsigned(9 downto 0);
  signal is_rdy   : std_logic := '0';
  signal ccs      : std_logic := '0';
  signal v2       : std_logic := '0';
  signal pend     : std_logic := '0';          -- a request is waiting (init first)
  signal req_wr   : std_logic := '0';
  signal req_lba  : unsigned(31 downto 0);
  signal ocr      : std_logic_vector(31 downto 0);
  signal cs_n     : std_logic := '1';

  function mkcmd(n : integer; arg : std_logic_vector(31 downto 0);
                 crc : std_logic_vector(7 downto 0)) return std_logic_vector is
  begin
    return "01" & std_logic_vector(to_unsigned(n, 6)) & arg & crc;
  end function;
begin
  sd_clk  <= sck;
  sd_cs_n <= cs_n;
  sd_mosi <= sh_tx(7);
  ready   <= is_rdy;
  sdhc    <= ccs;
  busy    <= '0' when st = S_IDLE else '1';

  -- SPI mode 0: MOSI changes after the falling edge, MISO sampled on the rising edge
  engine : process(clk)
  begin
    if rising_edge(clk) then
      x_done <= '0';
      if x_busy = '0' then
        sck <= '0';
        if x_start = '1' then
          sh_tx <= x_tx; nbit <= 0; cnt <= div; x_busy <= '1';
        end if;
      elsif cnt /= 0 then
        cnt <= cnt - 1;
      else
        cnt <= div;
        if sck = '0' then
          sck <= '1';
          sh_rx <= sh_rx(6 downto 0) & sd_miso;
        else
          sck <= '0';
          if nbit = 7 then
            x_busy <= '0'; x_done <= '1';
            x_rx <= sh_rx;
            sh_tx <= x"FF";
          else
            sh_tx <= sh_tx(6 downto 0) & '1';
            nbit <= nbit + 1;
          end if;
        end if;
      end if;
    end if;
  end process;

  seq : process(clk)
    -- start a byte transfer and come back to state r
  begin
    if rising_edge(clk) then
      x_start  <= '0';
      blk_done <= '0';
      buf_we   <= '0';
      if blk_req = '1' then
        pend <= '1'; req_wr <= blk_wr;
        req_lba <= to_unsigned(LBA_OFFSET, 32) + resize(unsigned(blk_lba), 32);
      end if;
      if rst = '1' then
        st <= S_RESET; is_rdy <= '0'; cs_n <= '1'; div <= SLOW_DIV; pend <= '0';
      else
        case st is
        -- -------------------------------------------------------- subroutines
        -- C_XFER: one byte x_tx, result in x_rx, then continue at ret
        when C_XFER =>
          if x_done = '1' then st <= ret; end if;
        -- C_SEND: cs low, one FF, the 6 command bytes, then poll R1 (bit 7 = 0)
        when C_SEND =>
          cs_n <= '0';
          x_tx <= x"FF"; x_start <= '1'; nby <= 0; st <= C_BYTES;
        when C_BYTES =>
          if x_done = '1' then
            if nby = 6 then
              tries <= 0; x_tx <= x"FF"; x_start <= '1'; st <= C_POLL;
            else
              x_tx <= cmd(47 downto 40); cmd <= cmd(39 downto 0) & x"FF";
              x_start <= '1'; nby <= nby + 1;
            end if;
          end if;
        when C_POLL =>
          if x_done = '1' then
            if x_rx(7) = '0' then
              r1 <= x_rx; st <= ret;
            elsif tries = 15 then
              r1 <= x"FF"; st <= ret;
            else
              tries <= tries + 1; x_tx <= x"FF"; x_start <= '1';
            end if;
          end if;

        -- -------------------------------------------------------- idle
        when S_RESET =>
          is_rdy <= '0'; cs_n <= '1'; div <= SLOW_DIV; st <= S_IDLE;
        when S_IDLE =>
          cs_n <= '1';
          if pend = '1' then
            pend <= '0';
            if is_rdy = '0' then
              nby <= 0; tries <= 0; st <= S_PWRUP;     -- initialise first
              x_tx <= x"FF"; x_start <= '1';
            elsif req_wr = '1' then
              st <= S_WR;
            else
              st <= S_RD;
            end if;
          end if;

        -- -------------------------------------------------------- init
        when S_PWRUP =>                                 -- 16 x 8 clocks, CS high
          cs_n <= '1';
          if x_done = '1' then
            if nby = 7 and tries = 1 then
              tries <= 0; st <= S_CMD0;
            else
              if nby = 7 then tries <= 1; nby <= 0; else nby <= nby + 1; end if;
              x_tx <= x"FF"; x_start <= '1';
            end if;
          end if;
        when S_CMD0 =>
          cmd <= mkcmd(0, x"00000000", x"95"); ret <= S_CMD0R; st <= C_SEND;
        when S_CMD0R =>
          cs_n <= '1';
          if r1 = x"01" then
            st <= S_CMD8;
          elsif tries = 200 then
            st <= S_FAIL;
          else
            tries <= tries + 1; st <= S_CMD0;
          end if;
        when S_CMD8 =>
          cmd <= mkcmd(8, x"000001AA", x"87"); ret <= S_CMD8R; st <= C_SEND;
        when S_CMD8R =>
          if r1(2) = '1' then                           -- illegal command: v1 card
            v2 <= '0'; cs_n <= '1'; tries <= 0; tmo <= 0; st <= S_CMD55;
          elsif r1 = x"01" then
            v2 <= '1'; nby <= 0; x_tx <= x"FF"; x_start <= '1'; st <= S_CMD8D;
          else
            st <= S_FAIL;
          end if;
        when S_CMD8D =>                                 -- R7: 4 bytes, last = AA
          if x_done = '1' then
            ocr <= ocr(23 downto 0) & x_rx;
            if nby = 3 then
              cs_n <= '1';
              if x_rx = x"AA" then tmo <= 0; st <= S_CMD55; else st <= S_FAIL; end if;
            else
              nby <= nby + 1; x_tx <= x"FF"; x_start <= '1';
            end if;
          end if;
        when S_CMD55 =>
          cmd <= mkcmd(55, x"00000000", x"65"); ret <= S_CMD55R; st <= C_SEND;
        when S_CMD55R =>
          if r1(7) = '1' or r1(6 downto 1) /= "000000" then
            st <= S_FAIL;
          else
            st <= S_ACMD41;
          end if;
        when S_ACMD41 =>
          if v2 = '1' then cmd <= mkcmd(41, x"40000000", x"77");
          else             cmd <= mkcmd(41, x"00000000", x"E5"); end if;
          ret <= S_ACMD41R; st <= C_SEND;
        when S_ACMD41R =>
          cs_n <= '1';
          if r1 = x"00" then
            if v2 = '1' then st <= S_CMD58; else ccs <= '0'; st <= S_CMD16; end if;
          elsif r1 = x"01" and tmo /= 4000 then          -- ~1 s at the init clock
            tmo <= tmo + 1; st <= S_CMD55;
          else
            st <= S_FAIL;
          end if;
        when S_CMD58 =>
          cmd <= mkcmd(58, x"00000000", x"FD"); ret <= S_CMD58R; st <= C_SEND;
        when S_CMD58R =>
          if r1 = x"00" then
            nby <= 0; x_tx <= x"FF"; x_start <= '1'; st <= S_CMD58D;
          else
            st <= S_FAIL;
          end if;
        when S_CMD58D =>
          if x_done = '1' then
            if nby = 0 then ccs <= x_rx(6); end if;
            if nby = 3 then
              cs_n <= '1';
              if ccs = '1' then st <= S_GO; else st <= S_CMD16; end if;
            else
              nby <= nby + 1; x_tx <= x"FF"; x_start <= '1';
            end if;
          end if;
        when S_CMD16 =>
          cmd <= mkcmd(16, x"00000200", x"15"); ret <= S_CMD16R; st <= C_SEND;
        when S_CMD16R =>
          cs_n <= '1';
          if r1 = x"00" then st <= S_GO; else st <= S_FAIL; end if;
        when S_GO =>
          is_rdy <= '1'; div <= FAST_DIV;
          if req_wr = '1' then st <= S_WR; else st <= S_RD; end if;

        -- -------------------------------------------------------- read block
        when S_RD =>
          if ccs = '1' then cmd <= mkcmd(17, std_logic_vector(req_lba), x"FF");
          else cmd <= mkcmd(17, std_logic_vector(req_lba(22 downto 0)) & "000000000", x"FF"); end if;
          ret <= S_RDR; st <= C_SEND;
        when S_RDR =>
          if r1 = x"00" then
            tmo <= 0; x_tx <= x"FF"; x_start <= '1'; st <= S_RDTOK;
          else
            st <= S_FAIL;
          end if;
        when S_RDTOK =>                                 -- wait for the FE start token
          if x_done = '1' then
            if x_rx = x"FE" then
              idx <= (others => '0'); x_tx <= x"FF"; x_start <= '1'; st <= S_RDDATA;
            elsif x_rx /= x"FF" or tmo = 200000 then   -- error token or ~0.13 s
              st <= S_FAIL;
            else
              tmo <= tmo + 1; x_tx <= x"FF"; x_start <= '1';
            end if;
          end if;
        when S_RDDATA =>
          if x_done = '1' then
            buf_a  <= std_logic_vector(idx(8 downto 0));
            buf_wd <= x_rx; buf_we <= '1';
            x_tx <= x"FF"; x_start <= '1';
            if idx = 511 then nby <= 0; st <= S_RDCRC; else idx <= idx + 1; end if;
          end if;
        when S_RDCRC =>                                 -- 2 CRC bytes (started above + 1)
          if x_done = '1' then
            if nby = 1 then
              st <= S_FINISH;
            else
              nby <= 1; x_tx <= x"FF"; x_start <= '1';
            end if;
          end if;

        -- -------------------------------------------------------- write block
        when S_WR =>
          if ccs = '1' then cmd <= mkcmd(24, std_logic_vector(req_lba), x"FF");
          else cmd <= mkcmd(24, std_logic_vector(req_lba(22 downto 0)) & "000000000", x"FF"); end if;
          ret <= S_WRR; st <= C_SEND;
        when S_WRR =>
          if r1 = x"00" then
            x_tx <= x"FF"; x_start <= '1'; st <= S_WRGAP;
          else
            st <= S_FAIL;
          end if;
        when S_WRGAP =>
          if x_done = '1' then x_tx <= x"FE"; x_start <= '1'; st <= S_WRTOK; end if;
        when S_WRTOK =>
          if x_done = '1' then idx <= (others => '0'); st <= S_WRSET; end if;
        when S_WRSET =>
          buf_a <= std_logic_vector(idx(8 downto 0)); st <= S_WRW1;
        when S_WRW1 =>                                  -- buffer read latency
          st <= S_WRBYTE;
        when S_WRBYTE =>
          x_tx <= buf_rd; x_start <= '1'; ret <= S_WRBYTE; st <= C_XFER;
          if idx = 511 then
            ret <= S_WRCRC; nby <= 0;
          else
            idx <= idx + 1; ret <= S_WRSET;
          end if;
        when S_WRCRC =>
          if nby = 2 then
            x_tx <= x"FF"; x_start <= '1'; tries <= 0; st <= S_WRRESP;
          else
            nby <= nby + 1; x_tx <= x"FF"; x_start <= '1'; ret <= S_WRCRC; st <= C_XFER;
          end if;
        when S_WRRESP =>                                -- data response xxx0sss1
          if x_done = '1' then
            if x_rx(4) = '0' and x_rx(0) = '1' then
              if x_rx(3 downto 1) = "010" then
                tmo <= 0; x_tx <= x"FF"; x_start <= '1'; st <= S_WRBUSY;
              else
                st <= S_FAIL;
              end if;
            elsif tries = 15 then
              st <= S_FAIL;
            else
              tries <= tries + 1; x_tx <= x"FF"; x_start <= '1';
            end if;
          end if;
        when S_WRBUSY =>                                -- card holds MISO low while busy
          if x_done = '1' then
            if x_rx /= x"00" then
              st <= S_FINISH;
            elsif tmo = 1000000 then                    -- ~0.6 s
              st <= S_FAIL;
            else
              tmo <= tmo + 1; x_tx <= x"FF"; x_start <= '1';
            end if;
          end if;

        -- -------------------------------------------------------- end
        when S_FINISH =>                                -- deselect + 8 clocks
          cs_n <= '1'; x_tx <= x"FF"; x_start <= '1';
          blk_err <= '0'; blk_done <= '1'; ret <= S_IDLE; st <= C_XFER;
        when S_FAIL =>
          cs_n <= '1'; is_rdy <= '0'; div <= SLOW_DIV;
          blk_err <= '1'; blk_done <= '1'; st <= S_IDLE;
        end case;
      end if;
    end if;
  end process;
end rtl;
