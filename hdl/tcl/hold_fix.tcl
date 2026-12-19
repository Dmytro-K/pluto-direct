# SPDX-License-Identifier: MIT
# Hook before post-route phys_opt_design. The router of Vivado 2025 and later can silently leave
# small hold violations that phys_opt_design -hold_fix does not repair; a second route_design
# pass does (workaround from AMD support, the same as in the Maia design).
route_design
