// SPDX-License-Identifier: BSD-2-Clause
// Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
#pragma once
// Minimal stand-in for VCC's defines.h so hd6309.cpp builds standalone.
#include <cstdint>
#include <vector>
#include <algorithm>
#include <vcc/util/interrupts.h>
namespace VCC {
  struct CPUState { unsigned char DP=0,CC=0,MD=0,A=0,B=0,E=0,F=0;
    unsigned short X=0,Y=0,U=0,S=0,PC=0,V=0; bool IsNative6309=false, phyAddr=false; unsigned short block=0; };
  inline void ApplyHaltpoints(bool) {}
}
struct StubDebugger {
  bool IsHalted() const {return false;} bool IsStepping() const {return false;}
  bool Halt_Enabled() const {return false;} bool Break_Enabled() const {return false;}
  void Halt() {} bool IsTracingEnabled() const {return false;} bool IsTracing() const {return false;}
  void TraceStart() {}
  template<class...A> void TraceCaptureBefore(A...) {} template<class...A> void TraceCaptureAfter(A...) {}
  template<class...A> void TraceCaptureInterruptRequest(A...) {} template<class...A> void TraceCaptureInterruptMasked(A...) {}
  template<class...A> void TraceCaptureInterruptServicing(A...) {} template<class...A> void TraceCaptureInterruptExecuting(A...) {}
};
struct StubState { StubDebugger Debugger; };
extern StubState EmuState;
#define MSABI
#include <cassert>
typedef int BOOL;
constexpr uint8_t Bit(uint8_t n) { return 1 << n; }
constexpr uint8_t BitMask(uint8_t n) { return ~Bit(n); }
extern BOOL DoingTFM;
inline void SetMapType(int) {}
