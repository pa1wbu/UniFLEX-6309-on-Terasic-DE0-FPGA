#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
"""DE0/6309 patch A for cpu09h.vhd:
  - new page-2 / page-3 decoders (decode2_state, decode3_state)
  - fetch_state completion of the 6309 W/D and E/F memory operations
  - STW/STE/STF in the write states
  - native-mode stacking of E,F (interrupts, SWI, trap) and RTI
  - FIRQ in FM=1 mode stacks the entire state
  - PSHSW/PULSW/PSHUW/PULUW, LDMD, BITMD
  - inherent D/W/E/F operations
  - illegal-instruction trap (vector $FFF0, sets MD.IL)
Run once on the file (it asserts that each anchor is found exactly once)."""
import sys
p = sys.argv[1]
s = open(p).read()

def rep(old, new, count=1):
    global s
    n = s.count(old)
    assert n == count, (n, old[:120])
    s = s.replace(old, new)

PAGE2 = '"00010000"'
PAGE3 = '"00010001"'

# ---------------------------------------------------------------- types
rep("""                       pc_lo_dout, pc_hi_dout, md_lo_dout, md_hi_dout );""",
    """                       pc_lo_dout, pc_hi_dout, md_lo_dout, md_hi_dout,
                       acce_dout, accf_dout );  -- DE0/6309""")
rep("""alu_ld8, alu_st8, alu_ld16, alu_st16, alu_lea, alu_nop, alu_daa );""",
    """alu_ld8, alu_st8, alu_ld16, alu_st16, alu_lea, alu_nop, alu_daa,
						     alu_bitmd );  -- DE0/6309""")
rep("""                       acce_left, accf_left, accw_left, vreg_left, zero_left );  -- DE0/6309""",
    """                       acce_left, accf_left, accw_left, vreg_left, zero_left, mdr_left );  -- DE0/6309""")
rep("""						     pulu_spl_state,  pulu_sph_state,""",
    """						     pulu_spl_state,  pulu_sph_state,
							  -- DE0/6309
							  int_accf_state, int_acce_state, rti_acce_state, rti_accf_state,
							  pshsw_f_state, pshsw_e_state, pulsw_e_state, pulsw_f_state,
							  pshuw_f_state, pshuw_e_state, puluw_e_state, puluw_f_state,
							  ldmd_state, bitmd_state, trap_state,""")

# ---------------------------------------------------------------- dout / left / alu
rep("""	 when pc_hi_dout => -- high order pc
	   data_out <= pc(15 downto 8);""",
    """	 when pc_hi_dout => -- high order pc
	   data_out <= pc(15 downto 8);
	 when acce_dout => -- DE0/6309 E
	   data_out <= acce;
	 when accf_dout => -- DE0/6309 F
	   data_out <= accf;""")
rep("dout_mux : process( dout_ctrl, md, acca, accb, dp, xreg, yreg, sp, up, pc, cc )",
    "dout_mux : process( dout_ctrl, md, acca, accb, dp, xreg, yreg, sp, up, pc, cc, acce, accf )")
rep("""	 when zero_left =>
	   left <= "0000000000000000";""",
    """	 when zero_left =>
	   left <= "0000000000000000";
	 when mdr_left =>
	   left <= "00000000" & mdr;""")
rep("left_mux: process( left_ctrl, acca, accb, cc, dp, xreg, yreg, up, sp, pc, ea, md, acce, accf, vreg )",
    "left_mux: process( left_ctrl, acca, accb, cc, dp, xreg, yreg, up, sp, pc, ea, md, acce, accf, vreg, mdr )")
# BITMD: Z from (MD and imm and $C0); other flags unchanged
rep("""	 when alu_daa =>
	   out_alu   <= left + ("00000000" & daa_reg);""",
    """	 when alu_daa =>
	   out_alu   <= left + ("00000000" & daa_reg);
	 when alu_bitmd =>
	   out_alu   <= left and right and "0000000011000000";""")
rep("""		   alu_ld8  | alu_st8 | alu_sex | alu_daa =>
      cc_out(ZBIT) <= not( out_alu(7)  or out_alu(6)  or out_alu(5)  or out_alu(4)  or""",
    """		   alu_ld8  | alu_st8 | alu_sex | alu_daa | alu_bitmd =>
      cc_out(ZBIT) <= not( out_alu(7)  or out_alu(6)  or out_alu(5)  or out_alu(4)  or""")

# ---------------------------------------------------------------- sequencer sensitivity
rep("""			irq, firq, nmi_req, nmi_ack, halt )
variable cond_true : boolean;""",
    """			irq, firq, nmi_req, nmi_ack, halt, mdr )
variable cond_true : boolean;""")

# ---------------------------------------------------------------- FIRQ in FM mode
rep("""               if (firq = '1') and (cc(FBIT) = '0') then
		  	        iv_ctrl    <= firq_iv;
			        op_ctrl    <= reset_op; -- DE0: see above
			        next_state <= int_firq_state;""",
    """               if (firq = '1') and (cc(FBIT) = '0') then
		  	        iv_ctrl    <= firq_iv;
			        op_ctrl    <= reset_op; -- DE0: see above
			        if mdr(1) = '1' then     -- DE0/6309 FM: FIRQ stacks the entire state
			          next_state <= int_nmiirq_state;
			        else
			          next_state <= int_firq_state;
			        end if;""")

# ---------------------------------------------------------------- native stacking
rep("""			    dout_ctrl  <= dp_dout;
             next_state <= int_accb_state;""",
    """			    dout_ctrl  <= dp_dout;
             if mdr(0) = '1' then        -- DE0/6309 native mode: stack F and E too
               next_state <= int_accf_state;
             else
               next_state <= int_accb_state;
             end if;

			  when int_accf_state =>
             left_ctrl  <= sp_left;
             right_ctrl <= one_right;
             alu_ctrl   <= alu_sub16;
             sp_ctrl    <= load_sp;
             addr_ctrl  <= pushs_ad;
			    dout_ctrl  <= accf_dout;
             next_state <= int_acce_state;

			  when int_acce_state =>
             left_ctrl  <= sp_left;
             right_ctrl <= one_right;
             alu_ctrl   <= alu_sub16;
             sp_ctrl    <= load_sp;
             addr_ctrl  <= pushs_ad;
			    dout_ctrl  <= acce_dout;
             next_state <= int_accb_state;""")
rep("""				 when SWI3_VEC =>
	            next_state <= vect_hi_state;
				 when others =>""",
    """				 when SWI3_VEC =>
	            next_state <= vect_hi_state;
				 when RESV_VEC =>               -- DE0/6309 illegal-instruction trap: no masking
	            next_state <= vect_hi_state;
				 when others =>""")
rep("""				 accb_ctrl  <= pull_accb;
             addr_ctrl  <= pulls_ad;
             next_state <= rti_dp_state;""",
    """				 accb_ctrl  <= pull_accb;
             addr_ctrl  <= pulls_ad;
             if mdr(0) = '1' then        -- DE0/6309 native mode: E and F were stacked
               next_state <= rti_acce_state;
             else
               next_state <= rti_dp_state;
             end if;

			  when rti_acce_state =>
             left_ctrl  <= sp_left;
             right_ctrl <= one_right;
             alu_ctrl   <= alu_add16;
             sp_ctrl    <= load_sp;
				 acce_ctrl  <= pull_acce;
             addr_ctrl  <= pulls_ad;
             next_state <= rti_accf_state;

			  when rti_accf_state =>
             left_ctrl  <= sp_left;
             right_ctrl <= one_right;
             alu_ctrl   <= alu_add16;
             sp_ctrl    <= load_sp;
				 accf_ctrl  <= pull_accf;
             addr_ctrl  <= pulls_ad;
             next_state <= rti_dp_state;

			  --
			  -- DE0/6309: PSHSW / PULSW / PSHUW / PULUW, LDMD, BITMD, trap
			  -- (the push states are entered with the stack pointer already decremented)
			  --
			  when pshsw_f_state =>
             left_ctrl  <= sp_left;
             right_ctrl <= one_right;
             alu_ctrl   <= alu_sub16;
             sp_ctrl    <= load_sp;
             addr_ctrl  <= pushs_ad;
			    dout_ctrl  <= accf_dout;
             next_state <= pshsw_e_state;

			  when pshsw_e_state =>
             addr_ctrl  <= pushs_ad;
			    dout_ctrl  <= acce_dout;
             lic        <= '1';
             next_state <= fetch_state;

			  when pulsw_e_state =>
             left_ctrl  <= sp_left;
             right_ctrl <= one_right;
             alu_ctrl   <= alu_add16;
             sp_ctrl    <= load_sp;
				 acce_ctrl  <= pull_acce;
             addr_ctrl  <= pulls_ad;
             next_state <= pulsw_f_state;

			  when pulsw_f_state =>
             left_ctrl  <= sp_left;
             right_ctrl <= one_right;
             alu_ctrl   <= alu_add16;
             sp_ctrl    <= load_sp;
				 accf_ctrl  <= pull_accf;
             addr_ctrl  <= pulls_ad;
             lic        <= '1';
             next_state <= fetch_state;

			  when pshuw_f_state =>
             left_ctrl  <= up_left;
             right_ctrl <= one_right;
             alu_ctrl   <= alu_sub16;
             up_ctrl    <= load_up;
             addr_ctrl  <= pushu_ad;
			    dout_ctrl  <= accf_dout;
             next_state <= pshuw_e_state;

			  when pshuw_e_state =>
             addr_ctrl  <= pushu_ad;
			    dout_ctrl  <= acce_dout;
             lic        <= '1';
             next_state <= fetch_state;

			  when puluw_e_state =>
             left_ctrl  <= up_left;
             right_ctrl <= one_right;
             alu_ctrl   <= alu_add16;
             up_ctrl    <= load_up;
				 acce_ctrl  <= pull_acce;
             addr_ctrl  <= pullu_ad;
             next_state <= puluw_f_state;

			  when puluw_f_state =>
             left_ctrl  <= up_left;
             right_ctrl <= one_right;
             alu_ctrl   <= alu_add16;
             up_ctrl    <= load_up;
				 accf_ctrl  <= pull_accf;
             addr_ctrl  <= pullu_ad;
             lic        <= '1';
             next_state <= fetch_state;

			  when ldmd_state =>              -- md holds the immediate byte
             mdr_ctrl   <= load_mdr;
             lic        <= '1';
             next_state <= fetch_state;

			  when bitmd_state =>
             left_ctrl  <= mdr_left;
             right_ctrl <= md_right;
             alu_ctrl   <= alu_bitmd;
             cc_ctrl    <= load_cc;
             mdr_ctrl   <= bitmd_mdr;
             lic        <= '1';
             next_state <= fetch_state;

			  when trap_state =>              -- illegal instruction: stack all, vector $FFF0
             left_ctrl  <= sp_left;
             right_ctrl <= one_right;
             alu_ctrl   <= alu_sub16;
             sp_ctrl    <= load_sp;
             iv_ctrl    <= resv_iv;
             mdr_ctrl   <= set_il_mdr;
             next_state <= int_entire_state;""")

# ---------------------------------------------------------------- write states
rep("""				 if op_code(6) = '0' then
				   case op_code(3 downto 0) is
			      when "1111" => -- stx / sty""",
    """				 if op_code(6) = '0' then
				   case op_code(3 downto 0) is
			      when "0111" => -- DE0/6309 stw (page 2): high byte is E
                 dout_ctrl  <= acce_dout;
			      when "1111" => -- stx / sty""")
rep("""				   case op_code(3 downto 0) is
					when "0111" => -- sta
                 dout_ctrl  <= acca_dout;""",
    """				   case op_code(3 downto 0) is
					when "0111" => -- sta / DE0/6309: stw low byte (F), ste
					  case pre_code is
					  when """ + PAGE2 + """ => dout_ctrl <= accf_dout;
					  when """ + PAGE3 + """ => dout_ctrl <= acce_dout;
					  when others     => dout_ctrl <= acca_dout;
					  end case;""")
rep("""				   case op_code(3 downto 0) is
					when "0111" => -- stb
                 dout_ctrl  <= accb_dout;""",
    """				   case op_code(3 downto 0) is
					when "0111" => -- stb / DE0/6309: stf
					  if pre_code = """ + PAGE3 + """ then
                   dout_ctrl  <= accf_dout;
					  else
                   dout_ctrl  <= accb_dout;
					  end if;""")

# ---------------------------------------------------------------- fetch_state completion
# Wrap the existing  "case op_code(7 downto 6) is ... end case;"  of fetch_state so the
# 6309 page-2 (W/D) and page-3 (E/F) register operations are handled first.
a = s.index("          when fetch_state =>")
c0 = s.index("					case op_code(7 downto 6) is", a)
# matching end: the 'end case;' at the same indentation before 'if halt = '1' then'
h = s.index("				 if halt = '1' then", c0)
e = s.rindex("					end case;", c0, h)
orig = s[c0:e + len("					end case;")]

def wd(lo, alu, left, load, w=True):
    t = f"""                     when "{lo}" =>
                       left_ctrl  <= {left};
                       right_ctrl <= md_right;
                       alu_ctrl   <= {alu};
                       cc_ctrl    <= load_cc;
"""
    if w: t += "                       w16        <= '1';\n"
    if load == 'W': t += "                       acce_ctrl  <= load_hi_acce;\n                       accf_ctrl  <= load_accf;\n"
    if load == 'D': t += "                       acca_ctrl  <= load_hi_acca;\n                       accb_ctrl  <= load_accb;\n"
    if load == 'E': t += "                       acce_ctrl  <= load_acce;\n"
    if load == 'F': t += "                       accf_ctrl  <= load_accf;\n"
    return t

page2 = ("                   case op_code(3 downto 0) is   -- DE0/6309 page 2 W/D ops\n" +
    wd("0000", "alu_sub16", "accw_left", 'W', False) +     # subw
    wd("0001", "alu_sub16", "accw_left", None, False) +    # cmpw
    wd("0010", "alu_sbc",   "accd_left", 'D') +            # sbcd
    wd("0100", "alu_and",   "accd_left", 'D') +            # andd
    wd("0101", "alu_and",   "accd_left", None) +           # bitd
    wd("0110", "alu_ld16",  "accw_left", 'W', False) +     # ldw
    wd("0111", "alu_st16",  "accw_left", None, False) +    # stw
    wd("1000", "alu_eor",   "accd_left", 'D') +            # eord
    wd("1001", "alu_adc",   "accd_left", 'D') +            # adcd
    wd("1010", "alu_ora",   "accd_left", 'D') +            # ord
    wd("1011", "alu_add16", "accw_left", 'W', False) +     # addw
    "                     when others => null;\n                   end case;\n")

def ef(reg):
    L = f"acc{reg.lower()}_left"
    return ("                   case op_code(3 downto 0) is   -- DE0/6309 page 3 " + reg + " ops\n" +
        wd("0000", "alu_sub8", L, reg, False) +
        wd("0001", "alu_sub8", L, None, False) +
        wd("0110", "alu_ld8",  L, reg, False) +
        wd("0111", "alu_st8",  L, None, False) +
        wd("1011", "alu_add8", L, reg, False) +
        "                     when others => null;\n                   end case;\n")

new = f"""					-- DE0/6309: page 2 W/D and page 3 E/F register operations
					if pre_code = {PAGE2} and op_code(7 downto 6) = "10" and
					   op_code(3 downto 0) /= "0011" and op_code(3 downto 0) /= "1100" and
					   op_code(3 downto 0) /= "1101" and op_code(3 downto 0) /= "1110" and
					   op_code(3 downto 0) /= "1111" then
{page2}					elsif pre_code = {PAGE3} and op_code(7) = '1' and
					   (op_code(3 downto 0) = "0000" or op_code(3 downto 0) = "0001" or
					    op_code(3 downto 0) = "0110" or op_code(3 downto 0) = "0111" or
					    op_code(3 downto 0) = "1011") then
					  if op_code(6) = '0' then
{ef('E')}					  else
{ef('F')}					  end if;
					else
{orig}
					end if;"""
s = s[:c0] + new + s[e + len("					end case;"):]

# ---------------------------------------------------------------- decode2 / decode3
d2 = s.index("          when decode2_state =>")
# decode3 ends where the comment block before single_op_read_state starts
sor = s.index("when single_op_read_state =>", d2)
d_end = s.rindex("           --\n			  -- here if ea holds low byte", d2, sor)
old_d23 = s[d2:d_end]
# keep the original long-branch handling text for "0010" of decode2
lb_a = old_d23.index("	          when \"0010\" =>")
lb_b = old_d23.index("				 --\n				 -- Single byte stack operators", lb_a)
lbranch = old_d23[lb_a:lb_b]

TRAP = """                 next_state <= trap_state;
"""
def inherent(left, load, w, valid):
    ops = {"0000": ("zero_right", "alu_neg"), "0011": ("zero_right", "alu_com"),
           "0100": ("zero_right", "alu_lsr8"), "0110": ("zero_right", "alu_ror8"),
           "0111": ("zero_right", "alu_asr8"), "1000": ("zero_right", "alu_asl8"),
           "1001": ("zero_right", "alu_rol8"), "1010": ("one_right", "alu_dec"),
           "1100": ("one_right", "alu_inc"), "1101": ("zero_right", "alu_st8"),
           "1111": ("zero_right", "alu_clr")}
    t = "	            case op_code(3 downto 0) is\n"
    for lo in sorted(valid):
        r, a = ops[lo]
        t += f"""		         when "{lo}" =>
		           left_ctrl  <= {left};
		           right_ctrl <= {r};
		           alu_ctrl   <= {a};
		           cc_ctrl    <= load_cc;
"""
        if w: t += "		           w16        <= '1';\n"
        if lo != "1101":
            for l in load: t += f"		           {l}\n"
        t += "		           lic        <= '1';\n		           next_state <= fetch_state;\n"
    t += "		         when others =>\n" + TRAP + "		         end case;\n"
    return t

LOADD = ["acca_ctrl  <= load_hi_acca;", "accb_ctrl  <= load_accb;"]
LOADW = ["acce_ctrl  <= load_hi_acce;", "accf_ctrl  <= load_accf;"]
ALLD = ["0000", "0011", "0100", "0110", "0111", "1000", "1001", "1010", "1100", "1101", "1111"]
WOPS = ["0011", "0100", "0110", "1001", "1010", "1100", "1101", "1111"]
EOPS = ["0011", "1010", "1100", "1101", "1111"]

def mem_modes(read16, write16, read8, write8, imm16, imm8):
    """decoder text for op_code(7 downto 4) = 1000..1111 given sets of low nibbles"""
    t = ""
    for hi, mode in (("1000", "imm"), ("1001", "dir"), ("1010", "idx"), ("1011", "ext"),
                     ("1100", "imm"), ("1101", "dir"), ("1110", "idx"), ("1111", "ext")):
        col = 0 if hi[1] == '0' else 1
        r16, w16_, r8, w8, i16, i8 = (x[col] for x in (read16, write16, read8, write8, imm16, imm8))
        t += f"	          when \"{hi}\" =>\n               pc_ctrl    <= incr_pc;\n					case op_code(3 downto 0) is\n"
        if mode == "imm":
            if i16:
                t += "               when " + " | ".join(f'"{x}"' for x in sorted(i16)) + " =>\n" \
                     "				     st_ctrl      <= push_st;\n				     return_state <= fetch_state;\n" \
                     "					  next_state   <= imm16_state;\n"
            if i8:
                t += "               when " + " | ".join(f'"{x}"' for x in sorted(i8)) + " =>\n" \
                     "                 lic          <= '1';\n				     next_state   <= fetch_state;\n"
        else:
            for group, ret in ((r16, "dual_op_read16_state"), (w16_, "dual_op_write16_state"),
                               (r8, "dual_op_read8_state"), (w8, "dual_op_write8_state")):
                if not group: continue
                t += "               when " + " | ".join(f'"{x}"' for x in sorted(group)) + " =>\n"
                if mode == "dir":
                    t += f"				     next_state   <= {ret};\n"
                else:
                    t += f"				     st_ctrl      <= push_st;\n				     return_state <= {ret};\n" \
                         f"				     next_state   <= {'indexed_state' if mode == 'idx' else 'extended_state'};\n"
        t += "					when others =>\n               pc_ctrl    <= latch_pc;\n" + "  " + TRAP + "               end case;\n\n"
    return t

def stackop(sp, reg, push):
    if push:
        pre = "sp_left" if sp == "s" else "up_left"
        ctl = "sp_ctrl    <= load_sp;" if sp == "s" else "up_ctrl    <= load_up;"
        return f"""		            left_ctrl  <= {pre};
		            right_ctrl <= one_right;
						alu_ctrl   <= alu_sub16;
						{ctl}
						next_state <= psh{sp}w_f_state;
"""
    return f"						next_state <= pul{sp}w_e_state;\n"

P2_W = ["0000", "0001", "0010", "0100", "0101", "0110", "1000", "1001", "1010", "1011"]
decode2 = f"""          when decode2_state =>
				 -- fetch first byte of address or immediate data
             ea_ctrl    <= fetch_first_ea;
				 md_ctrl    <= fetch_first_md;
             addr_ctrl  <= fetch_ad;
			    case op_code(7 downto 4) is
{lbranch}	          when "0011" =>
	            case op_code(3 downto 0) is
		         when "1000" => -- pshsw
{stackop('s', 'w', True)}		         when "1001" => -- pulsw
{stackop('s', 'w', False)}		         when "1010" => -- pshuw
{stackop('u', 'w', True)}		         when "1011" => -- puluw
{stackop('u', 'w', False)}		         when "1111" => -- swi 2
		            left_ctrl  <= sp_left;
		            right_ctrl <= one_right;
						alu_ctrl   <= alu_sub16;
						sp_ctrl    <= load_sp;
                  iv_ctrl    <= swi2_iv;
						next_state <= int_entire_state;
		         when others =>
{TRAP}		         end case;

	          when "0100" => -- DE0/6309 inherent D
{inherent('accd_left', LOADD, True, ALLD)}
	          when "0101" => -- DE0/6309 inherent W
{inherent('accw_left', LOADW, True, WOPS)}
{mem_modes(read16=(set(P2_W + ['0011', '1100', '1110']), {'1110'}),
           write16=({'0111', '1111'}, {'1111'}),
           read8=(set(), set()), write8=(set(), set()),
           imm16=(set(P2_W + ['0011', '1100', '1110']), {'1110'}), imm8=(set(), set()))}
	          when others =>
{TRAP}             end case;

"""

decode3 = f"""          when decode3_state =>
             ea_ctrl    <= fetch_first_ea;
				 md_ctrl    <= fetch_first_md;
             addr_ctrl  <= fetch_ad;
             dout_ctrl  <= md_lo_dout;
			    case op_code(7 downto 4) is
	          when "0011" =>
	            case op_code(3 downto 0) is
		         when "1100" => -- bitmd #
                  pc_ctrl    <= incr_pc;
						next_state <= bitmd_state;
		         when "1101" => -- ldmd #
                  pc_ctrl    <= incr_pc;
						next_state <= ldmd_state;
		         when "1111" => -- swi3
		            left_ctrl  <= sp_left;
		            right_ctrl <= one_right;
						alu_ctrl   <= alu_sub16;
						sp_ctrl    <= load_sp;
                  iv_ctrl    <= swi3_iv;
						next_state <= int_entire_state;
		         when others =>
{TRAP}		         end case;

	          when "0100" => -- DE0/6309 inherent E
{inherent('acce_left', ["acce_ctrl  <= load_acce;"], False, EOPS)}
	          when "0101" => -- DE0/6309 inherent F
{inherent('accf_left', ["accf_ctrl  <= load_accf;"], False, EOPS)}
{mem_modes(read16=({'0011', '1100'}, set()), write16=(set(), set()),
           read8=({'0000', '0001', '0110', '1011'}, {'0000', '0001', '0110', '1011'}),
           write8=({'0111'}, {'0111'}),
           imm16=({'0011', '1100'}, set()),
           imm8=({'0000', '0001', '0110', '1011'}, {'0000', '0001', '0110', '1011'}))}
	          when others =>
{TRAP}             end case;

"""
s = s[:d2] + decode2 + decode3 + s[d_end:]
open(p, 'w').write(s)
print("patched")
