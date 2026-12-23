#!/bin/bash
# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
# batch.sh FIRST LAST NINST [generator options] : run lockstep for a range of seeds in parallel, report failures only
D=$(cd "$(dirname "$0")" && pwd)
F=$1; L=$2; N=$3; shift 3; O="$*"
seq $F $L | xargs -P $(nproc) -I{} sh -c "$D/lockstep.sh {} $N $O > /tmp/ls.out.{} 2>&1; true"
fail=0; pass=0
for s in $(seq $F $L); do
  if grep -q PASS /tmp/ls.out.$s; then pass=$((pass+1)); else fail=$((fail+1)); cat /tmp/ls.out.$s; fi
  rm -f /tmp/ls.out.$s
done
echo "== $pass passed, $fail failed"
