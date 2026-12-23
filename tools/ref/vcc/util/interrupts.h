// SPDX-License-Identifier: BSD-2-Clause
// Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
#pragma once
enum Interrupt { INT_IRQ = 1, INT_FIRQ, INT_NMI, INT_CART };
enum InterruptSource { IS_NMI = 0, IS_PIA0_HSYNC, IS_PIA0_VSYNC, IS_PIA1_CD, IS_PIA1_CART, IS_GIME, IS_MAX };
