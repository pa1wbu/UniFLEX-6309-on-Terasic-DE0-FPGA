#!/bin/bash
# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
# (re)analyse the core and the lockstep testbench
cd "$(dirname "$0")" && rm -f work-obj93.cf && \
ghdl -a --std=93c -fexplicit --ieee=synopsys ../rtl/cpu09h.vhd tb_lockstep.vhd 2>&1 | grep -v 'warning\|^ *library\|^ *\^' ; \
ghdl -e --std=93c -fexplicit --ieee=synopsys tb_lockstep
