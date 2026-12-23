#!/bin/bash
# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
# directed.sh : stage-5 corner cases (tools/directed_63.py) on the VCC reference and cpu09h
set -e
D=$(cd "$(dirname "$0")/.." && pwd); W=/tmp/dir63; mkdir -p $W; N=4000
STOP=$(python3 $D/tools/directed_63.py $W/prog)
$D/tools/reftrace $W/prog.bin 0 $N $STOP > $W/ref.trace
cd $D/sim
ghdl -r --std=93c -fexplicit --ieee=synopsys tb_lockstep -ghexfile=$W/prog.hex -gmax_inst=$N -gstop_pc=$((16#$STOP)) \
   -gtracefile=$W/hdl.trace --assert-level=none --stop-time=20ms > $W/sim.log 2>&1 || true
if cmp -s $W/ref.trace $W/hdl.trace; then echo "directed: PASS ($(wc -l < $W/ref.trace) instructions)"; exit 0; fi
echo "directed: FAIL"; cmp $W/ref.trace $W/hdl.trace; exit 1
