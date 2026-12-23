#!/bin/bash
# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
# lockstep.sh SEED NINST [MASK]
# Generates a random program, runs it on the VCC reference and on cpu09h (GHDL),
# and compares the per-instruction traces. Exit 0 on match.
# MASK (optional) is an awk expression applied to both traces' field 12 (CC),
# e.g. "and(cc,0xDF)" to ignore the H flag.
set -e
D=$(cd "$(dirname "$0")/.." && pwd)
SEED=$1; N=$2; shift 2; OPTS="$*"
W=/tmp/ls.$SEED; mkdir -p $W
STOP=$(python3 $D/tools/gen_random.py $SEED $N $W/prog $OPTS)
MAXI=$((N + 20))
$D/tools/reftrace $W/prog.bin 0 $MAXI $STOP > $W/ref.trace
cd $D/sim
ghdl -r --std=93c -fexplicit --ieee=synopsys tb_lockstep -ghexfile=$W/prog.hex -gmax_inst=$MAXI -gstop_pc=$((16#$STOP)) \
   -gtracefile=$W/hdl.trace --assert-level=none --stop-time=3ms > $W/sim.log 2>&1 || true
# a test that escapes into the data window (PC < $8000, e.g. RTI with a wandering S)
# runs random data: compare only up to and including the first such line
for t in ref hdl; do
  awk '{print} $1 ~ /^[0-7]/ || $9 ~ /^[89A-F]/ {exit}' $W/$t.trace > $W/$t.cut; mv $W/$t.cut $W/$t.trace
done
if cmp -s $W/ref.trace $W/hdl.trace; then
  echo "seed $SEED: PASS ($(wc -l < $W/ref.trace) instructions)"; exit 0
fi
L=$(cmp $W/ref.trace $W/hdl.trace 2>&1 | grep -o 'line [0-9]*' | awk '{print $2}')
echo "seed $SEED: FAIL at instruction ${L:-?}"
echo "   PC   A  B  E  F  X    Y    U    S    V    DP CC MD"
[ -n "$L" ] && { sed -n "$((L>2?L-2:1)),$((L))p" $W/ref.trace | sed 's/^/ref /'; sed -n "$((L>2?L-2:1)),$((L))p" $W/hdl.trace | sed 's/^/hdl /'; }
exit 1
