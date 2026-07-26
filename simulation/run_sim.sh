#!/usr/bin/env bash
# ============================================================
# Simulation entry point.
#
# Runs every testbench in this directory with Icarus Verilog and
# reports an aggregate pass/fail. Run from the repository root:
#     bash simulation/run_sim.sh
#
# SCOPE: these testbenches characterise the current RTL against
# mock models. They are not a conformance test against the
# Agilex 5 HVIO IOPLL specification.
# ============================================================
set -u

IV="iverilog -g2012"
OUT="$(mktemp -d)"
rc=0

run_one() {
    local label="$1"; shift
    local defines="$1"; shift
    echo "------------------------------------------------------------"
    echo "RUN: ${label}"
    echo "------------------------------------------------------------"
    if ! ${IV} ${defines} -o "${OUT}/${label}.vvp" "$@"; then
        echo "COMPILE FAILED: ${label}"
        rc=1
        return
    fi
    vvp "${OUT}/${label}.vvp" | tee "${OUT}/${label}.log"
    if grep -q "RESULT: FAILURES PRESENT" "${OUT}/${label}.log"; then
        rc=1
    fi
    echo ""
}

# 1. Bus master, against the real RTL.
run_one "tb_hvio_avl_master" "" \
    simulation/tb_hvio_avl_master.sv \
    rtl/hvio_avl_master.sv

# 2. Top-level sequencer, read-only build, against mocks.
run_one "tb_iopll_clean_top_arm0" "-DARM_WRITE=0" \
    simulation/tb_iopll_clean_top.sv \
    simulation/mock_iopll_harness.sv \
    rtl/iopll_clean_top.sv

# 3. Top-level sequencer, no-op write build, against mocks.
run_one "tb_iopll_clean_top_arm1" "-DARM_WRITE=1" \
    simulation/tb_iopll_clean_top.sv \
    simulation/mock_iopll_harness.sv \
    rtl/iopll_clean_top.sv

echo "============================================================"
if [ ${rc} -eq 0 ]; then
    echo "OVERALL: ALL TESTBENCHES PASSED"
else
    echo "OVERALL: FAILURES PRESENT"
fi
echo "Waveforms written to simulation/*.vcd"
echo "============================================================"
exit ${rc}
