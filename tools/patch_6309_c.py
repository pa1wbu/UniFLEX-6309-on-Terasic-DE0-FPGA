#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
"""Stage 5: complete the HD6309 instruction set in cpu09h.vhd.

Adds SEXW, LDQ/STQ, MULD, DIVD/DIVQ (shift/subtract divider), the direct-page
bit operations BAND..STBT, and the E,R / F,R / W,R and W-based indexed modes.
Usage: patch_6309_c.py rtl/cpu09h.vhd   (edits in place)
"""
import re, sys

fn = sys.argv[1]
s = open(fn).read()

def pat(lit):
    """literal text -> regex where any whitespace run matches any whitespace run"""
    toks = lit.split()
    return r'\s+'.join(re.escape(t) for t in toks)

def sub1(lit, repl, text=None, count=1):
    global s
    t = s if text is None else text
    p = re.compile(pat(lit))
    m = list(p.finditer(t))
    if len(m) != count:
        sys.exit('anchor found %d times (want %d): %r' % (len(m), count, lit[:80]))
    t = p.sub(lambda _m: repl(_m.group(0)) if callable(repl) else repl, t)
    if text is None:
        s = t
    return t

def before(lit, ins):  sub1(lit, lambda g: ins + g)
def after(lit, ins):   sub1(lit, lambda g: g + ins)

def region(start_lit, end_lit):
    a = re.search(pat(start_lit), s); b = re.search(pat(end_lit), s[a.end():])
    return a.start(), a.end() + b.start()

def edit_region(start_lit, end_lit, fn_):
    global s
    a, b = region(start_lit, end_lit)
    s = s[:a] + fn_(s[a:b]) + s[b:]

def rsub(text, lit, repl, count=1):
    p = re.compile(pat(lit)); m = list(p.finditer(text))
    if len(m) != count:
        sys.exit('region anchor found %d times (want %d): %r' % (len(m), count, lit[:80]))
    return p.sub(lambda g: repl(g.group(0)) if callable(repl) else repl, text)

# ------------------------------------------------------------------ types
before('pulu_pcl_state,  pulu_pch_state );',
"""-- DE0/6309 stage 5
							  ldqi2_state, ldqi3_state, ldqi4_state, ldq_fin_state,
							  ldq_rd1_state, ldq_rd2_state, ldq_rd3_state, ldq_rd4_state,
							  stq1_state, stq2_state, stq3_state, stq4_state,
							  mdu_state, mdu_mul_state, mdu_mul2_state, mdu_mul3_state,
							  div_loop_state, div_end_state, div_end2_state, dztrap_state,
							  bit1_state, bit2_state, bit3_state, bit4_state,
							  postincw_state,
						     """)
sub1('acce_left, accf_left, accw_left, vreg_left, zero_left, mdr_left );',
     'acce_left, accf_left, accw_left, vreg_left, zero_left, mdr_left,\n'
     '                       pbreg_left, mdu_qhi_left, mdu_qlo_left, mdu_r_left, mdu_dd_left );')
sub1('rr_right, pb_right );',
     'rr_right, pb_right, acce_right, accf_right, accw_right, pbreg_right );')
sub1('alu_bitmd );', 'alu_bitmd, alu_sexw, alu_ldq, alu_mduf, alu_bitop );')

after('signal pb_load:      std_logic;', """
   -- DE0/6309 stage 5: multiply / divide unit
   type mdu_type is (mdu_idle, mdu_start, mdu_mul, mdu_step);
   signal mdu_ctrl:     mdu_type;
   signal mdu_q:        std_logic_vector(31 downto 0) := (others => '0');  -- dividend/quotient magnitude, product magnitude
   signal mdu_r:        std_logic_vector(15 downto 0) := (others => '0');  -- partial remainder
   signal mdu_d:        std_logic_vector(15 downto 0) := (others => '0');  -- divisor / multiplier magnitude
   signal mdu_cnt:      std_logic_vector(5 downto 0) := (others => '0');
   signal mdu_qneg:     std_logic := '0';                      -- quotient / product is negative
   signal mdu_rneg:     std_logic := '0';                      -- remainder is negative (sign of dividend)
   signal mdu_qs:       std_logic_vector(31 downto 0);  -- signed quotient / product
   signal mdu_rs:       std_logic_vector(15 downto 0);  -- signed remainder
   signal mdu_abort:    std_logic;                      -- quotient out of range: registers unchanged
   signal mdu_cc:       std_logic_vector(7 downto 0);
   signal is_mdu:       std_logic;                      -- page 3 DIVD/DIVQ/MULD
   signal new63:        std_logic;                      -- instructions finished outside fetch_state""")

# ------------------------------------------------------------------ MDU
before('--ix_reg : process( clk, ix_ctrl, hold, out_alu, xreg, data_in )', """--------------------------------
--
-- DE0/6309 stage 5: MULD / DIVD / DIVQ datapath
-- Magnitudes are computed in mdu_start; MULD multiplies them in one cycle,
-- DIVD (16 steps) and DIVQ (32 steps) use a restoring shift/subtract divider.
-- Results and flags follow the HD6309 (Atkinson's programming reference).
--
--------------------------------
mdu_reg : process( clk )
variable dd   : std_logic_vector(15 downto 0);
variable qq   : std_logic_vector(31 downto 0);
variable prem : std_logic_vector(16 downto 0);
begin
  if clk'event and clk = '0' then
    if hold = '0' then
      case mdu_ctrl is
      when mdu_start =>
        dd := acca & accb;
        qq := acca & accb & acce & accf;
        if md(15) = '1' then mdu_d <= (not md) + 1; else mdu_d <= md; end if;
        mdu_r <= (others => '0');
        mdu_qneg <= acca(7) xor md(15);
        mdu_rneg <= acca(7);
        if op_code(1 downto 0) = "10" then                   -- DIVQ: Q / 16
          if acca(7) = '1' then mdu_q <= (not qq) + 1; else mdu_q <= qq; end if;
          mdu_cnt <= "100000";
        else
          if acca(7) = '1' then dd := (not dd) + 1; end if;
          if op_code(1 downto 0) = "01" then                 -- DIVD: D / 8
            mdu_q <= dd & "0000000000000000";
            mdu_cnt <= "010000";
          else                                               -- MULD
            mdu_q <= "0000000000000000" & dd;
          end if;
        end if;
      when mdu_mul =>
        mdu_q <= mdu_q(15 downto 0) * mdu_d;
      when mdu_step =>
        prem := mdu_r & mdu_q(31);
        if prem >= ('0' & mdu_d) then
          prem  := prem - ('0' & mdu_d);
          mdu_q <= mdu_q(30 downto 0) & '1';
        else
          mdu_q <= mdu_q(30 downto 0) & '0';
        end if;
        mdu_r   <= prem(15 downto 0);
        mdu_cnt <= mdu_cnt - 1;
      when others =>
        null;
      end case;
    end if;
  end if;
end process;

mdu_qs <= (not mdu_q) + 1 when mdu_qneg = '1' else mdu_q;
mdu_rs <= (not mdu_r) + 1 when mdu_rneg = '1' else mdu_r;

mdu_flags : process( op_code, cc, mdu_q, mdu_qs, mdu_qneg )
variable ab, tco : std_logic;
begin
  mdu_cc <= cc;
  ab := '0'; tco := '0';
  if op_code(1 downto 0) = "10" then                         -- DIVQ: -65536 .. 65535, V beyond 16 bits
    if (mdu_qneg = '0' and mdu_q > x"0000FFFF") or (mdu_qneg = '1' and mdu_q > x"00010000") then ab := '1'; end if;
    if (mdu_qneg = '0' and mdu_q > x"00007FFF") or (mdu_qneg = '1' and mdu_q > x"00008000") then tco := '1'; end if;
  else                                                       -- DIVD: -256 .. 255, V beyond 8 bits
    if (mdu_qneg = '0' and mdu_q > x"000000FF") or (mdu_qneg = '1' and mdu_q > x"00000100") then ab := '1'; end if;
    if (mdu_qneg = '0' and mdu_q > x"0000007F") or (mdu_qneg = '1' and mdu_q > x"00000080") then tco := '1'; end if;
  end if;
  mdu_abort <= ab;
  case op_code(1 downto 0) is
  when "11" =>                                               -- MULD: N, Z on the 32-bit product
    mdu_cc(NBIT) <= mdu_qs(31);
    if mdu_q = x"00000000" then mdu_cc(ZBIT) <= '1'; else mdu_cc(ZBIT) <= '0'; end if;
  when others =>
    if ab = '1' then
      mdu_cc(NBIT) <= '0'; mdu_cc(ZBIT) <= '0'; mdu_cc(VBIT) <= '1'; mdu_cc(CBIT) <= '0';
    elsif op_code(1 downto 0) = "10" then
      mdu_cc(NBIT) <= mdu_qs(15);
      if mdu_qs(15 downto 0) = x"0000" then mdu_cc(ZBIT) <= '1'; else mdu_cc(ZBIT) <= '0'; end if;
      mdu_cc(VBIT) <= tco; mdu_cc(CBIT) <= mdu_qs(0);
    else
      mdu_cc(NBIT) <= mdu_qs(7);
      if mdu_qs(7 downto 0) = x"00" then mdu_cc(ZBIT) <= '1'; else mdu_cc(ZBIT) <= '0'; end if;
      mdu_cc(VBIT) <= tco; mdu_cc(CBIT) <= mdu_qs(0);
    end if;
  end case;
end process;

is_mdu <= '1' when pre_code = "00010001" and op_code(7 downto 6) = "10" and
                   (op_code(3 downto 0) = "1101" or op_code(3 downto 0) = "1110" or op_code(3 downto 0) = "1111")
          else '0';
-- instructions whose result is written before fetch_state: fetch_state must do nothing for them
new63 <= '1' when pre_code = "11001101" or                                       -- LDQ #
                  (pre_code = "00010000" and op_code(7 downto 6) = "11" and
                   (op_code(3 downto 0) = "1100" or op_code(3 downto 0) = "1101")) or  -- LDQ / STQ
                  is_mdu = '1' or
                  (pre_code = "00010001" and op_code(7 downto 3) = "00110")           -- BAND .. STBT
         else '0';

""")

# ------------------------------------------------------------------ left / right mux
sub1('left_mux: process( left_ctrl, acca, accb, cc, dp, xreg, yreg, up, sp, pc, ea, md, acce, accf, vreg, mdr )',
     'left_mux: process( left_ctrl, acca, accb, cc, dp, xreg, yreg, up, sp, pc, ea, md, acce, accf, vreg, mdr,\n'
     '                   pb, mdu_qs, mdu_rs )')
after('when mdr_left => left <= "00000000" & mdr;', """
	 when pbreg_left =>                      -- bit ops: register selected by postbyte bits 7-6
	   case pb(7 downto 6) is
	   when "00"   => left <= "00000000" & cc;
	   when "01"   => left <= "00000000" & acca;
	   when others => left <= "00000000" & accb;
	   end case;
	 when mdu_qhi_left =>
	   left <= mdu_qs(31 downto 16);
	 when mdu_qlo_left =>
	   left <= mdu_qs(15 downto 0);
	 when mdu_r_left =>
	   left <= mdu_rs;
	 when mdu_dd_left =>                     -- DIVD: A = remainder, B = quotient
	   left <= mdu_rs(7 downto 0) & mdu_qs(7 downto 0);""")
before('when md_sign8_right =>', """when acce_right =>                      -- E,R (signed)
	   if acce(7) = '0' then right <= "00000000" & acce; else right <= "11111111" & acce; end if;
	 when accf_right =>                      -- F,R (signed)
	   if accf(7) = '0' then right <= "00000000" & accf; else right <= "11111111" & accf; end if;
	 when accw_right =>
	   right <= acce & accf;
	 when pbreg_right =>
	   case pb(7 downto 6) is
	   when "00"   => right <= "00000000" & cc;
	   when "01"   => right <= "00000000" & acca;
	   when others => right <= "00000000" & accb;
	   end case;
	 """)

# ------------------------------------------------------------------ ALU
sub1('alu: process( alu_ctrl, cc, left, right, out_alu, cc_out, w16, keep_h )',
     'alu: process( alu_ctrl, cc, left, right, out_alu, cc_out, w16, keep_h, pb, op_code, mdu_cc )')
after('variable daa_reg : std_logic_vector(7 downto 0);', """
variable bv : std_logic_vector(7 downto 0);   -- DE0/6309 bit operations
variable bd, bsrc, br : std_logic;""")
sub1("""if keep_h = '1' then cc_out(HBIT) <= cc(HBIT); end if; end process;""", """if keep_h = '1' then
    cc_out(HBIT) <= cc(HBIT);
  end if;
  --
  -- DE0/6309 stage 5 operations (override the defaults above)
  --
  case alu_ctrl is
  when alu_sexw =>                         -- D = sign of W; N = W15, Z = (Q = 0)
    out_alu <= (others => left(15));
    cc_out(NBIT) <= left(15);
    if left = "0000000000000000" then cc_out(ZBIT) <= '1'; else cc_out(ZBIT) <= '0'; end if;
  when alu_ldq =>                          -- LDQ/STQ flags: left = D, right = W
    out_alu <= left;
    cc_out(NBIT) <= left(15);
    if left = "0000000000000000" and right = "0000000000000000" then
      cc_out(ZBIT) <= '1';
    else
      cc_out(ZBIT) <= '0';
    end if;
    cc_out(VBIT) <= '0';
  when alu_mduf =>                         -- MULD/DIVD/DIVQ results and flags
    out_alu <= left;
    cc_out  <= mdu_cc;
  when alu_bitop =>                        -- left bit pb(2-0) := f(left bit pb(2-0), right bit pb(5-3))
    bv := left(7 downto 0);
    bd := left(conv_integer(pb(2 downto 0)));
    bsrc := right(conv_integer(pb(5 downto 3)));
    case op_code(2 downto 0) is
    when "000"  => br := bd and bsrc;        -- BAND
    when "001"  => br := bd and not bsrc;    -- BIAND
    when "010"  => br := bd or bsrc;         -- BOR
    when "011"  => br := bd or not bsrc;     -- BIOR
    when "100"  => br := bd xor bsrc;        -- BEOR
    when "101"  => br := bd xor not bsrc;    -- BIEOR
    when others => br := bsrc;             -- LDBT, STBT
    end case;
    bv(conv_integer(pb(2 downto 0))) := br;
    out_alu <= "00000000" & bv;
    cc_out  <= bv;                         -- used only when CC is the destination
  when others =>
    null;
  end case;
end process;""")

# ------------------------------------------------------------------ sequencer
sub1('irq, firq, nmi_req, nmi_ack, halt, mdr, acce, accf, pb )',
     'irq, firq, nmi_req, nmi_ack, halt, mdr, acce, accf, pb,\n'
     '         new63, is_mdu, mdu_cnt, mdu_abort )')
sub1("""keep_h     <= '0';
        dp_ctrl    <= latch_dp;""", """keep_h     <= '0';
        mdu_ctrl   <= mdu_idle;
        dp_ctrl    <= latch_dp;""")
sub1("""-- DE0/6309: page 2 W/D and page 3 E/F register operations
					if pre_code = "00010000" and op_code(7 downto 6) = "10" and""",
"""-- DE0/6309: page 2 W/D and page 3 E/F register operations
					if new63 = '1' then
					  null;                -- stage 5: result already written
					elsif pre_code = "00010000" and op_code(7 downto 6) = "10" and""")

# decode1: LDQ # and SEXW
before('when "00011000" | "00011011" | "00111000" |', """when "11001101" =>              -- DE0/6309 ldq #: A = first byte
                acca_ctrl  <= pull_acca;
                pc_ctrl    <= incr_pc;
                next_state <= ldqi2_state;
			    """)
before('when "1101" => -- sex', """when "0100" => -- DE0/6309 sexw
                 left_ctrl  <= accw_left;
                 right_ctrl <= zero_right;
                 alu_ctrl   <= alu_sexw;
					  cc_ctrl    <= load_cc;
					  acca_ctrl  <= load_hi_acca;
					  accb_ctrl  <= load_accb;
                 lic        <= '1';
					  next_state <= fetch_state;

		         """)

# decode2: LDQ / STQ in rows D (direct), E (indexed), F (extended)
def d2(t):
    t = rsub(t, """case op_code(3 downto 0) is
               when "1110" =>
				     next_state   <= dual_op_read16_state;""", """case op_code(3 downto 0) is
               when "1100" =>                  -- ldq <
				     next_state   <= ldq_rd1_state;
               when "1101" =>                  -- stq <
				     next_state   <= stq1_state;
               when "1110" =>
				     next_state   <= dual_op_read16_state;""")
    for mode in ('indexed_state', 'extended_state'):
        t = rsub(t, """case op_code(3 downto 0) is
               when "1110" =>
				     st_ctrl      <= push_st;
				     return_state <= dual_op_read16_state;
				     next_state   <= %s;""" % mode, lambda g, m=mode: g.replace('case op_code(3 downto 0) is', """case op_code(3 downto 0) is
               when "1100" =>                  -- ldq
				     st_ctrl      <= push_st;
				     return_state <= ldq_rd1_state;
				     next_state   <= %s;
               when "1101" =>                  -- stq
				     st_ctrl      <= push_st;
				     return_state <= stq1_state;
				     next_state   <= %s;""" % (m, m), 1))
    return t
edit_region('when decode2_state =>', 'when decode3_state =>', d2)

# decode3: bit operations and MDU
def d3(t):
    t = rsub(t, 'when "1000" | "1001" | "1010" | "1011" => -- DE0/6309 tfm', lambda g: """when "0000" | "0001" | "0010" | "0011" |
		              "0100" | "0101" | "0110" | "0111" => -- DE0/6309 band .. stbt
                  pc_ctrl    <= incr_pc;
						next_state <= bit1_state;
		         """ + g)
    a = re.search(pat('when "1000" => pc_ctrl <= incr_pc;'), t).start()
    b = re.search(pat('when "1001" => pc_ctrl <= incr_pc;'), t).start()
    c = re.search(pat('when "1100" => pc_ctrl <= incr_pc;'), t).start()
    row8, rows9b = t[a:b], t[b:c]
    row8 = rsub(row8, 'when "0011" | "1100" =>', lambda g: """when "1101" =>                  -- divd #
                 next_state   <= mdu_state;
               when "1110" | "1111" =>         -- divq # / muld #
				     st_ctrl      <= push_st;
				     return_state <= mdu_state;
					  next_state   <= imm16_state;
               """ + g)
    rows9b = rsub(rows9b, 'when "0011" | "1100" =>', 'when "0011" | "1100" | "1110" | "1111" =>', 3)
    rows9b = rsub(rows9b, 'when "0000" | "0001" | "0110" | "1011" =>', 'when "0000" | "0001" | "0110" | "1011" | "1101" =>', 3)
    return t[:a] + row8 + rows9b + t[c:]
edit_region('when decode3_state =>', 'when single_op_read_state =>', d3)

# operand reads hand MDU operands to mdu_state
sub1("""when dual_op_read8_state =>
				   -- read first data byte from ea
				   md_ctrl    <= fetch_first_md;
               addr_ctrl  <= read_ad;
               lic        <= '1';
					next_state <= fetch_state;""", """when dual_op_read8_state =>
				   -- read first data byte from ea
				   md_ctrl    <= fetch_first_md;
               addr_ctrl  <= read_ad;
               if is_mdu = '1' then          -- DE0/6309 divd
                 next_state <= mdu_state;
               else
                 lic        <= '1';
					  next_state <= fetch_state;
               end if;""")
sub1("""when dual_op_read16_2_state =>
					-- read the low byte of the 16 bit data
				   md_ctrl    <= fetch_next_md;
               addr_ctrl  <= read_ad;
               lic        <= '1';
					next_state <= fetch_state;""", """when dual_op_read16_2_state =>
					-- read the low byte of the 16 bit data
				   md_ctrl    <= fetch_next_md;
               addr_ctrl  <= read_ad;
               if is_mdu = '1' then          -- DE0/6309 divq / muld
                 next_state <= mdu_state;
               else
                 lic        <= '1';
					  next_state <= fetch_state;
               end if;""")

# ------------------------------------------------------------------ indexed modes
def wmodes(indirect):
    fin_ea = 'next_state   <= indirect_state;' if indirect else 'st_ctrl      <= pull_st;\n\t\t\t\t\t\t  next_state   <= saved_state;'
    return """case md(6 downto 5) is
					  when "00" =>                 -- %s
					    left_ctrl  <= accw_left;
					    right_ctrl <= zero_right;
					    alu_ctrl   <= alu_add16;
					    ea_ctrl    <= load_ea;
					    %s
					  when "01" =>                 -- %s
					    md_ctrl    <= fetch_first_md;
					    addr_ctrl  <= fetch_ad;
					    pc_ctrl    <= incr_pc;
					    next_state <= index16_state;
					  when "10" =>                 -- %s
					    left_ctrl  <= accw_left;
					    right_ctrl <= zero_right;
					    alu_ctrl   <= alu_add16;
					    ea_ctrl    <= load_ea;
					    next_state <= postincw_state;
					  when others =>               -- %s
					    left_ctrl  <= accw_left;
					    right_ctrl <= two_right;
					    alu_ctrl   <= alu_sub16;
					    ea_ctrl    <= load_ea;
					    acce_ctrl  <= load_hi_acce;
					    accf_ctrl  <= load_accf;
					    %s
					  end case""" % ((('[,W]', fin_ea, '[n16,W]', '[,W++]', '[,--W]', fin_ea) if indirect else
                                   (',W', fin_ea, 'n16,W', ',W++', ',--W', fin_ea)))

def idx(t):
    t = rsub(t, 'when "0000" =>     -- ,R+', lambda g: g + """
					 if md(4) = '1' then          -- DE0/6309 W indirect modes
					  """ + wmodes(True) + """;
					 else""")
    t = rsub(t, 'when "0001" =>     -- ,R++', lambda g: "end if;\n\n\t\t\t\t\t" + g)
    def seg(t, a, b, newright):
        i = re.search(pat(a), t).end(); j = re.search(pat(b), t[i:]).start() + i
        return t[:i] + rsub(t[i:j], 'right_ctrl <= zero_right;', 'right_ctrl <= %s;' % newright) + t[j:]
    t = seg(t, 'when "0111" =>     -- undefined', 'when "1000" =>     -- offset8,R', 'acce_right')
    t = seg(t, 'when "1010" =>     -- undefined', 'when "1011" =>     -- ACCD,R', 'accf_right')
    t = seg(t, 'when "1110" =>     -- undefined', 'when others => --    when "1111" =>', 'accw_right')
    t = t.replace('when "0111" =>     -- undefined', 'when "0111" =>     -- DE0/6309 E,R')
    t = t.replace('when "1010" =>     -- undefined', 'when "1010" =>     -- DE0/6309 F,R')
    t = t.replace('when "1110" =>     -- undefined', 'when "1110" =>     -- DE0/6309 W,R')
    t = rsub(t, """-- advance PC to pick up address
                 md_ctrl    <= fetch_first_md;
                 addr_ctrl  <= fetch_ad;
					  pc_ctrl    <= incr_pc;
                 next_state <= indexaddr_state;""", lambda g: """if md(4) = '0' then          -- DE0/6309 W modes
					  """ + wmodes(False) + """;
					 else
					  """ + g + """
					 end if;""")
    return t
edit_region('when indexed_state =>', 'when postincr1_state =>', idx)

def i16(t):
    t = rsub(t, 'case ea(6 downto 5) is', lambda g: """if ea(3 downto 0) = "1111" or ea(3 downto 0) = "0000" then
			      left_ctrl  <= accw_left;       -- DE0/6309 n16,W  [n16,W]
				 else
				 """ + g)
    t = rsub(t, 'end case; -- ea = index reg + md', lambda g: 'end case;\n\t\t\t\t end if;\n\t\t\t\t -- ea = index reg + md')
    return t
edit_region('when index16_2_state =>', 'when pcrel8_state =>', i16)

# ------------------------------------------------------------------ new states
before('when trap_state =>              -- illegal instruction: stack all, vector $FFF0', """--
			  -- DE0/6309 stage 5 states
			  --
			  when postincw_state =>         -- ,W++ / [,W++]: W = ea + 2
			    left_ctrl  <= ea_left;
			    right_ctrl <= two_right;
			    alu_ctrl   <= alu_add16;
			    acce_ctrl  <= load_hi_acce;
			    accf_ctrl  <= load_accf;
			    if md(4) = '0' then
			      st_ctrl    <= pull_st;
			      next_state <= saved_state;
			    else
			      next_state <= indirect_state;
			    end if;

			  -- LDQ #: A was loaded in decode1
			  when ldqi2_state =>
			    accb_ctrl  <= pull_accb;
			    addr_ctrl  <= fetch_ad;
			    pc_ctrl    <= incr_pc;
			    next_state <= ldqi3_state;
			  when ldqi3_state =>
			    acce_ctrl  <= pull_acce;
			    addr_ctrl  <= fetch_ad;
			    pc_ctrl    <= incr_pc;
			    next_state <= ldqi4_state;
			  when ldqi4_state =>
			    accf_ctrl  <= pull_accf;
			    addr_ctrl  <= fetch_ad;
			    pc_ctrl    <= incr_pc;
			    next_state <= ldq_fin_state;
			  when ldq_fin_state =>
			    left_ctrl  <= accd_left;
			    right_ctrl <= accw_right;
			    alu_ctrl   <= alu_ldq;
			    cc_ctrl    <= load_cc;
			    lic        <= '1';
			    next_state <= fetch_state;

			  -- LDQ memory: ea holds the address
			  when ldq_rd1_state =>
			    acca_ctrl  <= pull_acca;
			    addr_ctrl  <= read_ad;
			    left_ctrl  <= ea_left;
			    right_ctrl <= one_right;
			    alu_ctrl   <= alu_add16;
			    ea_ctrl    <= load_ea;
			    next_state <= ldq_rd2_state;
			  when ldq_rd2_state =>
			    accb_ctrl  <= pull_accb;
			    addr_ctrl  <= read_ad;
			    left_ctrl  <= ea_left;
			    right_ctrl <= one_right;
			    alu_ctrl   <= alu_add16;
			    ea_ctrl    <= load_ea;
			    next_state <= ldq_rd3_state;
			  when ldq_rd3_state =>
			    acce_ctrl  <= pull_acce;
			    addr_ctrl  <= read_ad;
			    left_ctrl  <= ea_left;
			    right_ctrl <= one_right;
			    alu_ctrl   <= alu_add16;
			    ea_ctrl    <= load_ea;
			    next_state <= ldq_rd4_state;
			  when ldq_rd4_state =>
			    accf_ctrl  <= pull_accf;
			    addr_ctrl  <= read_ad;
			    next_state <= ldq_fin_state;

			  -- STQ: ea holds the address
			  when stq1_state =>
			    dout_ctrl  <= acca_dout;
			    addr_ctrl  <= write_ad;
			    left_ctrl  <= ea_left;
			    right_ctrl <= one_right;
			    alu_ctrl   <= alu_add16;
			    ea_ctrl    <= load_ea;
			    next_state <= stq2_state;
			  when stq2_state =>
			    dout_ctrl  <= accb_dout;
			    addr_ctrl  <= write_ad;
			    left_ctrl  <= ea_left;
			    right_ctrl <= one_right;
			    alu_ctrl   <= alu_add16;
			    ea_ctrl    <= load_ea;
			    next_state <= stq3_state;
			  when stq3_state =>
			    dout_ctrl  <= acce_dout;
			    addr_ctrl  <= write_ad;
			    left_ctrl  <= ea_left;
			    right_ctrl <= one_right;
			    alu_ctrl   <= alu_add16;
			    ea_ctrl    <= load_ea;
			    next_state <= stq4_state;
			  when stq4_state =>
			    dout_ctrl  <= accf_dout;
			    addr_ctrl  <= write_ad;
			    left_ctrl  <= accd_left;
			    right_ctrl <= accw_right;
			    alu_ctrl   <= alu_ldq;
			    cc_ctrl    <= load_cc;
			    lic        <= '1';
			    next_state <= fetch_state;

			  -- MULD / DIVD / DIVQ: md holds the operand (DIVD: sign extended)
			  when mdu_state =>
			    if op_code(1 downto 0) /= "11" and md = "0000000000000000" then
			      next_state <= dztrap_state;
			    else
			      mdu_ctrl   <= mdu_start;
			      if op_code(1 downto 0) = "11" then
			        next_state <= mdu_mul_state;
			      else
			        next_state <= div_loop_state;
			      end if;
			    end if;
			  when mdu_mul_state =>
			    mdu_ctrl   <= mdu_mul;
			    next_state <= mdu_mul2_state;
			  when mdu_mul2_state =>         -- D = product high word, flags
			    left_ctrl  <= mdu_qhi_left;
			    alu_ctrl   <= alu_mduf;
			    cc_ctrl    <= load_cc;
			    acca_ctrl  <= load_hi_acca;
			    accb_ctrl  <= load_accb;
			    next_state <= mdu_mul3_state;
			  when mdu_mul3_state =>         -- W = product low word
			    left_ctrl  <= mdu_qlo_left;
			    alu_ctrl   <= alu_mduf;
			    acce_ctrl  <= load_hi_acce;
			    accf_ctrl  <= load_accf;
			    lic        <= '1';
			    next_state <= fetch_state;
			  when div_loop_state =>
			    mdu_ctrl   <= mdu_step;
			    if mdu_cnt = "000001" then
			      next_state <= div_end_state;
			    else
			      next_state <= div_loop_state;
			    end if;
			  when div_end_state =>
			    alu_ctrl   <= alu_mduf;
			    cc_ctrl    <= load_cc;
			    if mdu_abort = '1' then        -- quotient out of range: registers unchanged
			      left_ctrl  <= mdu_qlo_left;
			      lic        <= '1';
			      next_state <= fetch_state;
			    elsif op_code(1 downto 0) = "10" then
			      left_ctrl  <= mdu_qlo_left;  -- DIVQ: W = quotient
			      acce_ctrl  <= load_hi_acce;
			      accf_ctrl  <= load_accf;
			      next_state <= div_end2_state;
			    else
			      left_ctrl  <= mdu_dd_left;   -- DIVD: A = remainder, B = quotient
			      acca_ctrl  <= load_hi_acca;
			      accb_ctrl  <= load_accb;
			      lic        <= '1';
			      next_state <= fetch_state;
			    end if;
			  when div_end2_state =>         -- DIVQ: D = remainder
			    left_ctrl  <= mdu_r_left;
			    alu_ctrl   <= alu_mduf;
			    acca_ctrl  <= load_hi_acca;
			    accb_ctrl  <= load_accb;
			    lic        <= '1';
			    next_state <= fetch_state;
			  when dztrap_state =>           -- division by zero: MD bit 7, vector $FFF0
             left_ctrl  <= sp_left;
             right_ctrl <= one_right;
             alu_ctrl   <= alu_sub16;
             sp_ctrl    <= load_sp;
             iv_ctrl    <= resv_iv;
             mdr_ctrl   <= set_dz_mdr;
             next_state <= int_entire_state;

			  -- BAND .. STBT: md holds the postbyte
			  when bit1_state =>
			    if md(7 downto 6) = "11" then
			      next_state <= trap_state;
			    else
			      pb_load    <= '1';           -- pb := postbyte
			      ea_ctrl    <= fetch_first_ea; -- ea := dp : address byte
			      addr_ctrl  <= fetch_ad;
			      pc_ctrl    <= incr_pc;
			      next_state <= bit2_state;
			    end if;
			  when bit2_state =>
			    md_ctrl    <= fetch_first_md;
			    addr_ctrl  <= read_ad;
			    next_state <= bit3_state;
			  when bit3_state =>
			    alu_ctrl   <= alu_bitop;
			    if op_code(2 downto 0) = "111" then   -- stbt: memory bit := register bit
			      left_ctrl  <= md_left;
			      right_ctrl <= pbreg_right;
			      md_ctrl    <= load_md;
			      next_state <= bit4_state;
			    else                                  -- register bit := f(register bit, memory bit)
			      left_ctrl  <= pbreg_left;
			      right_ctrl <= md_right;
			      case pb(7 downto 6) is
			      when "00"   => cc_ctrl   <= load_cc;
			      when "01"   => acca_ctrl <= load_acca;
			      when others => accb_ctrl <= load_accb;
			      end case;
			      lic        <= '1';
			      next_state <= fetch_state;
			    end if;
			  when bit4_state =>
			    dout_ctrl  <= md_lo_dout;
			    addr_ctrl  <= write_ad;
			    lic        <= '1';
			    next_state <= fetch_state;

			  """)

open(fn, 'w').write(s)
print('patched', fn)
