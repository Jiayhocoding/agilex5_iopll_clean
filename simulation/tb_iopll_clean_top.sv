`timescale 1ns/1ps

// ============================================================
// tb_iopll_clean_top
//
// Exercises the control logic of the iopll_clean_top sequencer
// against MOCK models (simulation/mock_iopll_harness.sv).
//
// SCOPE WARNING
// -------------
// The IOPLL and the HVIO bus master are both mocked.  Passing
// these tests proves that the FSM transitions, timeout guards,
// error codes, read-stability gate and sticky lock diagnostics
// behave as designed.  It proves NOTHING about:
//   - whether 0x05C is really the C0 register
//   - whether the byte order is right
//   - whether one fixed address is right
//   - whether the fixed-cycle protocol is right
//   - whether the real PLL survives a write
// A parameter=1 pass here is NOT authorisation to program a board.
//
// CLOCK DISCIPLINE  (why posedge / negedge is chosen where it is)
// ---------------------------------------------------------------
// The DUT and the harness both sample on posedge clk.  Therefore:
//   * every stimulus written into the harness is driven on
//     NEGEDGE, half a cycle before it is sampled.  Driving on
//     posedge would place the write and the sample in the same
//     timestep and the outcome would depend on the simulator's
//     process ordering, not on the design.
//   * every observation of a DUT register is taken AFTER a
//     posedge, using an explicit #1, so that the non-blocking
//     update of that register has already been committed.
// Neither rule is cosmetic: the previous revision of TEST E set
// mock_error_req from the testbench and cleared it one posedge
// later, which raced against the harness sampling the same field
// on that edge.  The harness now consumes its own one-shot
// request, so that race no longer exists.
//
// Build variant is selected at compile time:
//   iverilog -DARM_WRITE=0   -> read-only build tests
//   iverilog -DARM_WRITE=1   -> no-op write build tests
// ============================================================

`ifndef ARM_WRITE
  `define ARM_WRITE 0
`endif

module tb_iopll_clean_top;

    localparam bit ARM = (`ARM_WRITE != 0);

    // FSM state encoding, in declaration order in the RTL typedef.
    localparam [3:0] S_BOOT              = 4'd0;
    localparam [3:0] S_ENABLE_START      = 4'd1;
    localparam [3:0] S_ENABLE_WAIT       = 4'd2;
    localparam [3:0] S_READ_GOLDEN_START = 4'd3;
    localparam [3:0] S_READ_GOLDEN_WAIT  = 4'd4;
    localparam [3:0] S_VERIFY_READ_START = 4'd5;
    localparam [3:0] S_VERIFY_READ_WAIT  = 4'd6;
    localparam [3:0] S_VERIFY_GOLDEN     = 4'd7;
    localparam [3:0] S_WRITE_SAME_START  = 4'd8;
    localparam [3:0] S_WRITE_SAME_WAIT   = 4'd9;
    localparam [3:0] S_READBACK_START    = 4'd10;
    localparam [3:0] S_READBACK_WAIT     = 4'd11;
    localparam [3:0] S_COMPARE           = 4'd12;
    localparam [3:0] S_COMPLETE          = 4'd13;
    localparam [3:0] S_ERROR             = 4'd14;

    // Error codes, mirroring the RTL localparams.
    localparam [2:0] E_NONE              = 3'd0;
    localparam [2:0] E_ENABLE_TIMEOUT    = 3'd1;
    localparam [2:0] E_READ_TIMEOUT      = 3'd2;
    localparam [2:0] E_WRITE_TIMEOUT     = 3'd3;
    localparam [2:0] E_READBACK_TIMEOUT  = 3'd4;
    localparam [2:0] E_READBACK_MISMATCH = 3'd5;
    localparam [2:0] E_READ_UNSTABLE     = 3'd6;
    localparam [2:0] E_BUS_PROTOCOL      = 3'd7;

    // Mirrors the RTL localparam of the same name.
    localparam [11:0] TIMEOUT_LIMIT = 12'd4095;

    integer pass_count = 0;
    integer fail_count = 0;

    // ------------------------------------------------------------
    // check() is this testbench's assertion primitive: a condition
    // that must hold at the moment it is evaluated.  A failure is
    // recorded with the expected value, the actual value and the
    // simulation time, and the run is failed at the end via $fatal
    // so that the shell sees a non-zero exit status.
    //
    // KNOWN LIMITATION - failure COUNT, not failure DETECTION
    // ------------------------------------------------------------
    // fail_count is a plain variable incremented from more than one
    // process: the main stimulus thread and the always @(posedge)
    // monitors below.  If two of those report a failure at the same
    // simulation time, the reported total can be lower than the
    // number of things that actually went wrong.
    //
    // This is a reporting-accuracy limit only.  It cannot turn a
    // failing run into a passing one: any single failure still
    // leaves fail_count non-zero, which still takes the $fatal path,
    // which still makes vvp exit non-zero.  The PASS/FAIL verdict is
    // therefore unaffected, and the run is not made to look clean.
    // Left unrefactored on purpose; fixing it would mean serialising
    // the reporters for no verdict benefit.
    // ------------------------------------------------------------
    task automatic check(
        input string test_name,
        input string what,
        input logic  condition,
        input string expected_s,
        input string actual_s
    );
        begin
            if (condition) begin
                pass_count = pass_count + 1;
                $display("  [PASS] %s : %s", test_name, what);
            end
            else begin
                fail_count = fail_count + 1;
                $display("  [FAIL] %s : %s", test_name, what);
                $display("         expected = %s", expected_s);
                $display("         actual   = %s", actual_s);
                $display("         time     = %0t", $time);
            end
        end
    endtask

    logic clk = 1'b0;
    always #10 clk = ~clk;   // 50 MHz

    iopll_clean_top #(
        .ENABLE_C0_NOOP_WRITE (ARM)
    ) dut (
        .CLOCK_50 (clk)
    );

    // ============================================================
    // GLOBAL MONITORS
    //
    // These run for the whole simulation, across every test, and
    // are never cleared.  They are the standing guarantees of the
    // build, as opposed to the per-test checks below.
    // ============================================================

    integer c0_write_violations   = 0;
    integer cmd_start_after_error = 0;
    integer monitor_cycles        = 0;

    // ------------------------------------------------------------
    // Independent avl_done pulse monitor
    //
    // This counts pulses on the DUT's own avl_done input, not on
    // anything inside the harness.  It exists so that the late-done
    // tests can PROVE a done pulse was delivered, instead of
    // inferring it from the fact that the harness was told to
    // release a stalled transaction.  Without it, a late-done test
    // that silently delivered no done at all would still pass every
    // "FSM stayed in SEQ_ERROR" check, for the wrong reason.
    //
    // The harness registers done on a posedge and clears it on the
    // next one, so sampling once per posedge after #1 yields exactly
    // one count per pulse.
    // ------------------------------------------------------------
    integer avl_done_pulses = 0;

    always @(posedge clk) begin
        #1;
        if (dut.avl_done === 1'b1) begin
            avl_done_pulses = avl_done_pulses + 1;
        end
    end

    always @(posedge clk) begin
        #1;
        monitor_cycles = monitor_cycles + 1;

        // ---- parameter=0: address 0x05C must never be written ----
        //
        // Two independent conditions are watched, because a write
        // could in principle be set up on the command interface and
        // never issued, or issued without the command interface
        // showing it.  Neither is permitted.
        //
        // The enable write to 0x010 is untouched by this monitor:
        // only address 0x05C trips it.
        if (!ARM) begin
            if (dut.cmd_write === 1'b1 && dut.cmd_address === 9'h05C) begin
                if (c0_write_violations == 0) begin
                    fail_count = fail_count + 1;
                    $display("  [FAIL] GLOBAL : forbidden C0 write SET UP on the command interface");
                    $display("         expected = cmd_write=1 with cmd_address=0x05C never occurs");
                    $display("         actual   = cmd_write=1, cmd_address=0x%03h, seq_state=%0d",
                             dut.cmd_address, dut.seq_state);
                    $display("         time     = %0t", $time);
                end
                c0_write_violations = c0_write_violations + 1;
            end

            if (dut.u_hvio_avl_master.core_avl_write === 1'b1 &&
                dut.u_hvio_avl_master.core_avl_address === 9'h05C) begin
                if (c0_write_violations == 0) begin
                    fail_count = fail_count + 1;
                    $display("  [FAIL] GLOBAL : forbidden C0 write ISSUED on the bus");
                    $display("         expected = core_avl_write=1 with address 0x05C never occurs");
                    $display("         actual   = core_avl_write=1, address=0x%03h, seq_state=%0d",
                             dut.u_hvio_avl_master.core_avl_address, dut.seq_state);
                    $display("         time     = %0t", $time);
                end
                c0_write_violations = c0_write_violations + 1;
            end
        end

        // ---- no new transaction may be launched from SEQ_ERROR ----
        if (dut.seq_state === S_ERROR && dut.cmd_start === 1'b1) begin
            cmd_start_after_error = cmd_start_after_error + 1;
        end
    end

    // ============================================================
    // HARNESS CONTROL
    // Every task below drives the harness on negedge.
    // ============================================================

    task automatic harness_reset;
        begin
            @(negedge clk);
            dut.u_reset_release_core.mock_ninit_done = 1'b1;
            dut.u_iopll_core.mock_locked             = 1'b0;
            dut.u_hvio_avl_master.mock_stall         = 1'b0;
            dut.u_hvio_avl_master.mock_error_req     = 1'b0;
            dut.u_hvio_avl_master.mock_latency       = 15;
            dut.u_hvio_avl_master.wr_count_05c       = 0;
            dut.u_hvio_avl_master.cmd_count          = 0;
            dut.u_hvio_avl_master.cmd_starts         = 0;
            dut.u_hvio_avl_master.cmd_rejected       = 0;
            repeat (4) @(posedge clk);
            @(negedge clk);
            dut.u_reset_release_core.mock_ninit_done = 1'b0;
            repeat (4) @(posedge clk);
            #1;
        end
    endtask

    task automatic set_reads(
        input logic [31:0] r0,
        input logic [31:0] r1,
        input logic [31:0] r2
    );
        integer k;
        begin
            @(negedge clk);
            dut.u_hvio_avl_master.mock_rdata_q[0] = r0;
            dut.u_hvio_avl_master.mock_rdata_q[1] = r1;
            dut.u_hvio_avl_master.mock_rdata_q[2] = r2;
            // Entries beyond the third are only reached if a test
            // restarts a sequence without a reset; hold the last
            // value so such a run stays deterministic.
            for (k = 3; k < 8; k = k + 1)
                dut.u_hvio_avl_master.mock_rdata_q[k] = r2;
        end
    endtask

    task automatic set_reads_all(input logic [31:0] v);
        begin
            set_reads(v, v, v);
        end
    endtask

    task automatic go_locked;
        begin
            @(negedge clk);
            dut.u_iopll_core.mock_locked = 1'b1;
        end
    endtask

    task automatic set_stall(input logic v);
        begin
            @(negedge clk);
            dut.u_hvio_avl_master.mock_stall = v;
        end
    endtask

    // Advance until the FSM reaches `st`.  Only reports on failure,
    // so that the pass count reflects deliberate assertions rather
    // than every intermediate transition.
    task automatic wait_state(
        input string  tname,
        input [3:0]   st,
        input string  sname,
        input integer max_cycles
    );
        integer n;
        begin
            n = 0;
            while (dut.seq_state !== st && n < max_cycles) begin
                @(posedge clk);
                #1;
                n = n + 1;
            end
            if (dut.seq_state !== st) begin
                fail_count = fail_count + 1;
                $display("  [FAIL] %s : never reached %s", tname, sname);
                $display("         expected = %s", sname);
                $display("         actual   = state %0d after %0d cycles", dut.seq_state, n);
                $display("         time     = %0t", $time);
            end
        end
    endtask

    // Run until the FSM settles or the guard expires.
    task automatic run_until_settled(input integer max_cycles);
        integer n;
        begin
            n = 0;
            while (n < max_cycles &&
                   dut.seq_state !== S_COMPLETE &&
                   dut.seq_state !== S_ERROR) begin
                @(posedge clk);
                n = n + 1;
            end
            #1;
        end
    endtask

    // Bring the FSM to WAIT state `st` and hold its transaction
    // there indefinitely, so the state can be probed for as long as
    // the test needs.  The 20 stalled cycles put the harness
    // transaction counter past mock_latency, which is what allows
    // done_at_timeout_value() to place done on an exact edge.
    task automatic arm_wait_state(
        input string test_name,
        input [3:0]  st,
        input string sname
    );
        begin
            harness_reset();
            set_reads_all(32'h0080_0D01);
            go_locked();
            wait_state(test_name, st, sname, 4000);
            set_stall(1'b1);
            repeat (20) @(posedge clk);
            #1;
        end
    endtask

    // ============================================================
    // BOUNDARY INJECTION HELPERS
    // ============================================================

    // Place avl_done on exactly the posedge at which the FSM reads
    // timeout_counter == tval.
    //
    // Sequencing, and why each edge is the one it is:
    //   negedge : clear mock_stall.  The harness samples controls on
    //             posedge, so the clear is stable before it is seen.
    //   posedge N : the harness registers done=1.  done is therefore
    //             high across the interval (N, N+1].
    //   negedge between N and N+1 : force timeout_counter.  Forcing
    //             any earlier would let the FSM read the forced
    //             value on edge N, while done was still low, and it
    //             would take the timeout branch before the boundary
    //             case could be observed at all.
    //   posedge N+1 : the FSM samples done=1 together with the
    //             forced counter value.  This is the edge under test.
    // Static, module-level: Icarus rejects an automatically
    // allocated task argument as the right-hand side of a
    // procedural force, so the value is staged here first.
    logic [11:0] forced_timeout_value;

    task automatic done_at_timeout_value(input [11:0] tval);
        begin
            @(negedge clk);
            dut.u_hvio_avl_master.mock_stall = 1'b0;

            @(posedge clk);              // N   : harness registers done

            @(negedge clk);              // between N and N+1
            forced_timeout_value = tval;
            force dut.timeout_counter = forced_timeout_value;

            @(posedge clk);              // N+1 : FSM sees done AND tval
            #1;
            release dut.timeout_counter;
        end
    endtask

    // PRIORITY BOUNDARY INJECTION - not a natural counter timeout.
    //
    // Forces the shared timeout counter to one below the limit and
    // lets the design take the last two steps itself.  What this
    // establishes is exactly one thing: that the comparison against
    // TIMEOUT_LIMIT, and the branch it selects, behave correctly at
    // the boundary.
    //
    // What it does NOT establish, and must never be described as:
    //   - that timeout_counter can count from 0 to TIMEOUT_LIMIT
    //     unaided
    //   - that the timeout is really 4096 cycles long in a build
    //     that nobody forced
    // Only TEST C provides that evidence, by running the counter its
    // full natural length with no force anywhere.
    task automatic inject_counter_to_limit_and_timeout;
        begin
            @(negedge clk);
            force dut.timeout_counter = TIMEOUT_LIMIT - 12'd1;
            @(posedge clk);
            #1;
            release dut.timeout_counter;   // counter now holds LIMIT-1
            @(posedge clk);
            #1;                            // counter -> LIMIT
            @(posedge clk);
            #1;                            // FSM sees LIMIT with !done
        end
    endtask

    // One-shot bus error.  The harness consumes the request itself,
    // so exactly one avl_error cycle is produced.
    task automatic inject_bus_error;
        begin
            @(negedge clk);
            dut.u_hvio_avl_master.mock_error_req = 1'b1;
            @(posedge clk);       // harness registers error=1
            @(posedge clk);       // FSM samples it
            #1;
        end
    endtask

    // Present avl_done and avl_error on the SAME clock.  Both are
    // registered by the harness on the same posedge, so the FSM
    // sees both asserted on the following edge.
    task automatic inject_done_and_error_together;
        begin
            @(negedge clk);
            dut.u_hvio_avl_master.mock_stall     = 1'b0;
            dut.u_hvio_avl_master.mock_error_req = 1'b1;
            @(posedge clk);       // harness registers done=1 and error=1
            @(posedge clk);       // FSM samples both
            #1;
        end
    endtask

    // ------------------------------------------------------------
    // Late done after the timeout has already latched an error.
    //
    // Precondition: the FSM is in SEQ_ERROR because a timeout fired,
    // and the harness is still holding the transaction that timed
    // out.  Clearing the hold retires that transaction and produces
    // a genuine, late avl_done pulse.
    //
    // Every obligation is asserted explicitly.  In particular the
    // arrival of the pulse is PROVEN by the independent
    // avl_done_pulses monitor rather than assumed from the fact that
    // the harness was told to release: if no done were delivered,
    // every "still in SEQ_ERROR" check would pass vacuously, and the
    // test would be asserting nothing at all.
    // ------------------------------------------------------------
    task automatic late_done_after_error(
        input string test_name,
        input string sname,
        input [2:0]  expected_code
    );
        integer done_before;
        integer cmd_before;
        begin
            done_before = avl_done_pulses;
            cmd_before  = dut.u_hvio_avl_master.cmd_count;

            set_stall(1'b0);
            repeat (5) @(posedge clk);
            #1;

            check(test_name,
                  $sformatf("%s: a late avl_done pulse was actually delivered", sname),
                  avl_done_pulses === done_before + 1,
                  $sformatf("exactly 1 new done pulse (total %0d)", done_before + 1),
                  $sformatf("%0d new pulses (total %0d)",
                            avl_done_pulses - done_before, avl_done_pulses));

            check(test_name,
                  $sformatf("%s: late done did NOT move the FSM out of SEQ_ERROR", sname),
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));

            check(test_name,
                  $sformatf("%s: late done did NOT change error_code", sname),
                  dut.error_code === expected_code,
                  $sformatf("%0d (unchanged)", expected_code),
                  $sformatf("%0d", dut.error_code));

            check(test_name,
                  $sformatf("%s: late done did NOT set sequence_complete", sname),
                  dut.sequence_complete === 1'b0, "0",
                  $sformatf("%b", dut.sequence_complete));

            check(test_name,
                  $sformatf("%s: sequence_error still asserted after late done", sname),
                  dut.sequence_error === 1'b1, "1",
                  $sformatf("%b", dut.sequence_error));

            check(test_name,
                  $sformatf("%s: late done issued no new command", sname),
                  dut.u_hvio_avl_master.cmd_count === cmd_before,
                  $sformatf("%0d (unchanged)", cmd_before),
                  $sformatf("%0d", dut.u_hvio_avl_master.cmd_count));

            // Hold the observation open well past the pulse.
            repeat (100) @(posedge clk);
            #1;

            check(test_name,
                  $sformatf("%s: no further done pulse in the next 100 cycles", sname),
                  avl_done_pulses === done_before + 1,
                  $sformatf("still %0d", done_before + 1),
                  $sformatf("%0d", avl_done_pulses));

            check(test_name,
                  $sformatf("%s: still in SEQ_ERROR 100 cycles after late done", sname),
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));

            check(test_name,
                  $sformatf("%s: still no new command 100 cycles after late done", sname),
                  dut.u_hvio_avl_master.cmd_count === cmd_before,
                  $sformatf("%0d (unchanged)", cmd_before),
                  $sformatf("%0d", dut.u_hvio_avl_master.cmd_count));
        end
    endtask

    // Assert reset while the FSM sits in a WAIT state, verify every
    // reset obligation, then release.  No second reset is applied:
    // the caller must be able to run a full sequence immediately.
    task automatic reset_in_wait(
        input string test_name,
        input [3:0]  st,
        input string sname
    );
        begin
            @(negedge clk);
            // Release the transaction hold at the same time, so that
            // the post-reset sequence can complete unaided.
            dut.u_hvio_avl_master.mock_stall         = 1'b0;
            dut.u_reset_release_core.mock_ninit_done = 1'b1;
            #1;

            check(test_name, $sformatf("%s: reset returns FSM to SEQ_BOOT", sname),
                  dut.seq_state === S_BOOT, "SEQ_BOOT (0)",
                  $sformatf("%0d", dut.seq_state));
            check(test_name, $sformatf("%s: reset clears sequence_complete", sname),
                  dut.sequence_complete === 1'b0, "0",
                  $sformatf("%b", dut.sequence_complete));
            check(test_name, $sformatf("%s: reset clears sequence_error", sname),
                  dut.sequence_error === 1'b0, "0",
                  $sformatf("%b", dut.sequence_error));
            check(test_name, $sformatf("%s: reset clears error_code", sname),
                  dut.error_code === E_NONE, "0",
                  $sformatf("%0d", dut.error_code));
            check(test_name, $sformatf("%s: reset clears register_enable_done", sname),
                  dut.register_enable_done === 1'b0, "0",
                  $sformatf("%b", dut.register_enable_done));
            check(test_name, $sformatf("%s: reset clears read_stable", sname),
                  dut.read_stable === 1'b0, "0",
                  $sformatf("%b", dut.read_stable));
            check(test_name, $sformatf("%s: reset clears cmd_start", sname),
                  dut.cmd_start === 1'b0, "0",
                  $sformatf("%b", dut.cmd_start));
            // Sticky lock diagnostics are defined by the RTL as
            // cleared by master_rst_n and by nothing else.
            check(test_name, $sformatf("%s: reset clears sticky lock_lost", sname),
                  dut.lock_lost === 1'b0, "0",
                  $sformatf("%b", dut.lock_lost));
            check(test_name, $sformatf("%s: reset clears sticky lock_ever_seen", sname),
                  dut.lock_ever_seen === 1'b0, "0",
                  $sformatf("%b", dut.lock_ever_seen));

            @(negedge clk);
            dut.u_reset_release_core.mock_ninit_done = 1'b0;
            repeat (4) @(posedge clk);
            #1;
        end
    endtask

    // ============================================================
    // COMMAND SCOREBOARD
    //
    // A scoreboard is a record of the transactions the design was
    // expected to issue, compared against the transactions the
    // harness actually observed: count, order, direction, address
    // and payload.  It checks that the sequencer emits the command
    // stream the current specification calls for.  It says nothing
    // about whether 0x010, 0x05C or the byte protocol are the
    // officially correct definitions.
    // ============================================================

    task automatic expect_cmd(
        input string  test_name,
        input integer idx,
        input logic   exp_write,
        input [8:0]   exp_addr,
        input [31:0]  exp_data,
        input logic   check_data
    );
        begin
            check(test_name,
                  $sformatf("cmd[%0d] direction is %0s", idx, exp_write ? "WRITE" : "READ"),
                  dut.u_hvio_avl_master.cmd_log_write[idx] === exp_write,
                  exp_write ? "write" : "read",
                  dut.u_hvio_avl_master.cmd_log_write[idx] ? "write" : "read");

            check(test_name,
                  $sformatf("cmd[%0d] address is 0x%03h", idx, exp_addr),
                  dut.u_hvio_avl_master.cmd_log_addr[idx] === exp_addr,
                  $sformatf("0x%03h", exp_addr),
                  $sformatf("0x%03h", dut.u_hvio_avl_master.cmd_log_addr[idx]));

            if (check_data) begin
                check(test_name,
                      $sformatf("cmd[%0d] payload is 32'h%08h", idx, exp_data),
                      dut.u_hvio_avl_master.cmd_log_data[idx] === exp_data,
                      $sformatf("32'h%08h", exp_data),
                      $sformatf("32'h%08h", dut.u_hvio_avl_master.cmd_log_data[idx]));
            end
        end
    endtask

    task automatic check_cmd_accounting(
        input string  test_name,
        input integer exp_count
    );
        begin
            check(test_name, $sformatf("scoreboard: exactly %0d commands issued", exp_count),
                  dut.u_hvio_avl_master.cmd_count === exp_count,
                  $sformatf("%0d", exp_count),
                  $sformatf("%0d", dut.u_hvio_avl_master.cmd_count));
            check(test_name, "scoreboard: every cmd_start was accepted exactly once",
                  dut.u_hvio_avl_master.cmd_starts === dut.u_hvio_avl_master.cmd_count,
                  $sformatf("cmd_starts == cmd_count == %0d", exp_count),
                  $sformatf("cmd_starts=%0d, cmd_count=%0d",
                            dut.u_hvio_avl_master.cmd_starts,
                            dut.u_hvio_avl_master.cmd_count));
            check(test_name, "scoreboard: no command offered while master was busy",
                  dut.u_hvio_avl_master.cmd_rejected === 0, "0",
                  $sformatf("%0d", dut.u_hvio_avl_master.cmd_rejected));
        end
    endtask

    integer i;

    initial begin
        // Separate waveform per build variant so the two runs do
        // not overwrite each other.
        if (ARM) $dumpfile("simulation/waves_iopll_clean_top_arm1.vcd");
        else     $dumpfile("simulation/waves_iopll_clean_top_arm0.vcd");
        $dumpvars(0, tb_iopll_clean_top);

        $display("============================================================");
        $display("tb_iopll_clean_top   ENABLE_C0_NOOP_WRITE = %0d", ARM);
        $display("  MOCK models only. Not a hardware correctness proof.");
        $display("============================================================");

        if (!ARM) begin

            // ==============================================
            // TEST A : normal read-only flow
            // ==============================================
            $display("");
            $display("TEST A : normal read-only flow, both reads 32'h00800D01");
            harness_reset();
            set_reads(32'h0080_0D01, 32'h0080_0D01, 32'h0000_0000);
            go_locked();
            run_until_settled(2000);

            check("TESTA", "sequence_complete = 1",
                  dut.sequence_complete === 1'b1, "1",
                  $sformatf("%b", dut.sequence_complete));
            check("TESTA", "sequence_error = 0",
                  dut.sequence_error === 1'b0, "0",
                  $sformatf("%b", dut.sequence_error));
            check("TESTA", "error_code = 0",
                  dut.error_code === E_NONE, "0",
                  $sformatf("%0d", dut.error_code));
            check("TESTA", "read_stable = 1",
                  dut.read_stable === 1'b1, "1",
                  $sformatf("%b", dut.read_stable));
            check("TESTA", "golden_c0_value = 32'h00800D01",
                  dut.golden_c0_value === 32'h0080_0D01, "32'h00800D01",
                  $sformatf("32'h%08h", dut.golden_c0_value));
            check("TESTA", "verify_c0_value = 32'h00800D01",
                  dut.verify_c0_value === 32'h0080_0D01, "32'h00800D01",
                  $sformatf("32'h%08h", dut.verify_c0_value));
            check("TESTA", "register_enable_done = 1",
                  dut.register_enable_done === 1'b1, "1",
                  $sformatf("%b", dut.register_enable_done));
            check("TESTA", "NO write to address 0x05C occurred",
                  dut.u_hvio_avl_master.wr_count_05c === 0, "0 writes to 0x05C",
                  $sformatf("%0d writes", dut.u_hvio_avl_master.wr_count_05c));
            check("TESTA", "write_was_armed = 0",
                  dut.write_was_armed === 1'b0, "0",
                  $sformatf("%b", dut.write_was_armed));

            // ---- command scoreboard for the read-only build ----
            $display("  scoreboard: expected stream is W 0x010=1, R 0x05C, R 0x05C");
            check_cmd_accounting("TESTA", 3);
            expect_cmd("TESTA", 0, 1'b1, 9'h010, 32'h0000_0001, 1'b1);
            expect_cmd("TESTA", 1, 1'b0, 9'h05C, 32'h0000_0000, 1'b0);
            expect_cmd("TESTA", 2, 1'b0, 9'h05C, 32'h0000_0000, 1'b0);

            // Keep watching well past COMPLETE.  The global monitor
            // above is live for every one of these cycles.
            repeat (200) @(posedge clk);
            #1;
            check("TESTA", "no further command issued in 200 cycles after COMPLETE",
                  dut.u_hvio_avl_master.cmd_count === 3, "3",
                  $sformatf("%0d", dut.u_hvio_avl_master.cmd_count));
            check("TESTA", "still no 0x05C write 200 cycles after COMPLETE",
                  c0_write_violations === 0, "0 violations",
                  $sformatf("%0d", c0_write_violations));

            // ==============================================
            // TEST B : two reads disagree
            // ==============================================
            $display("");
            $display("TEST B : read instability, second read differs");
            harness_reset();
            set_reads(32'h0080_0D01, 32'h0080_0D02, 32'h0000_0000);
            go_locked();
            run_until_settled(2000);

            check("TESTB", "sequence_error = 1",
                  dut.sequence_error === 1'b1, "1",
                  $sformatf("%b", dut.sequence_error));
            check("TESTB", "error_code = 6 (read instability)",
                  dut.error_code === E_READ_UNSTABLE, "6",
                  $sformatf("%0d", dut.error_code));
            check("TESTB", "FSM stopped in SEQ_ERROR",
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));
            check("TESTB", "did NOT enter C0 write state",
                  dut.u_hvio_avl_master.wr_count_05c === 0, "0 writes to 0x05C",
                  $sformatf("%0d writes", dut.u_hvio_avl_master.wr_count_05c));
            check("TESTB", "read_stable stayed 0",
                  dut.read_stable === 1'b0, "0",
                  $sformatf("%b", dut.read_stable));

            repeat (200) @(posedge clk);
            #1;
            check("TESTB", "no command issued in 200 cycles after SEQ_ERROR",
                  dut.u_hvio_avl_master.cmd_count === 3, "3 (unchanged)",
                  $sformatf("%0d", dut.u_hvio_avl_master.cmd_count));

            // ==============================================
            // TEST C : NATURAL COUNTER TIMEOUT
            //
            // The only test in this file that lets timeout_counter
            // count from 0 to TIMEOUT_LIMIT entirely on its own.
            // Nothing is forced anywhere in this test.  It is the
            // sole evidence that the counter really can reach the
            // limit unaided; every other timeout test injects the
            // counter value and proves only branch priority.
            // ==============================================
            $display("");
            $display("TEST C : NATURAL counter timeout, enable transaction never completes");
            $display("  timeout_counter counts 0 -> %0d unaided, no force anywhere", TIMEOUT_LIMIT);
            harness_reset();
            set_reads_all(32'h0080_0D01);
            set_stall(1'b1);
            go_locked();
            run_until_settled(6000);

            check("TESTC", "natural timeout: error_code = 1 (enable timeout)",
                  dut.error_code === E_ENABLE_TIMEOUT, "1",
                  $sformatf("%0d", dut.error_code));
            check("TESTC", "natural timeout: sequence_error = 1",
                  dut.sequence_error === 1'b1, "1",
                  $sformatf("%b", dut.sequence_error));
            check("TESTC", "natural timeout: FSM in SEQ_ERROR",
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));
            check("TESTC", "natural timeout: counter reached TIMEOUT_LIMIT with no force applied",
                  dut.timeout_counter === TIMEOUT_LIMIT,
                  $sformatf("%0d", TIMEOUT_LIMIT),
                  $sformatf("%0d", dut.timeout_counter));

            // ==============================================
            // TEST D : initial read timeout, INJECTED counter
            //
            // The counter is forced to the boundary rather than
            // counted out.  This checks that SEQ_READ_GOLDEN_WAIT
            // selects the timeout branch and latches error_code 2.
            // It is NOT a 4096-cycle natural timeout; only TEST C is.
            // ==============================================
            $display("");
            $display("TEST D : enable succeeds, first read never completes");
            $display("  INJECTED counter boundary, not a natural 4096-cycle count");
            arm_wait_state("TESTD", S_READ_GOLDEN_WAIT, "SEQ_READ_GOLDEN_WAIT");

            check("TESTD", "register_enable_done = 1 before the stall",
                  dut.register_enable_done === 1'b1, "1",
                  $sformatf("%b", dut.register_enable_done));

            inject_counter_to_limit_and_timeout();

            check("TESTD", "injected boundary: error_code = 2 (initial C0 read timeout)",
                  dut.error_code === E_READ_TIMEOUT, "2",
                  $sformatf("%0d", dut.error_code));
            check("TESTD", "injected boundary: FSM in SEQ_ERROR",
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));

            // ==============================================
            // TEST E : bus protocol error
            // ==============================================
            $display("");
            $display("TEST E : avl_error injected mid-sequence");
            arm_wait_state("TESTE", S_ENABLE_WAIT, "SEQ_ENABLE_WAIT");
            inject_bus_error();

            check("TESTE", "error_code = 7 (bus protocol error)",
                  dut.error_code === E_BUS_PROTOCOL, "7",
                  $sformatf("%0d", dut.error_code));
            check("TESTE", "sequence_error = 1",
                  dut.sequence_error === 1'b1, "1",
                  $sformatf("%b", dut.sequence_error));
            check("TESTE", "FSM latched in SEQ_ERROR",
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));

            repeat (200) @(posedge clk);
            #1;
            check("TESTE", "SEQ_ERROR is sticky, does not self-continue",
                  dut.seq_state === S_ERROR, "still SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));
            check("TESTE", "error_code held after 200 further cycles",
                  dut.error_code === E_BUS_PROTOCOL, "7",
                  $sformatf("%0d", dut.error_code));

            // ==============================================
            // TEST F : sticky lock diagnostics
            // ==============================================
            $display("");
            $display("TEST F : lock_ever_seen / lock_lost sticky behaviour");

            // F1 : never locked
            harness_reset();
            set_reads_all(32'h0080_0D01);
            repeat (100) @(posedge clk);
            #1;
            check("TESTF", "never locked -> lock_ever_seen = 0",
                  dut.lock_ever_seen === 1'b0, "0",
                  $sformatf("%b", dut.lock_ever_seen));
            check("TESTF", "never locked -> lock_lost = 0",
                  dut.lock_lost === 1'b0, "0",
                  $sformatf("%b", dut.lock_lost));

            // F2 : lock then lose lock
            go_locked();
            repeat (20) @(posedge clk);
            #1;
            check("TESTF", "after lock -> lock_ever_seen = 1",
                  dut.lock_ever_seen === 1'b1, "1",
                  $sformatf("%b", dut.lock_ever_seen));
            check("TESTF", "while locked -> lock_lost still 0",
                  dut.lock_lost === 1'b0, "0",
                  $sformatf("%b", dut.lock_lost));

            @(negedge clk);
            dut.u_iopll_core.mock_locked = 1'b0;
            repeat (20) @(posedge clk);
            #1;
            check("TESTF", "after losing lock -> lock_lost = 1",
                  dut.lock_lost === 1'b1, "1",
                  $sformatf("%b", dut.lock_lost));

            // F3 : lock recovers, lock_lost must stay set
            @(negedge clk);
            dut.u_iopll_core.mock_locked = 1'b1;
            repeat (50) @(posedge clk);
            #1;
            check("TESTF", "lock restored -> lock_lost REMAINS 1",
                  dut.lock_lost === 1'b1, "1 (sticky until reset)",
                  $sformatf("%b", dut.lock_lost));
            check("TESTF", "lock_ever_seen remains 1",
                  dut.lock_ever_seen === 1'b1, "1",
                  $sformatf("%b", dut.lock_ever_seen));

            // F4 : reset clears both
            harness_reset();
            #1;
            check("TESTF", "reset clears lock_lost",
                  dut.lock_lost === 1'b0, "0",
                  $sformatf("%b", dut.lock_lost));
            check("TESTF", "reset clears lock_ever_seen",
                  dut.lock_ever_seen === 1'b0, "0",
                  $sformatf("%b", dut.lock_ever_seen));

            // ==============================================
            // TEST K : timeout boundary, three cases per state
            // ==============================================
            $display("");
            $display("TEST K : PRIORITY BOUNDARY INJECTION at TIMEOUT_LIMIT = %0d", TIMEOUT_LIMIT);
            $display("  timeout_counter is FORCED to the boundary. This verifies which");
            $display("  branch wins, not that the counter can count there by itself.");
            $display("  K1 done one cycle before the limit  -> must succeed");
            $display("  K2 done on the same cycle as the limit");
            $display("  K3 done one cycle after SEQ_ERROR   -> must stay in error");

            // ---- K1/K2 on SEQ_ENABLE_WAIT ----
            arm_wait_state("TESTK", S_ENABLE_WAIT, "SEQ_ENABLE_WAIT");
            done_at_timeout_value(TIMEOUT_LIMIT - 12'd1);
            check("TESTK", "ENABLE_WAIT: done at limit-1 completes the transaction",
                  dut.seq_state === S_READ_GOLDEN_START, "SEQ_READ_GOLDEN_START (3)",
                  $sformatf("%0d", dut.seq_state));
            check("TESTK", "ENABLE_WAIT: done at limit-1 sets register_enable_done",
                  dut.register_enable_done === 1'b1, "1",
                  $sformatf("%b", dut.register_enable_done));
            check("TESTK", "ENABLE_WAIT: done at limit-1 raises no error",
                  dut.sequence_error === 1'b0, "0",
                  $sformatf("%b", dut.sequence_error));

            arm_wait_state("TESTK", S_ENABLE_WAIT, "SEQ_ENABLE_WAIT");
            done_at_timeout_value(TIMEOUT_LIMIT);
            // rtl/iopll_clean_top.sv:384-393 evaluates `if (avl_done)`
            // before the timeout comparison, so done wins a tie.  This
            // records the RTL's actual priority; it is not a claim
            // that a tie is what real hardware would produce.
            check("TESTK", "ENABLE_WAIT: done on the limit cycle wins over timeout",
                  dut.seq_state === S_READ_GOLDEN_START, "SEQ_READ_GOLDEN_START (3)",
                  $sformatf("%0d", dut.seq_state));
            check("TESTK", "ENABLE_WAIT: done on the limit cycle leaves error_code = 0",
                  dut.error_code === E_NONE, "0",
                  $sformatf("%0d", dut.error_code));

            // ---- K3 : done arriving after the error is latched ----
            arm_wait_state("TESTK", S_ENABLE_WAIT, "SEQ_ENABLE_WAIT");
            inject_counter_to_limit_and_timeout();
            check("TESTK", "ENABLE_WAIT: injected boundary latched error_code 1",
                  dut.error_code === E_ENABLE_TIMEOUT, "1",
                  $sformatf("%0d", dut.error_code));
            late_done_after_error("TESTK", "ENABLE_WAIT", E_ENABLE_TIMEOUT);

            // ---- K1/K2/K3 on SEQ_READ_GOLDEN_WAIT ----
            arm_wait_state("TESTK", S_READ_GOLDEN_WAIT, "SEQ_READ_GOLDEN_WAIT");
            done_at_timeout_value(TIMEOUT_LIMIT - 12'd1);
            check("TESTK", "READ_GOLDEN_WAIT: done at limit-1 completes the read",
                  dut.seq_state === S_VERIFY_READ_START, "SEQ_VERIFY_READ_START (5)",
                  $sformatf("%0d", dut.seq_state));

            arm_wait_state("TESTK", S_READ_GOLDEN_WAIT, "SEQ_READ_GOLDEN_WAIT");
            done_at_timeout_value(TIMEOUT_LIMIT);
            check("TESTK", "READ_GOLDEN_WAIT: done on the limit cycle wins over timeout",
                  dut.seq_state === S_VERIFY_READ_START, "SEQ_VERIFY_READ_START (5)",
                  $sformatf("%0d", dut.seq_state));

            arm_wait_state("TESTK", S_READ_GOLDEN_WAIT, "SEQ_READ_GOLDEN_WAIT");
            inject_counter_to_limit_and_timeout();
            late_done_after_error("TESTK", "READ_GOLDEN_WAIT", E_READ_TIMEOUT);

            // ---- K1/K2/K3 on SEQ_VERIFY_READ_WAIT ----
            arm_wait_state("TESTK", S_VERIFY_READ_WAIT, "SEQ_VERIFY_READ_WAIT");
            done_at_timeout_value(TIMEOUT_LIMIT - 12'd1);
            check("TESTK", "VERIFY_READ_WAIT: done at limit-1 completes the read",
                  dut.seq_state === S_VERIFY_GOLDEN, "SEQ_VERIFY_GOLDEN (7)",
                  $sformatf("%0d", dut.seq_state));

            arm_wait_state("TESTK", S_VERIFY_READ_WAIT, "SEQ_VERIFY_READ_WAIT");
            done_at_timeout_value(TIMEOUT_LIMIT);
            check("TESTK", "VERIFY_READ_WAIT: done on the limit cycle wins over timeout",
                  dut.seq_state === S_VERIFY_GOLDEN, "SEQ_VERIFY_GOLDEN (7)",
                  $sformatf("%0d", dut.seq_state));

            arm_wait_state("TESTK", S_VERIFY_READ_WAIT, "SEQ_VERIFY_READ_WAIT");
            inject_counter_to_limit_and_timeout();
            late_done_after_error("TESTK", "VERIFY_READ_WAIT", E_READ_TIMEOUT);

            // ==============================================
            // TEST L : avl_done and avl_error on the same cycle
            // ==============================================
            $display("");
            $display("TEST L : avl_done = 1 and avl_error = 1 on the same cycle");
            $display("  records the CURRENT RTL priority; it is not a claim");
            $display("  that real HVIO hardware ever produces both together");

            arm_wait_state("TESTL", S_ENABLE_WAIT, "SEQ_ENABLE_WAIT");
            inject_done_and_error_together();

            // rtl/iopll_clean_top.sv:345-351 tests avl_error outside
            // and above the state case, so error wins the tie.
            check("TESTL", "error wins: error_code = 7",
                  dut.error_code === E_BUS_PROTOCOL, "7",
                  $sformatf("%0d", dut.error_code));
            check("TESTL", "error wins: FSM is in SEQ_ERROR",
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));
            check("TESTL", "error wins: the transaction did NOT complete",
                  dut.register_enable_done === 1'b0, "0",
                  $sformatf("%b", dut.register_enable_done));
            check("TESTL", "sequence_error is set",
                  dut.sequence_error === 1'b1, "1",
                  $sformatf("%b", dut.sequence_error));

            i = dut.u_hvio_avl_master.cmd_count;
            repeat (200) @(posedge clk);
            #1;
            check("TESTL", "sequence_error still set after 200 cycles",
                  dut.sequence_error === 1'b1, "1",
                  $sformatf("%b", dut.sequence_error));
            check("TESTL", "no new command issued after the tie",
                  dut.u_hvio_avl_master.cmd_count === i,
                  $sformatf("%0d (unchanged)", i),
                  $sformatf("%0d", dut.u_hvio_avl_master.cmd_count));

            // ==============================================
            // TEST M : reset inside every read-only WAIT state
            // ==============================================
            $display("");
            $display("TEST M : reset asserted inside each WAIT state,");
            $display("         then one full sequence with NO second reset");

            arm_wait_state("TESTM", S_ENABLE_WAIT, "SEQ_ENABLE_WAIT");
            reset_in_wait("TESTM", S_ENABLE_WAIT, "SEQ_ENABLE_WAIT");
            wait_state("TESTM", S_COMPLETE, "SEQ_COMPLETE", 4000);
            check("TESTM", "ENABLE_WAIT: full sequence completes after reset release",
                  dut.sequence_complete === 1'b1 && dut.sequence_error === 1'b0,
                  "sequence_complete=1, sequence_error=0",
                  $sformatf("complete=%b error=%b",
                            dut.sequence_complete, dut.sequence_error));

            arm_wait_state("TESTM", S_READ_GOLDEN_WAIT, "SEQ_READ_GOLDEN_WAIT");
            reset_in_wait("TESTM", S_READ_GOLDEN_WAIT, "SEQ_READ_GOLDEN_WAIT");
            wait_state("TESTM", S_COMPLETE, "SEQ_COMPLETE", 4000);
            check("TESTM", "READ_GOLDEN_WAIT: full sequence completes after reset release",
                  dut.sequence_complete === 1'b1 && dut.sequence_error === 1'b0,
                  "sequence_complete=1, sequence_error=0",
                  $sformatf("complete=%b error=%b",
                            dut.sequence_complete, dut.sequence_error));

            arm_wait_state("TESTM", S_VERIFY_READ_WAIT, "SEQ_VERIFY_READ_WAIT");
            reset_in_wait("TESTM", S_VERIFY_READ_WAIT, "SEQ_VERIFY_READ_WAIT");
            wait_state("TESTM", S_COMPLETE, "SEQ_COMPLETE", 4000);
            check("TESTM", "VERIFY_READ_WAIT: full sequence completes after reset release",
                  dut.sequence_complete === 1'b1 && dut.sequence_error === 1'b0,
                  "sequence_complete=1, sequence_error=0",
                  $sformatf("complete=%b error=%b",
                            dut.sequence_complete, dut.sequence_error));

            // ==============================================
            // TEST N : avl_error in every read-only WAIT state
            // ==============================================
            $display("");
            $display("TEST N : avl_error injected in each WAIT state");

            arm_wait_state("TESTN", S_ENABLE_WAIT, "SEQ_ENABLE_WAIT");
            i = dut.u_hvio_avl_master.cmd_count;
            inject_bus_error();
            check("TESTN", "ENABLE_WAIT: error_code = 7",
                  dut.error_code === E_BUS_PROTOCOL, "7",
                  $sformatf("%0d", dut.error_code));
            check("TESTN", "ENABLE_WAIT: FSM in SEQ_ERROR",
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));
            repeat (50) @(posedge clk);
            #1;
            check("TESTN", "ENABLE_WAIT: no new command after SEQ_ERROR",
                  dut.u_hvio_avl_master.cmd_count === i,
                  $sformatf("%0d (unchanged)", i),
                  $sformatf("%0d", dut.u_hvio_avl_master.cmd_count));

            arm_wait_state("TESTN", S_READ_GOLDEN_WAIT, "SEQ_READ_GOLDEN_WAIT");
            i = dut.u_hvio_avl_master.cmd_count;
            inject_bus_error();
            check("TESTN", "READ_GOLDEN_WAIT: error_code = 7",
                  dut.error_code === E_BUS_PROTOCOL, "7",
                  $sformatf("%0d", dut.error_code));
            check("TESTN", "READ_GOLDEN_WAIT: FSM in SEQ_ERROR",
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));
            repeat (50) @(posedge clk);
            #1;
            check("TESTN", "READ_GOLDEN_WAIT: no new command after SEQ_ERROR",
                  dut.u_hvio_avl_master.cmd_count === i,
                  $sformatf("%0d (unchanged)", i),
                  $sformatf("%0d", dut.u_hvio_avl_master.cmd_count));

            arm_wait_state("TESTN", S_VERIFY_READ_WAIT, "SEQ_VERIFY_READ_WAIT");
            i = dut.u_hvio_avl_master.cmd_count;
            inject_bus_error();
            check("TESTN", "VERIFY_READ_WAIT: error_code = 7",
                  dut.error_code === E_BUS_PROTOCOL, "7",
                  $sformatf("%0d", dut.error_code));
            check("TESTN", "VERIFY_READ_WAIT: FSM in SEQ_ERROR",
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));
            repeat (50) @(posedge clk);
            #1;
            check("TESTN", "VERIFY_READ_WAIT: no new command after SEQ_ERROR",
                  dut.u_hvio_avl_master.cmd_count === i,
                  $sformatf("%0d (unchanged)", i),
                  $sformatf("%0d", dut.u_hvio_avl_master.cmd_count));

            // ---- first cause must survive a later, different event ----
            $display("");
            $display("TEST N2: a later bus error must NOT overwrite the first cause");
            arm_wait_state("TESTN2", S_READ_GOLDEN_WAIT, "SEQ_READ_GOLDEN_WAIT");
            inject_counter_to_limit_and_timeout();
            check("TESTN2", "injected boundary timeout latched first, error_code = 2",
                  dut.error_code === E_READ_TIMEOUT, "2",
                  $sformatf("%0d", dut.error_code));
            inject_bus_error();
            // rtl/iopll_clean_top.sv:347 guards the overwrite with
            // `if (seq_state != SEQ_ERROR)`, so the first cause holds.
            check("TESTN2", "later avl_error does NOT overwrite error_code 2 with 7",
                  dut.error_code === E_READ_TIMEOUT, "2 (first cause preserved)",
                  $sformatf("%0d", dut.error_code));
            check("TESTN2", "FSM still in SEQ_ERROR",
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));

        end
        else begin

            // ==============================================
            // TEST G : same-value write succeeds
            // ==============================================
            $display("");
            $display("TEST G : no-op write round trip, all reads 32'h00800D01");
            harness_reset();
            set_reads(32'h0080_0D01, 32'h0080_0D01, 32'h0080_0D01);
            go_locked();
            run_until_settled(3000);

            check("TESTG", "sequence_complete = 1",
                  dut.sequence_complete === 1'b1, "1",
                  $sformatf("%b", dut.sequence_complete));
            check("TESTG", "sequence_error = 0",
                  dut.sequence_error === 1'b0, "0",
                  $sformatf("%b", dut.sequence_error));
            check("TESTG", "error_code = 0",
                  dut.error_code === E_NONE, "0",
                  $sformatf("%0d", dut.error_code));
            check("TESTG", "noop_match = 1",
                  dut.noop_match === 1'b1, "1",
                  $sformatf("%b", dut.noop_match));
            check("TESTG", "exactly one write to 0x05C",
                  dut.u_hvio_avl_master.wr_count_05c === 1, "1",
                  $sformatf("%0d", dut.u_hvio_avl_master.wr_count_05c));
            check("TESTG", "written payload == golden_c0_value",
                  dut.u_hvio_avl_master.last_wr_data === dut.golden_c0_value,
                  $sformatf("32'h%08h", dut.golden_c0_value),
                  $sformatf("32'h%08h", dut.u_hvio_avl_master.last_wr_data));
            check("TESTG", "written_c0_value == golden_c0_value",
                  dut.written_c0_value === dut.golden_c0_value,
                  $sformatf("32'h%08h", dut.golden_c0_value),
                  $sformatf("32'h%08h", dut.written_c0_value));
            check("TESTG", "write address was 0x05C",
                  dut.u_hvio_avl_master.last_wr_addr === 9'h05C, "0x05C",
                  $sformatf("0x%03h", dut.u_hvio_avl_master.last_wr_addr));
            check("TESTG", "readback_c0_value = 32'h00800D01",
                  dut.readback_c0_value === 32'h0080_0D01, "32'h00800D01",
                  $sformatf("32'h%08h", dut.readback_c0_value));
            check("TESTG", "write_was_armed = 1",
                  dut.write_was_armed === 1'b1, "1",
                  $sformatf("%b", dut.write_was_armed));

            // ---- command scoreboard for the no-op write build ----
            $display("  scoreboard: expected stream is");
            $display("    W 0x010=1, R 0x05C, R 0x05C, W 0x05C=golden, R 0x05C");
            check_cmd_accounting("TESTG", 5);
            expect_cmd("TESTG", 0, 1'b1, 9'h010, 32'h0000_0001, 1'b1);
            expect_cmd("TESTG", 1, 1'b0, 9'h05C, 32'h0000_0000, 1'b0);
            expect_cmd("TESTG", 2, 1'b0, 9'h05C, 32'h0000_0000, 1'b0);
            expect_cmd("TESTG", 3, 1'b1, 9'h05C, 32'h0080_0D01, 1'b1);
            expect_cmd("TESTG", 4, 1'b0, 9'h05C, 32'h0000_0000, 1'b0);
            check("TESTG", "scoreboard: the only 0x05C write carried golden_c0_value",
                  dut.u_hvio_avl_master.cmd_log_data[3] === dut.golden_c0_value,
                  $sformatf("32'h%08h", dut.golden_c0_value),
                  $sformatf("32'h%08h", dut.u_hvio_avl_master.cmd_log_data[3]));

            repeat (200) @(posedge clk);
            #1;
            check("TESTG", "no further command issued in 200 cycles after COMPLETE",
                  dut.u_hvio_avl_master.cmd_count === 5, "5",
                  $sformatf("%0d", dut.u_hvio_avl_master.cmd_count));
            check("TESTG", "still exactly one 0x05C write 200 cycles after COMPLETE",
                  dut.u_hvio_avl_master.wr_count_05c === 1, "1",
                  $sformatf("%0d", dut.u_hvio_avl_master.wr_count_05c));

            // ==============================================
            // TEST H : write timeout, state-driven
            // ==============================================
            $display("");
            $display("TEST H : C0 write never completes");
            $display("  INJECTED counter boundary, not a natural 4096-cycle count");
            arm_wait_state("TESTH", S_WRITE_SAME_WAIT, "SEQ_WRITE_SAME_WAIT");
            inject_counter_to_limit_and_timeout();

            check("TESTH", "injected boundary: error_code = 3 (C0 write timeout)",
                  dut.error_code === E_WRITE_TIMEOUT, "3",
                  $sformatf("%0d", dut.error_code));
            check("TESTH", "injected boundary: FSM in SEQ_ERROR",
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));

            // ==============================================
            // TEST I : readback timeout, state-driven
            // ==============================================
            $display("");
            $display("TEST I : C0 readback never completes");
            $display("  INJECTED counter boundary, not a natural 4096-cycle count");
            arm_wait_state("TESTI", S_READBACK_WAIT, "SEQ_READBACK_WAIT");
            inject_counter_to_limit_and_timeout();

            check("TESTI", "injected boundary: error_code = 4 (C0 readback timeout)",
                  dut.error_code === E_READBACK_TIMEOUT, "4",
                  $sformatf("%0d", dut.error_code));
            check("TESTI", "injected boundary: FSM in SEQ_ERROR",
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));

            // ==============================================
            // TEST J : readback mismatch
            // ==============================================
            $display("");
            $display("TEST J : readback differs from golden");
            harness_reset();
            set_reads(32'h0080_0D01, 32'h0080_0D01, 32'hDEAD_BEEF);
            go_locked();
            run_until_settled(3000);

            check("TESTJ", "error_code = 5 (readback mismatch)",
                  dut.error_code === E_READBACK_MISMATCH, "5",
                  $sformatf("%0d", dut.error_code));
            check("TESTJ", "sequence_error = 1",
                  dut.sequence_error === 1'b1, "1",
                  $sformatf("%b", dut.sequence_error));
            check("TESTJ", "noop_match = 0",
                  dut.noop_match === 1'b0, "0",
                  $sformatf("%b", dut.noop_match));
            check("TESTJ", "FSM in SEQ_ERROR",
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));
            check("TESTJ", "golden preserved for diagnosis",
                  dut.golden_c0_value === 32'h0080_0D01, "32'h00800D01",
                  $sformatf("32'h%08h", dut.golden_c0_value));
            check("TESTJ", "readback captured for diagnosis",
                  dut.readback_c0_value === 32'hDEAD_BEEF, "32'hDEADBEEF",
                  $sformatf("32'h%08h", dut.readback_c0_value));
            check("TESTJ", "the mismatching build still wrote 0x05C only once",
                  dut.u_hvio_avl_master.wr_count_05c === 1, "1",
                  $sformatf("%0d", dut.u_hvio_avl_master.wr_count_05c));

            // ==============================================
            // TEST P : timeout boundary on the write-path states
            // ==============================================
            $display("");
            $display("TEST P : PRIORITY BOUNDARY INJECTION on SEQ_WRITE_SAME_WAIT and SEQ_READBACK_WAIT");
            $display("  timeout_counter is FORCED to the boundary; branch priority only.");
            $display("  The natural full-length count is covered once, in TEST C (ARM=0).");

            arm_wait_state("TESTP", S_WRITE_SAME_WAIT, "SEQ_WRITE_SAME_WAIT");
            done_at_timeout_value(TIMEOUT_LIMIT - 12'd1);
            check("TESTP", "WRITE_SAME_WAIT: done at limit-1 completes the write",
                  dut.seq_state === S_READBACK_START, "SEQ_READBACK_START (10)",
                  $sformatf("%0d", dut.seq_state));

            arm_wait_state("TESTP", S_WRITE_SAME_WAIT, "SEQ_WRITE_SAME_WAIT");
            done_at_timeout_value(TIMEOUT_LIMIT);
            check("TESTP", "WRITE_SAME_WAIT: done on the limit cycle wins over timeout",
                  dut.seq_state === S_READBACK_START, "SEQ_READBACK_START (10)",
                  $sformatf("%0d", dut.seq_state));

            arm_wait_state("TESTP", S_WRITE_SAME_WAIT, "SEQ_WRITE_SAME_WAIT");
            inject_counter_to_limit_and_timeout();
            late_done_after_error("TESTP", "WRITE_SAME_WAIT", E_WRITE_TIMEOUT);

            arm_wait_state("TESTP", S_READBACK_WAIT, "SEQ_READBACK_WAIT");
            done_at_timeout_value(TIMEOUT_LIMIT - 12'd1);
            check("TESTP", "READBACK_WAIT: done at limit-1 completes the readback",
                  dut.seq_state === S_COMPARE, "SEQ_COMPARE (12)",
                  $sformatf("%0d", dut.seq_state));

            arm_wait_state("TESTP", S_READBACK_WAIT, "SEQ_READBACK_WAIT");
            done_at_timeout_value(TIMEOUT_LIMIT);
            check("TESTP", "READBACK_WAIT: done on the limit cycle wins over timeout",
                  dut.seq_state === S_COMPARE, "SEQ_COMPARE (12)",
                  $sformatf("%0d", dut.seq_state));

            arm_wait_state("TESTP", S_READBACK_WAIT, "SEQ_READBACK_WAIT");
            inject_counter_to_limit_and_timeout();
            late_done_after_error("TESTP", "READBACK_WAIT", E_READBACK_TIMEOUT);

            // ==============================================
            // TEST Q : reset inside the write-path WAIT states
            // ==============================================
            $display("");
            $display("TEST Q : reset asserted inside SEQ_WRITE_SAME_WAIT and SEQ_READBACK_WAIT,");
            $display("         then one full sequence with NO second reset");

            arm_wait_state("TESTQ", S_WRITE_SAME_WAIT, "SEQ_WRITE_SAME_WAIT");
            reset_in_wait("TESTQ", S_WRITE_SAME_WAIT, "SEQ_WRITE_SAME_WAIT");
            check("TESTQ", "WRITE_SAME_WAIT: reset clears noop_write_issued",
                  dut.noop_write_issued === 1'b0, "0",
                  $sformatf("%b", dut.noop_write_issued));
            wait_state("TESTQ", S_COMPLETE, "SEQ_COMPLETE", 4000);
            check("TESTQ", "WRITE_SAME_WAIT: full sequence completes after reset release",
                  dut.sequence_complete === 1'b1 && dut.sequence_error === 1'b0,
                  "sequence_complete=1, sequence_error=0",
                  $sformatf("complete=%b error=%b",
                            dut.sequence_complete, dut.sequence_error));

            arm_wait_state("TESTQ", S_READBACK_WAIT, "SEQ_READBACK_WAIT");
            reset_in_wait("TESTQ", S_READBACK_WAIT, "SEQ_READBACK_WAIT");
            check("TESTQ", "READBACK_WAIT: reset clears noop_match",
                  dut.noop_match === 1'b0, "0",
                  $sformatf("%b", dut.noop_match));
            wait_state("TESTQ", S_COMPLETE, "SEQ_COMPLETE", 4000);
            check("TESTQ", "READBACK_WAIT: full sequence completes after reset release",
                  dut.sequence_complete === 1'b1 && dut.sequence_error === 1'b0,
                  "sequence_complete=1, sequence_error=0",
                  $sformatf("complete=%b error=%b",
                            dut.sequence_complete, dut.sequence_error));

            // ==============================================
            // TEST R : avl_error in the write-path WAIT states
            // ==============================================
            $display("");
            $display("TEST R : avl_error injected in SEQ_WRITE_SAME_WAIT and SEQ_READBACK_WAIT");

            arm_wait_state("TESTR", S_WRITE_SAME_WAIT, "SEQ_WRITE_SAME_WAIT");
            i = dut.u_hvio_avl_master.cmd_count;
            inject_bus_error();
            check("TESTR", "WRITE_SAME_WAIT: error_code = 7",
                  dut.error_code === E_BUS_PROTOCOL, "7",
                  $sformatf("%0d", dut.error_code));
            check("TESTR", "WRITE_SAME_WAIT: FSM in SEQ_ERROR",
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));
            repeat (50) @(posedge clk);
            #1;
            check("TESTR", "WRITE_SAME_WAIT: no new command after SEQ_ERROR",
                  dut.u_hvio_avl_master.cmd_count === i,
                  $sformatf("%0d (unchanged)", i),
                  $sformatf("%0d", dut.u_hvio_avl_master.cmd_count));
            check("TESTR", "WRITE_SAME_WAIT: no readback was attempted after the error",
                  dut.readback_c0_value === 32'h0000_0000, "32'h00000000",
                  $sformatf("32'h%08h", dut.readback_c0_value));

            arm_wait_state("TESTR", S_READBACK_WAIT, "SEQ_READBACK_WAIT");
            i = dut.u_hvio_avl_master.cmd_count;
            inject_bus_error();
            check("TESTR", "READBACK_WAIT: error_code = 7",
                  dut.error_code === E_BUS_PROTOCOL, "7",
                  $sformatf("%0d", dut.error_code));
            check("TESTR", "READBACK_WAIT: FSM in SEQ_ERROR",
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));
            check("TESTR", "READBACK_WAIT: noop_match was never asserted",
                  dut.noop_match === 1'b0, "0",
                  $sformatf("%b", dut.noop_match));
            repeat (50) @(posedge clk);
            #1;
            check("TESTR", "READBACK_WAIT: no new command after SEQ_ERROR",
                  dut.u_hvio_avl_master.cmd_count === i,
                  $sformatf("%0d (unchanged)", i),
                  $sformatf("%0d", dut.u_hvio_avl_master.cmd_count));

            // ---- first cause preservation on the write path ----
            $display("");
            $display("TEST R2: a later bus error must NOT overwrite the first cause");
            arm_wait_state("TESTR2", S_WRITE_SAME_WAIT, "SEQ_WRITE_SAME_WAIT");
            inject_counter_to_limit_and_timeout();
            check("TESTR2", "injected boundary write timeout latched first, error_code = 3",
                  dut.error_code === E_WRITE_TIMEOUT, "3",
                  $sformatf("%0d", dut.error_code));
            inject_bus_error();
            check("TESTR2", "later avl_error does NOT overwrite error_code 3 with 7",
                  dut.error_code === E_WRITE_TIMEOUT, "3 (first cause preserved)",
                  $sformatf("%0d", dut.error_code));
        end

        // ============================================================
        // GLOBAL RESULTS
        // ============================================================
        repeat (200) @(posedge clk);
        #1;

        $display("");
        $display("GLOBAL MONITOR RESULTS  (%0d clock cycles observed)", monitor_cycles);
        if (!ARM) begin
            check("GLOBAL", "parameter=0: address 0x05C was NEVER written, whole run",
                  c0_write_violations === 0, "0 violations",
                  $sformatf("%0d violations", c0_write_violations));
        end
        check("GLOBAL", "no cmd_start was ever issued from SEQ_ERROR",
              cmd_start_after_error === 0, "0",
              $sformatf("%0d", cmd_start_after_error));

        $display("");
        $display("============================================================");
        $display("tb_iopll_clean_top SUMMARY  (ENABLE_C0_NOOP_WRITE = %0d)", ARM);
        $display("  PASS : %0d", pass_count);
        $display("  FAIL : %0d", fail_count);
        $display("  REMINDER: mock models. Not hardware authorisation.");
        $display("============================================================");

        repeat (5) @(posedge clk);

        if (fail_count == 0) begin
            $display("  RESULT: ALL TESTS PASSED");
            $finish;
        end
        else begin
            // $fatal makes vvp exit non-zero so that the shell runner
            // can detect the failure.  A plain $display followed by
            // $finish exits 0 and would be reported as a pass.
            $display("  RESULT: FAILURES PRESENT");
            $fatal(1, "tb_iopll_clean_top (ARM=%0d): %0d failed checks", ARM, fail_count);
        end
    end

endmodule
