#!/bin/bash
# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
# analyse + elaborate the board-level testbench (PLL stub, SDRAM model, SD card model)
cd "$(dirname "$0")" && mkdir -p de0 && cd de0 && rm -f work-obj93.cf && R=../../rtl && \
ghdl -a --std=93c -fexplicit --ieee=synopsys ../../rom/unibug_e_pkg.vhd $R/cpu09h.vhd $R/acia6850.vhd \
  $R/pia6821.vhd $R/sdram_ctrl.vhd $R/ide_card.vhd $R/sd_spi.vhd $R/sr4.vhd $R/cache_way.vhd $R/uf_soc.vhd $R/lcd1602.vhd \
  ../altpll_stub.vhd $R/uf_de0.vhd ../sdram_model.vhd ../sd_model.vhd ../tb_de0.vhd 2>&1 | grep -v 'warning\|^ *library\|^ *\^' ; \
ghdl -e --std=93c -fexplicit --ieee=synopsys tb_de0 && gcc -shared -fPIC -O2 ../disk/disk.c -o libufdisk.so
