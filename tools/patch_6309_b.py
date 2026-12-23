#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
"""DE0/6309 patch B for cpu09h.vhd (apply after patch A):
  - register-register ops  ADDR ADCR SUBR SBCR ANDR ORR EORR CMPR  ($1030-$1037)
  - TFM r+,r+ / r-,r- / r+,r / r,r+  ($1138-$113B)
  - OIM AIM EIM TIM  direct ($01 $02 $05 $0B), indexed ($6x), extended ($7x)
  - page-1 illegal opcodes trap to $FFF0
"""
import sys
p = sys.argv[1]
s = open(p).read()

def rep(old, new, count=1):
    global s
    n = s.count(old)
    assert n == count, (n, old[:150])
    s = s.replace(old, new)

PAGE2, PAGE3 = '"00010000"', '"00010001"'

# ------------------------------------------------------------ types / signals
rep("""							  ldmd_state, bitmd_state, trap_state,""",
    """							  ldmd_state, bitmd_state, trap_state,
							  rr_state, im_state,
							  tfm_start_state, tfm_check_state, tfm_read_state,
							  tfm_dst_state, tfm_write_state, tfm_dec_state,""")
rep("""							  md_right, md_sign5_right, md_sign8_right );""",
    """							  md_right, md_sign5_right, md_sign8_right,
                       rr_right, pb_right );  -- DE0/6309""")
rep("""   signal mdr_ctrl:     mdr_type;""",
    """   signal mdr_ctrl:     mdr_type;
   signal pb:           std_logic_vector(7 downto 0);   -- 6309 TFM postbyte / xIM immediate
   signal pb_load:      std_logic;""")
rep("""        w16        <= '0';""", """        w16        <= '0';
        pb_load    <= '0';""")
# pb register
rep("""-- MD: LDMD writes NM/FM;""", """pb_reg : process( clk )
begin
  if clk'event and clk = '0' then
    if hold = '0' and pb_load = '1' then
      pb <= md(7 downto 0);
    end if;
  end if;
end process;

-- MD: LDMD writes NM/FM;""")

rep("""			irq, firq, nmi_req, nmi_ack, halt, mdr )""", """			irq, firq, nmi_req, nmi_ack, halt, mdr, acce, accf, pb )""")

# ------------------------------------------------------------ right mux
rep("right_mux: process( right_ctrl, md, acca, accb, ea )",
    "right_mux: process( right_ctrl, md, acca, accb, ea, xreg, yreg, up, sp, pc, cc, dp, acce, accf, vreg, pb )")
rep("""	 when md_sign8_right =>""", """	 when rr_right =>            -- DE0/6309: source register of ADDR..CMPR (postbyte high nibble)
	   case md(7 downto 4) is
	   when "0000" => right <= acca & accb;
	   when "0001" => right <= xreg;
	   when "0010" => right <= yreg;
	   when "0011" => right <= up;
	   when "0100" => right <= sp;
	   when "0101" => right <= pc;
	   when "0110" => right <= acce & accf;
	   when "0111" => right <= vreg;
	   when "1000" => right <= "00000000" & acca;
	   when "1001" => right <= "00000000" & accb;
	   when "1010" => right <= "00000000" & cc;
	   when "1011" => right <= "00000000" & dp;
	   when "1110" => right <= "00000000" & acce;
	   when "1111" => right <= "00000000" & accf;
	   when others => right <= "0000000000000000";
	   end case;
	 when pb_right =>
	   right <= "00000000" & pb;
	 when md_sign8_right =>""")

# ------------------------------------------------------------ helpers for register selection by a 4-bit code
REGS_LEFT = {"0000": "accd_left", "0001": "ix_left", "0010": "iy_left", "0011": "up_left",
             "0100": "sp_left", "0101": "pc_left", "0110": "accw_left", "0111": "vreg_left",
             "1000": "acca_left", "1001": "accb_left", "1010": "cc_left", "1011": "dp_left",
             "1110": "acce_left", "1111": "accf_left"}
REGS_LOAD = {"0000": ["acca_ctrl  <= load_hi_acca;", "accb_ctrl  <= load_accb;"],
             "0001": ["ix_ctrl    <= load_ix;"], "0010": ["iy_ctrl    <= load_iy;"],
             "0011": ["up_ctrl    <= load_up;"], "0100": ["sp_ctrl    <= load_sp;"],
             "0101": ["pc_ctrl    <= load_pc;"],
             "0110": ["acce_ctrl  <= load_hi_acce;", "accf_ctrl  <= load_accf;"],
             "0111": ["vreg_ctrl  <= load_vreg;"], "1000": ["acca_ctrl  <= load_acca;"],
             "1001": ["accb_ctrl  <= load_accb;"], "1010": ["cc_ctrl    <= load_cc;"],
             "1011": ["dp_ctrl    <= load_dp;"], "1110": ["acce_ctrl  <= load_acce;"],
             "1111": ["accf_ctrl  <= load_accf;"]}
IND = "					  "

def sel_left(expr, codes=None):
    t = f"{IND}case {expr} is\n"
    for c, l in REGS_LEFT.items():
        if codes and c not in codes: continue
        t += f"{IND}when \"{c}\" => left_ctrl <= {l};\n"
    t += f"{IND}when others => left_ctrl <= zero_left;\n{IND}end case;\n"
    return t

def sel_load(expr, codes=None, guard=None):
    t = f"{IND}case {expr} is\n"
    for c, ls in REGS_LOAD.items():
        if codes and c not in codes: continue
        t += f"{IND}when \"{c}\" =>\n" + "".join(f"{IND}  {x}\n" for x in ls)
    t += f"{IND}when others => null;\n{IND}end case;\n"
    return t

# ------------------------------------------------------------ new states
rr = f"""
			  -- DE0/6309: ADDR ADCR SUBR SBCR ANDR ORR EORR CMPR  r0,r1  (r1 = r1 op r0)
			  -- md(7:4) = r0 (source, rr_right), md(3:0) = r1 (destination, left)
			  when rr_state =>
{sel_left('md(3 downto 0)')}                 right_ctrl <= rr_right;
                 cc_ctrl    <= load_cc;
                 if md(3) = '0' then          -- 16-bit destination
                   case op_code(2 downto 0) is
                   when "000" => alu_ctrl <= alu_add16;
                   when "001" => alu_ctrl <= alu_adc;  w16 <= '1';
                   when "010" => alu_ctrl <= alu_sub16;
                   when "011" => alu_ctrl <= alu_sbc;  w16 <= '1';
                   when "100" => alu_ctrl <= alu_and;  w16 <= '1';
                   when "101" => alu_ctrl <= alu_ora;  w16 <= '1';
                   when "110" => alu_ctrl <= alu_eor;  w16 <= '1';
                   when others => alu_ctrl <= alu_sub16;   -- cmpr
                   end case;
                 else
                   case op_code(2 downto 0) is
                   when "000" => alu_ctrl <= alu_add8;
                   when "001" => alu_ctrl <= alu_adc;
                   when "010" => alu_ctrl <= alu_sub8;
                   when "011" => alu_ctrl <= alu_sbc;
                   when "100" => alu_ctrl <= alu_and;
                   when "101" => alu_ctrl <= alu_ora;
                   when "110" => alu_ctrl <= alu_eor;
                   when others => alu_ctrl <= alu_sub8;    -- cmpr
                   end case;
                 end if;
                 if op_code(2 downto 0) /= "111" and md(3 downto 0) /= "1010" then
{sel_load('md(3 downto 0)')}                 end if;
                 lic        <= '1';
                 next_state <= fetch_state;

			  -- DE0/6309: AIM/OIM/EIM/TIM.  md holds the immediate byte: save it in pb,
			  -- then fetch the address byte(s) exactly as decode1 does for NEG <, NEG ,r, NEG >
			  when im_state =>
                 pb_load    <= '1';
                 ea_ctrl    <= fetch_first_ea;
                 md_ctrl    <= fetch_first_md;
                 addr_ctrl  <= fetch_ad;
                 pc_ctrl    <= incr_pc;
                 case op_code(7 downto 4) is
                 when "0000" =>
                   next_state   <= single_op_read_state;
                 when "0110" =>
                   st_ctrl      <= push_st;
                   return_state <= single_op_read_state;
                   next_state   <= indexed_state;
                 when others =>
                   st_ctrl      <= push_st;
                   return_state <= single_op_read_state;
                   next_state   <= extended_state;
                 end case;

			  -- DE0/6309: TFM.  pb = postbyte (r0 source, r1 destination), W = count
			  when tfm_start_state =>
                 pb_load    <= '1';
                 if md(7 downto 4) > "0100" or md(3 downto 0) > "0100" then
                   next_state <= trap_state;
                 else
                   next_state <= tfm_check_state;
                 end if;

			  when tfm_check_state =>          -- W = 0: done; else ea := r0
                 if acce = "00000000" and accf = "00000000" then
                   lic        <= '1';
                   next_state <= fetch_state;
                 else
{sel_left('pb(7 downto 4)', ["0000", "0001", "0010", "0011", "0100"])}                   right_ctrl <= zero_right;
                   alu_ctrl   <= alu_st16;
                   ea_ctrl    <= load_ea;
                   next_state <= tfm_read_state;
                 end if;

			  when tfm_read_state =>           -- md := (r0) ; r0 := r0 +1 / -1 / unchanged
                 md_ctrl    <= fetch_first_md;
                 addr_ctrl  <= read_ad;
{sel_left('pb(7 downto 4)', ["0000", "0001", "0010", "0011", "0100"])}                 right_ctrl <= one_right;
                 if op_code(1 downto 0) = "01" then alu_ctrl <= alu_sub16; else alu_ctrl <= alu_add16; end if;
                 if op_code(1 downto 0) /= "11" then
{sel_load('pb(7 downto 4)', ["0000", "0001", "0010", "0011", "0100"])}                 end if;
                 next_state <= tfm_dst_state;

			  when tfm_dst_state =>            -- ea := r1
{sel_left('pb(3 downto 0)', ["0000", "0001", "0010", "0011", "0100"])}                 right_ctrl <= zero_right;
                 alu_ctrl   <= alu_st16;
                 ea_ctrl    <= load_ea;
                 next_state <= tfm_write_state;

			  when tfm_write_state =>          -- (r1) := md ; r1 := r1 +1 / -1 / unchanged
                 addr_ctrl  <= write_ad;
                 dout_ctrl  <= md_lo_dout;
{sel_left('pb(3 downto 0)', ["0000", "0001", "0010", "0011", "0100"])}                 right_ctrl <= one_right;
                 if op_code(1 downto 0) = "01" then alu_ctrl <= alu_sub16; else alu_ctrl <= alu_add16; end if;
                 if op_code(1 downto 0) /= "10" then
{sel_load('pb(3 downto 0)', ["0000", "0001", "0010", "0011", "0100"])}                 end if;
                 next_state <= tfm_dec_state;

			  when tfm_dec_state =>            -- W := W - 1
                 left_ctrl  <= accw_left;
                 right_ctrl <= one_right;
                 alu_ctrl   <= alu_sub16;
                 acce_ctrl  <= load_hi_acce;
                 accf_ctrl  <= load_accf;
                 next_state <= tfm_check_state;
"""
rep("""			  when trap_state =>              -- illegal instruction: stack all, vector $FFF0""",
    rr + """
			  when trap_state =>              -- illegal instruction: stack all, vector $FFF0""")

# ------------------------------------------------------------ decode2: $1030-$1037 ; decode3: $1138-$113B
rep("""	          when "0011" =>
	            case op_code(3 downto 0) is
		         when "1000" => -- pshsw""",
    """	          when "0011" =>
	            case op_code(3 downto 0) is
		         when "0000" | "0001" | "0010" | "0011" |
		              "0100" | "0101" | "0110" | "0111" => -- DE0/6309 addr .. cmpr
                  pc_ctrl    <= incr_pc;
						next_state <= rr_state;
		         when "1000" => -- pshsw""")
rep("""		         when "1100" => -- bitmd #""",
    """		         when "1000" | "1001" | "1010" | "1011" => -- DE0/6309 tfm
                  pc_ctrl    <= incr_pc;
						next_state <= tfm_start_state;
		         when "1100" => -- bitmd #""")

# ------------------------------------------------------------ single_op_exec: OIM AIM EIM TIM
rep("""	        when single_op_exec_state =>
	            case op_code(3 downto 0) is""",
    """	        when single_op_exec_state =>
	            case op_code(3 downto 0) is
		         when "0001" | "0010" | "0101" => -- DE0/6309 oim / aim / eim
                   left_ctrl  <= md_left;
					    right_ctrl <= pb_right;
					    case op_code(3 downto 0) is
					    when "0001" => alu_ctrl <= alu_ora;
					    when "0010" => alu_ctrl <= alu_and;
					    when others => alu_ctrl <= alu_eor;
					    end case;
					    cc_ctrl    <= load_cc;
				       md_ctrl    <= load_md;
				       next_state <= single_op_write_state;
		         when "1011" => -- DE0/6309 tim
                   left_ctrl  <= md_left;
					    right_ctrl <= pb_right;
					    alu_ctrl   <= alu_and;
					    cc_ctrl    <= load_cc;
                   lic        <= '1';
				       next_state <= fetch_state;""")

rep("""		         when "1011" => -- undefined
                   lic        <= '1';
				       next_state <= fetch_state;
		         when "1100" => -- inc""", """		         when "1100" => -- inc""")

# ------------------------------------------------------------ decode1: xIM entry and page-1 illegal trap
d1 = s.index("           when decode1_state =>")
c0 = s.index("			    case op_code(7 downto 4) is", d1)
d2 = s.index("          when decode2_state =>", d1)
e = s.rindex("             end case;", c0, d2)
orig = s[c0:e + len("             end case;")]
new = """			    -- DE0/6309: xIM instructions and page-1 illegal opcodes
			    case op_code is
			    when "00000001" | "00000010" | "00000101" | "00001011" |   -- oim aim eim tim <
			         "01100001" | "01100010" | "01100101" | "01101011" |   -- oim aim eim tim ,r
			         "01110001" | "01110010" | "01110101" | "01111011" =>  -- oim aim eim tim >
                pc_ctrl    <= incr_pc;      -- md := immediate byte
                next_state <= im_state;
			    when "00011000" | "00011011" | "00111000" |
			         "01000001" | "01000010" | "01000101" | "01001011" | "01001110" |
			         "01010001" | "01010010" | "01010101" | "01011011" | "01011110" |
			         "10000111" | "10001111" | "11000111" | "11001111" =>
                next_state <= trap_state;
			    when others =>
""" + orig + """
			    end case;"""
s = s[:c0] + new + s[e + len("             end case;"):]
open(p, 'w').write(s)
print("patched")
