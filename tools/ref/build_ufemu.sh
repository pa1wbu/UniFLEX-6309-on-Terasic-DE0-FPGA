#!/bin/bash
# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
# builds tools/ufemu: the VCC HD6309 core with vector fetches routed to VecRead16 (IACK)
cd "$(dirname "$0")" && \
sed 's/MemRead16(V\(RESET\|SWI\|SWI2\|SWI3\|FIRQ\|IRQ\|NMI\|TRAP\))/VecRead16(V\1)/g' hd6309.cpp | \
sed '1i unsigned short VecRead16(unsigned short);' > hd6309_vec.cpp && \
g++ -std=c++17 -O2 -w -I. hd6309_vec.cpp ufemu.cpp -o ../ufemu && rm hd6309_vec.cpp
