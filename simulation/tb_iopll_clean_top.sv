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
// Build variant is selected at compile time:
//   iverilog -DARM_WRITE=0   -> tests A..F  (read-only build)
//   iverilog -DARM_WRITE=1   -> tests G..J  (no-op write build)
// ============================================================

`ifndef ARM_WRITE
  `define ARM_WRITE 0
`endif

module tb_iopll_clean_top;

    localparam bit ARM = (`ARM_WRITE != 0);

    // FSM state encoding, in declaration order in the RTL typedef.
    localparam [3:0] S_BOOT              = 4'd0;
    localparam [3:0] S_VERIFY_GOLDEN     = 4'd7;
    localparam [3:0] S_WRITE_SAME_START  = 4'd8;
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

    integer pass_count = 0;
    integer fail_count = 0;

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

    // ---------------- harness control ----------------
    task automatic harness_reset;
        begin
            dut.u_reset_release_core.mock_ninit_done = 1'b1;
            dut.u_iopll_core.mock_locked             = 1'b0;
            dut.u_hvio_avl_master.mock_stall         = 1'b0;
            dut.u_hvio_avl_master.mock_error_req     = 1'b0;
            dut.u_hvio_avl_master.mock_latency       = 15;
            dut.u_hvio_avl_master.rd_index           = 0;
            dut.u_hvio_avl_master.wr_count_05c       = 0;
            repeat (4) @(posedge clk);
            dut.u_reset_release_core.mock_ninit_done = 1'b0;
            repeat (4) @(posedge clk);
        end
    endtask

    task automatic set_reads(
        input logic [31:0] r0,
        input logic [31:0] r1,
        input logic [31:0] r2
    );
        begin
            dut.u_hvio_avl_master.mock_rdata_q[0] = r0;
            dut.u_hvio_avl_master.mock_rdata_q[1] = r1;
            dut.u_hvio_avl_master.mock_rdata_q[2] = r2;
        end
    endtask

    task automatic go_locked;
        begin
            dut.u_iopll_core.mock_locked = 1'b1;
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

            // ==============================================
            // TEST C : enable timeout
            // ==============================================
            $display("");
            $display("TEST C : enable transaction never completes");
            harness_reset();
            set_reads(32'h0080_0D01, 32'h0080_0D01, 32'h0000_0000);
            dut.u_hvio_avl_master.mock_stall = 1'b1;
            go_locked();
            run_until_settled(6000);

            check("TESTC", "error_code = 1 (enable timeout)",
                  dut.error_code === E_ENABLE_TIMEOUT, "1",
                  $sformatf("%0d", dut.error_code));
            check("TESTC", "sequence_error = 1",
                  dut.sequence_error === 1'b1, "1",
                  $sformatf("%b", dut.sequence_error));
            check("TESTC", "FSM in SEQ_ERROR",
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));

            // ==============================================
            // TEST D : initial read timeout
            // ==============================================
            $display("");
            $display("TEST D : enable succeeds, first read never completes");
            harness_reset();
            set_reads(32'h0080_0D01, 32'h0080_0D01, 32'h0000_0000);
            go_locked();
            // Let the enable transaction finish, then stall.
            repeat (40) @(posedge clk);
            dut.u_hvio_avl_master.mock_stall = 1'b1;
            run_until_settled(6000);

            check("TESTD", "register_enable_done = 1 before the stall",
                  dut.register_enable_done === 1'b1, "1",
                  $sformatf("%b", dut.register_enable_done));
            check("TESTD", "error_code = 2 (initial C0 read timeout)",
                  dut.error_code === E_READ_TIMEOUT, "2",
                  $sformatf("%0d", dut.error_code));
            check("TESTD", "FSM in SEQ_ERROR",
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));

            // ==============================================
            // TEST E : bus protocol error
            // ==============================================
            $display("");
            $display("TEST E : avl_error injected mid-sequence");
            harness_reset();
            set_reads(32'h0080_0D01, 32'h0080_0D01, 32'h0000_0000);
            go_locked();
            repeat (20) @(posedge clk);
            dut.u_hvio_avl_master.mock_error_req = 1'b1;
            @(posedge clk);
            dut.u_hvio_avl_master.mock_error_req = 1'b0;
            run_until_settled(2000);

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
            set_reads(32'h0080_0D01, 32'h0080_0D01, 32'h0000_0000);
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

            dut.u_iopll_core.mock_locked = 1'b0;
            repeat (20) @(posedge clk);
            #1;
            check("TESTF", "after losing lock -> lock_lost = 1",
                  dut.lock_lost === 1'b1, "1",
                  $sformatf("%b", dut.lock_lost));

            // F3 : lock recovers, lock_lost must stay set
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

            // ==============================================
            // TEST H : write timeout
            // ==============================================
            $display("");
            $display("TEST H : C0 write never completes");
            harness_reset();
            set_reads(32'h0080_0D01, 32'h0080_0D01, 32'h0080_0D01);
            go_locked();
            // Allow enable + two reads to finish, then stall the write.
            repeat (75) @(posedge clk);
            dut.u_hvio_avl_master.mock_stall = 1'b1;
            run_until_settled(6000);

            check("TESTH", "error_code = 3 (C0 write timeout)",
                  dut.error_code === E_WRITE_TIMEOUT, "3",
                  $sformatf("%0d", dut.error_code));
            check("TESTH", "FSM in SEQ_ERROR",
                  dut.seq_state === S_ERROR, "SEQ_ERROR (14)",
                  $sformatf("%0d", dut.seq_state));

            // ==============================================
            // TEST I : readback timeout
            // ==============================================
            $display("");
            $display("TEST I : C0 readback never completes");
            harness_reset();
            set_reads(32'h0080_0D01, 32'h0080_0D01, 32'h0080_0D01);
            go_locked();
            // Allow enable + two reads + the write to finish.
            repeat (95) @(posedge clk);
            dut.u_hvio_avl_master.mock_stall = 1'b1;
            run_until_settled(6000);

            check("TESTI", "error_code = 4 (C0 readback timeout)",
                  dut.error_code === E_READBACK_TIMEOUT, "4",
                  $sformatf("%0d", dut.error_code));
            check("TESTI", "FSM in SEQ_ERROR",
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
        end

        $display("");
        $display("============================================================");
        $display("tb_iopll_clean_top SUMMARY  (ENABLE_C0_NOOP_WRITE = %0d)", ARM);
        $display("  PASS : %0d", pass_count);
        $display("  FAIL : %0d", fail_count);
        if (fail_count == 0) $display("  RESULT: ALL TESTS PASSED");
        else                 $display("  RESULT: FAILURES PRESENT");
        $display("  REMINDER: mock models. Not hardware authorisation.");
        $display("============================================================");

        repeat (5) @(posedge clk);
        $finish;
    end

endmodule
