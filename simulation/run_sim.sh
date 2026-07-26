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
#
# FAILURE REPORTING
# -----------------
# A test run is accepted only when ALL FOUR of these hold:
#   1. iverilog exited 0
#   2. vvp exited 0            (the testbenches call $fatal(1,...)
#                               on failure, which makes vvp exit
#                               non-zero; a bare $finish exits 0)
#   3. the explicit PASS marker is present in the log
#   4. no FAIL marker is present in the log
# Checking the markers as well as the exit codes catches a run
# that died early: vvp can exit 0 having printed only half the
# tests, and the missing PASS marker is what detects that.
# ============================================================
set -euo pipefail
# -e            : abort on an unhandled non-zero status
# -u            : abort on an undefined variable
# -o pipefail   : a pipeline reports the status of the FIRST failing
#                 command, not just the last.  Without it,
#                 "vvp ... | tee log" would report tee's success and
#                 a crashed simulator would be scored as a pass.

IV="iverilog -g2012"
OUT="$(mktemp -d)"
rc=0

PASS_MARKER="RESULT: ALL TESTS PASSED"

cleanup() {
    rm -rf "${OUT}"
}
trap cleanup EXIT

run_one() {
    local label="$1"; shift
    local defines="$1"; shift

    local log="${OUT}/${label}.log"
    local iv_rc=0
    local vvp_rc=0
    local failed=0

    echo "------------------------------------------------------------"
    echo "RUN: ${label}"
    echo "------------------------------------------------------------"

    # 1. compile
    ${IV} ${defines} -o "${OUT}/${label}.vvp" "$@" || iv_rc=$?
    if [ "${iv_rc}" -ne 0 ]; then
        echo "  COMPILE FAILED: ${label} (iverilog exit ${iv_rc})"
        rc=1
        echo ""
        return 0
    fi

    # 2. simulate.  pipefail makes this pipeline inherit vvp's status.
    vvp "${OUT}/${label}.vvp" 2>&1 | tee "${log}" || vvp_rc=$?

    if [ "${vvp_rc}" -ne 0 ]; then
        echo "  SIMULATOR EXIT NON-ZERO: ${label} (vvp exit ${vvp_rc})"
        failed=1
    fi

    # 3. the run must have reached its own PASS marker
    if ! grep -q "${PASS_MARKER}" "${log}"; then
        echo "  PASS MARKER MISSING: ${label} did not print \"${PASS_MARKER}\""
        failed=1
    fi

    # 4. no failure marker of any kind may appear
    if grep -q "RESULT: FAILURES PRESENT" "${log}"; then
        echo "  FAILURE MARKER PRESENT: ${label} reported failing checks"
        failed=1
    fi
    if grep -q "\[FAIL\]" "${log}"; then
        echo "  FAILED CHECKS PRESENT: ${label} printed at least one [FAIL] line"
        failed=1
    fi
    if grep -q "^FATAL:" "${log}"; then
        echo "  FATAL PRESENT: ${label} terminated via \$fatal"
        failed=1
    fi

    if [ "${failed}" -ne 0 ]; then
        rc=1
        echo "  VERDICT: ${label} FAILED"
    else
        echo "  VERDICT: ${label} passed (iverilog 0, vvp 0, PASS marker present, no FAIL marker)"
    fi
    echo ""
    return 0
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
