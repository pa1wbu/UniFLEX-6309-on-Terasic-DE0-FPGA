#!/bin/bash
# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2026 Wilko Bulte -- DE0 UniFLEX project, see LICENSE
# builds tools/reftrace from the (lightly patched) VCC HD6309 core
cd "$(dirname "$0")" && g++ -std=c++17 -O1 -w -I. hd6309.cpp reftrace.cpp -o ../reftrace
