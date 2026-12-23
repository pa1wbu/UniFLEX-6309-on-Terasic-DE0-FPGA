# UniBUG_E boot ROM

`unibug_e.bin` (2 KB, `$F800-$FFFF`) and `unibug_e_pkg.vhd` (the same contents as a
VHDL constant, used by synthesis and simulation) are Kees Schoenmakers' **UniBUG_E**
boot monitor for the CPU09 system, converted from `unibug_e.s1` in his repository:

<https://github.com/kees1948/UniFLEX/tree/master/Software/UniBug/UniBUG_E>

UniBUG_E is © Kees Schoenmakers and is distributed under the **GNU General Public
License v3**, as is everything in his UniFLEX repository (see its `LICENSE`). It is
not covered by this project's BSD 2-Clause license.

To regenerate the files from a newer `unibug_e.s1`:

    python3 tools/srec2rom.py unibug_e.s1 rom/unibug_e
