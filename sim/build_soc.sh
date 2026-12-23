#!/bin/bash
# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
# analyse + elaborate the stage-1 system testbench
cd "$(dirname "$0")" && mkdir -p soc && cd soc && rm -f work-obj93.cf && \
ghdl -a --std=93c -fexplicit --ieee=synopsys ../../rom/unibug_e_pkg.vhd ../../rtl/cpu09h.vhd \
  ../../rtl/acia6850.vhd ../../rtl/pia6821.vhd ../../rtl/sdram_ctrl.vhd ../../rtl/ide_card.vhd ../../rtl/sd_spi.vhd ../../rtl/sr4.vhd ../../rtl/cache_way.vhd ../../rtl/uf_soc.vhd ../sdram_model.vhd ../disk_model.vhd ../sd_model.vhd ../tb_soc.vhd 2>&1 | grep -v 'warning\|^ *library\|^ *\^' ; \
ghdl -e --std=93c -fexplicit --ieee=synopsys tb_soc && gcc -shared -fPIC -O2 ../disk/disk.c -o libufdisk.so
