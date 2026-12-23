// SPDX-License-Identifier: BSD-2-Clause
// Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
// Note: this program is linked with VCC's HD6309 core (hd6309.cpp, GPL v3 or later),
// so the resulting binary is distributed under GPL v3 or later.
#include <stdlib.h>
// reftrace: run a 6309 binary on the VCC HD6309 core and print state after each instruction.
// usage: reftrace image.bin loadaddr maxinstr [stopaddr]
// The image is loaded at loadaddr; the reset vector is taken from $FFFE in memory (put it in the image).
// Writes to $FF00 are console output (printed to stderr). Execution stops when PC == stopaddr.
#include <cstdio>
#include <cstdlib>
#include <cstdint>
#include "defines.h"
#include "hd6309.h"
StubState EmuState;
int JS_Ramp_Clock = 0;
static uint8_t mem[65536];
unsigned char MemRead8(unsigned short a) { return mem[a]; }
void HD6309AssertInterupt(InterruptSource, Interrupt);
void HD6309DeAssertInterupt(InterruptSource, Interrupt);
// $FF01/$FF02 set/clear IRQ, $FF03/$FF04 FIRQ, $FF05/$FF06 NMI (test interrupt register)
static int nmi_delay = 0;
static void intreg(unsigned short a) {
	switch (a) {
	case 0xFF01: HD6309AssertInterupt(IS_PIA0_HSYNC, INT_IRQ); break;
	case 0xFF02: HD6309DeAssertInterupt(IS_PIA0_HSYNC, INT_IRQ); break;
	case 0xFF03: HD6309AssertInterupt(IS_PIA1_CD, INT_FIRQ); break;
	case 0xFF04: HD6309DeAssertInterupt(IS_PIA1_CD, INT_FIRQ); break;
	case 0xFF05: if (!nmi_delay) nmi_delay = 2; break;   // asserted after one more instruction (6809 NMI sync latency)
	case 0xFF06: HD6309DeAssertInterupt(IS_NMI, INT_NMI); break;
	}
}
void MemWrite8(unsigned char d, unsigned short a) { intreg(a); if (a == 0xFF00) fputc(d, stderr); if (a >= 0x8000 && (a < 0xFF00 || a > 0xFF06)) return; mem[a] = d; }  // only $FF00-$FF06 writable above $8000
unsigned short MemRead16(unsigned short a) { return (mem[a] << 8) | mem[(uint16_t)(a + 1)]; }
void MemWrite16(unsigned short d, unsigned short a) { MemWrite8(d >> 8, a); MemWrite8(d & 0xff, a + 1); }
int RefStep();
int GetCycles();
void setmd(unsigned char);
int main(int argc, char **argv) {
	if (argc < 4) { fprintf(stderr, "usage\n"); return 2; }
	FILE *f = fopen(argv[1], "rb"); unsigned la = strtoul(argv[2], 0, 16);
	fread(mem + la, 1, 65536 - la, f); fclose(f);
	long n = strtol(argv[3], 0, 10); long stop = argc > 4 ? strtol(argv[4], 0, 16) : -1;
	HD6309Init(); HD6309Reset(); if (getenv("REFNATIVE")) setmd(1); long idle = 0;
	for (long i = 0; i < n; i++) {
		unsigned short opc = HD6309GetState().PC; unsigned char op = mem[opc];
		long c0 = GetCycles();
		int r = RefStep();
		if (r == 0 && nmi_delay && --nmi_delay == 0) HD6309AssertInterupt(IS_NMI, INT_NMI);
		if (r == 1) { i--; if (++idle > 100000) break; continue; }
		if (r == 0 && op == 0x3C) { i--; continue; }   // CWAI: HDL has no boundary before the interrupt entry
		VCC::CPUState s = HD6309GetState();
		printf("%04X %02X %02X %02X %02X %04X %04X %04X %04X %04X %02X %02X %02X\n",
			s.PC, s.A, s.B, s.E, s.F, s.X, s.Y, s.U, s.S, s.V, s.DP, s.CC, s.MD);
		if (getenv("REFCYC")) fprintf(stderr, "%ld %02X\n", GetCycles() - c0, op);
		if (s.PC == stop) break;
	}
	return 0;
}
static long cyc = 0;
void Cycles(unsigned int c) { cyc += c; }
void ResetCycles() { cyc = 0; }
int GetCycles() { return (int)cyc; }
