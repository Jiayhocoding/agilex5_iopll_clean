`timescale 1ns/1ps

// ============================================================
// tb_hvio_avl_master
//
// SCOPE WARNING
// -------------
// This testbench characterises WHAT THE CURRENT RTL DOES.
// It is NOT a conformance test against the Agilex 5 HVIO IOPLL
// specification.  Nothing here establishes that the observed
// cycle timing, byte order, or fixed-address behaviour matches
// what the real hardware requires.  Those remain open questions
// pending official documentation.
//
// Every expectation below was derived by reading
// rtl/hvio_avl_master.sv, not from a datasheet.
//
// CLOCK DISCIPLINE
// ----------------
// Stimulus is driven on NEGEDGE; the DUT samples on posedge, so
// a stimulus write never shares a timestep with the edge that
// samples it.  DUT outputs are read AFTER a posedge with an
// explicit #1, so that the non-blocking update has been
// committed before it is compared.
// ============================================================

module tb_hvio_avl_master;

    // ---------------- scoreboard ----------------
    integer pass_count = 0;
    integer fail_count = 0;
    integer cycle_num  = 0;

    // check() is this testbench's assertion primitive: a condition
    // that must hold at the moment it is evaluated.  Failures are
    // recorded with expected, actual, cycle and time, and the run
    // ends in $fatal so the shell sees a non-zero exit status.
    //
    // KNOWN LIMITATION - failure COUNT, not failure DETECTION
    // ------------------------------------------------------------
    // fail_count is a plain variable incremented from more than one
    // process.  If two reporters fail at the same simulation time,
    // the printed total can under-count how many things went wrong.
    //
    // This affects the reported number only, never the verdict: any
    // single failure still leaves fail_count non-zero, still takes
    // the $fatal path, and still makes vvp exit non-zero.  A failing
    // run therefore cannot be made to look clean.  Left unrefactored
    // on purpose; serialising the reporters would buy no verdict
    // accuracy.
    task automatic check(
        input string  test_name,
        input string  what,
        input logic   condition,
        input string  expected_s,
        input string  actual_s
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
                $display("         at cycle = %0d, time = %0t", cycle_num, $time);
            end
        end
    endtask

    // ---------------- DUT ----------------
    logic clk   = 1'b0;
    logic rst_n = 1'b0;

    logic        cmd_start;
    logic        cmd_write;
    logic [8:0]  cmd_address;
    logic [31:0] cmd_writedata;

    logic [31:0] cmd_readdata;
    logic        busy;
    logic        done;
    logic        error;

    logic [8:0]  core_avl_address;
    logic        core_avl_read;
    logic [7:0]  core_avl_readdata;
    logic        core_avl_write;
    logic [7:0]  core_avl_writedata;

    hvio_avl_master dut (
        .clk                (clk),
        .rst_n              (rst_n),

        .cmd_start          (cmd_start),
        .cmd_write          (cmd_write),
        .cmd_address        (cmd_address),
        .cmd_writedata      (cmd_writedata),

        .cmd_readdata       (cmd_readdata),
        .busy               (busy),
        .done               (done),
        .error              (error),

        .core_avl_address   (core_avl_address),
        .core_avl_read      (core_avl_read),
        .core_avl_readdata  (core_avl_readdata),
        .core_avl_write     (core_avl_write),
        .core_avl_writedata (core_avl_writedata)
    );

    always #10 clk = ~clk;   // 50 MHz, 20 ns period

    always @(posedge clk) cycle_num <= cycle_num + 1;

    // ---------------- read-return model ----------------
    // Drives one distinct byte per read cycle so that the byte
    // ORDER the DUT assembles can be identified unambiguously.
    //   cycle 6 -> AA, 7 -> BB, 8 -> CC, 9 -> DD
    integer read_cycle;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)                read_cycle <= 0;
        else if (core_avl_read)    read_cycle <= read_cycle + 1;
        else                       read_cycle <= 0;
    end

    always_comb begin
        case (read_cycle)
            6:       core_avl_readdata = 8'hAA;
            7:       core_avl_readdata = 8'hBB;
            8:       core_avl_readdata = 8'hCC;
            9:       core_avl_readdata = 8'hDD;
            default: core_avl_readdata = 8'h00;   // cycles 0..5 discarded by RTL
        endcase
    end

    // ---------------- fixed-address monitor ----------------
    //
    // The previous revision sampled core_avl_address on three
    // hand-picked write cycles only, while the test was named as
    // though it covered the whole transaction.  This monitor now
    // checks EVERY clock on which busy is high, for reads and
    // writes alike, and counts both the violations and the number
    // of cycles actually inspected.  Reporting the inspected count
    // is what stops "0 violations" from passing vacuously if the
    // monitor were never enabled.
    logic [8:0]  expected_addr;
    logic        addr_check_en;
    integer      addr_violations;
    integer      addr_cycles_checked;

    always @(posedge clk) begin
        #1;
        if (addr_check_en && busy) begin
            addr_cycles_checked = addr_cycles_checked + 1;
            if (core_avl_address !== expected_addr) begin
                addr_violations = addr_violations + 1;
            end
        end
    end

    task automatic arm_addr_monitor(input logic [8:0] addr);
        begin
            expected_addr       = addr;
            addr_violations     = 0;
            addr_cycles_checked = 0;
            addr_check_en       = 1'b1;
        end
    endtask

    // ---------------- write-cycle recorder ----------------
    integer      wr_cycle;
    logic [7:0]  wr_byte   [0:15];   // core_avl_writedata per write cycle
    logic [8:0]  wr_addr   [0:15];   // core_avl_address per write cycle
    integer      wr_len;

    integer      done_pulses;
    integer      error_pulses;
    logic        clear_counters;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_cycle <= 0;
            wr_len   <= 0;
        end
        else begin
            if (core_avl_write) begin
                if (wr_cycle < 16) begin
                    wr_byte[wr_cycle] <= core_avl_writedata;
                    wr_addr[wr_cycle] <= core_avl_address;
                end
                wr_cycle <= wr_cycle + 1;
                wr_len   <= wr_cycle + 1;
            end
            else begin
                wr_cycle <= 0;
            end
        end
    end

    // done / error pulse counters, cleared by the test sequencer
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            done_pulses  <= 0;
            error_pulses <= 0;
        end
        else if (clear_counters) begin
            done_pulses  <= 0;
            error_pulses <= 0;
        end
        else begin
            if (done)  done_pulses  <= done_pulses + 1;
            if (error) error_pulses <= error_pulses + 1;
        end
    end

    // ---------------- stimulus helpers ----------------
    task automatic pulse_command(
        input logic        is_write,
        input logic [8:0]  address,
        input logic [31:0] writedata
    );
        begin
            @(negedge clk);
            cmd_write     = is_write;
            cmd_address   = address;
            cmd_writedata = writedata;
            arm_addr_monitor(address);
            cmd_start     = 1'b1;
            @(negedge clk);
            cmd_start     = 1'b0;
        end
    endtask

    task automatic reset_dut;
        begin
            @(negedge clk);
            rst_n          = 1'b0;
            cmd_start      = 1'b0;
            cmd_write      = 1'b0;
            cmd_address    = 9'd0;
            cmd_writedata  = 32'd0;
            addr_check_en  = 1'b0;
            clear_counters = 1'b1;
            repeat (3) @(posedge clk);
            @(negedge clk);
            rst_n          = 1'b1;
            clear_counters = 1'b0;
            @(negedge clk);
        end
    endtask

    task automatic wait_done(input string test_name, input integer max_cycles);
        integer guard;
        begin
            guard = 0;
            while (!done && guard < max_cycles) begin
                @(posedge clk);
                #1;
                guard = guard + 1;
            end
            check(test_name, $sformatf("done asserted within %0d cycles", max_cycles),
                  done === 1'b1, "done=1",
                  $sformatf("done=%b after %0d cycles", done, guard));
        end
    endtask

    integer i;

    initial begin
        $dumpfile("simulation/waves_hvio_avl_master.vcd");
        $dumpvars(0, tb_hvio_avl_master);

        addr_check_en       = 1'b0;
        expected_addr       = 9'h000;
        addr_violations     = 0;
        addr_cycles_checked = 0;

        $display("============================================================");
        $display("tb_hvio_avl_master  --  characterises CURRENT RTL behaviour");
        $display("                        NOT a protocol conformance test");
        $display("============================================================");

        // =====================================================
        // TEST 1 : 32-bit read transaction
        // =====================================================
        $display("");
        $display("TEST 1 : 32-bit read transaction");
        reset_dut();

        pulse_command(1'b0, 9'h05C, 32'h0000_0000);

        check("TEST1", "busy asserted after command accepted",
              busy === 1'b1, "busy=1", $sformatf("busy=%b", busy));

        wait_done("TEST1", 100);

        check("TEST1", "assembled 32-bit read data",
              cmd_readdata === 32'hDDCC_BBAA,
              "32'hDDCCBBAA  (cycle6->[7:0], 7->[15:8], 8->[23:16], 9->[31:24])",
              $sformatf("32'h%08h", cmd_readdata));

        addr_check_en = 1'b0;
        $display("  address monitor inspected %0d busy cycles", addr_cycles_checked);
        check("TEST1", "core_avl_address constant on EVERY busy cycle of the read",
              addr_violations === 0 && addr_cycles_checked >= 15,
              "0 violations over >= 15 inspected cycles",
              $sformatf("%0d violations over %0d inspected cycles",
                        addr_violations, addr_cycles_checked));

        check("TEST1", "no error raised",
              error_pulses === 0, "0 error pulses", $sformatf("%0d", error_pulses));

        @(posedge clk);
        #1;
        check("TEST1", "done is a single-cycle pulse",
              done_pulses === 1, "1 done pulse", $sformatf("%0d", done_pulses));

        repeat (2) @(posedge clk);
        #1;
        check("TEST1", "busy returns to 0 after transaction",
              busy === 1'b0, "busy=0", $sformatf("busy=%b", busy));

        // =====================================================
        // TEST 2 : 32-bit write transaction
        // =====================================================
        $display("");
        $display("TEST 2 : 32-bit write transaction, data 32'h12345678");
        reset_dut();

        pulse_command(1'b1, 9'h05C, 32'h1234_5678);
        wait_done("TEST2", 100);

        $display("  OBSERVED write cycles (core_avl_write high), %0d total:", wr_len);
        for (i = 0; i < wr_len && i < 16; i = i + 1) begin
            $display("    cycle %0d : core_avl_writedata = 0x%02h , core_avl_address = 0x%03h",
                     i, wr_byte[i], wr_addr[i]);
        end

        check("TEST2", "write asserted for exactly 10 cycles",
              wr_len === 10, "10", $sformatf("%0d", wr_len));

        check("TEST2", "cycles 0..4 are 0x00 preamble",
              (wr_byte[0]===8'h00 && wr_byte[1]===8'h00 && wr_byte[2]===8'h00 &&
               wr_byte[3]===8'h00 && wr_byte[4]===8'h00),
              "00 00 00 00 00",
              $sformatf("%02h %02h %02h %02h %02h",
                        wr_byte[0], wr_byte[1], wr_byte[2], wr_byte[3], wr_byte[4]));

        check("TEST2", "cycle 5 carries data[7:0]",
              wr_byte[5] === 8'h78, "0x78", $sformatf("0x%02h", wr_byte[5]));
        check("TEST2", "cycle 6 carries data[15:8]",
              wr_byte[6] === 8'h56, "0x56", $sformatf("0x%02h", wr_byte[6]));
        check("TEST2", "cycle 7 carries data[23:16]",
              wr_byte[7] === 8'h34, "0x34", $sformatf("0x%02h", wr_byte[7]));
        check("TEST2", "cycle 8 carries data[31:24]",
              wr_byte[8] === 8'h12, "0x12", $sformatf("0x%02h", wr_byte[8]));
        check("TEST2", "cycle 9 holds data[31:24] again",
              wr_byte[9] === 8'h12, "0x12", $sformatf("0x%02h", wr_byte[9]));

        addr_check_en = 1'b0;
        $display("  address monitor inspected %0d busy cycles", addr_cycles_checked);
        check("TEST2", "core_avl_address constant on EVERY busy cycle of the write",
              addr_violations === 0 && addr_cycles_checked >= 15,
              "0 violations over >= 15 inspected cycles",
              $sformatf("%0d violations over %0d inspected cycles",
                        addr_violations, addr_cycles_checked));

        $display("  NOTE: the above records what THIS RTL emits.");
        $display("        It does NOT prove the real HVIO protocol wants the same.");

        // =====================================================
        // TEST 3 : cmd_start while busy, several cycles late
        // =====================================================
        $display("");
        $display("TEST 3 : second cmd_start well inside an active transaction");
        reset_dut();

        pulse_command(1'b0, 9'h05C, 32'h0000_0000);
        repeat (3) @(posedge clk);
        #1;

        check("TEST3", "transaction is active (busy=1) before 2nd command",
              busy === 1'b1, "busy=1", $sformatf("busy=%b", busy));

        @(negedge clk);
        clear_counters = 1'b1;
        @(posedge clk);
        @(negedge clk);
        clear_counters = 1'b0;

        // Offer a second command.  The address monitor is left armed
        // on the ORIGINAL address, so a restart would show up as an
        // address violation as well as an error.
        cmd_write   = 1'b0;
        cmd_address = 9'h010;
        cmd_start   = 1'b1;
        @(negedge clk);
        cmd_start   = 1'b0;
        @(posedge clk);
        #1;

        check("TEST3", "error raised when command arrives while busy",
              error_pulses >= 1, ">=1 error pulse",
              $sformatf("%0d error pulses", error_pulses));

        $display("  OBSERVED behaviour: RTL flags error and does NOT restart");
        $display("        (rtl/hvio_avl_master.sv:86-88 raises error, state unchanged)");

        wait_done("TEST3", 100);

        addr_check_en = 1'b0;
        check("TEST3", "rejected command did not change core_avl_address",
              addr_violations === 0,
              "0 violations (address stayed 0x05C)",
              $sformatf("%0d violations over %0d inspected cycles",
                        addr_violations, addr_cycles_checked));
        check("TEST3", "original read still returned the correct data",
              cmd_readdata === 32'hDDCC_BBAA, "32'hDDCCBBAA",
              $sformatf("32'h%08h", cmd_readdata));

        // =====================================================
        // TEST 4 : reset during a transaction
        // =====================================================
        $display("");
        $display("TEST 4 : assert reset in the middle of a transaction");
        reset_dut();

        pulse_command(1'b1, 9'h05C, 32'hDEAD_BEEF);
        repeat (4) @(posedge clk);
        #1;
        check("TEST4", "transaction active before reset",
              busy === 1'b1, "busy=1", $sformatf("busy=%b", busy));

        @(negedge clk);
        rst_n = 1'b0;
        @(posedge clk);
        #1;

        check("TEST4", "busy cleared by reset",
              busy === 1'b0, "busy=0", $sformatf("busy=%b", busy));
        check("TEST4", "done cleared by reset",
              done === 1'b0, "done=0", $sformatf("done=%b", done));
        check("TEST4", "error cleared by reset",
              error === 1'b0, "error=0", $sformatf("error=%b", error));
        check("TEST4", "core_avl_write deasserted by reset",
              core_avl_write === 1'b0, "core_avl_write=0",
              $sformatf("%b", core_avl_write));
        check("TEST4", "core_avl_read deasserted by reset",
              core_avl_read === 1'b0, "core_avl_read=0",
              $sformatf("%b", core_avl_read));
        check("TEST4", "core_avl_writedata cleared by reset",
              core_avl_writedata === 8'h00, "0x00",
              $sformatf("0x%02h", core_avl_writedata));
        check("TEST4", "cmd_readdata cleared by reset",
              cmd_readdata === 32'h0000_0000, "32'h00000000",
              $sformatf("32'h%08h", cmd_readdata));

        @(negedge clk);
        rst_n = 1'b1;
        repeat (2) @(posedge clk);

        pulse_command(1'b0, 9'h05C, 32'h0000_0000);
        wait_done("TEST4", 100);
        check("TEST4", "master usable again after reset release",
              cmd_readdata === 32'hDDCC_BBAA,
              "readdata=32'hDDCCBBAA",
              $sformatf("readdata=32'h%08h", cmd_readdata));

        addr_check_en = 1'b0;

        // =====================================================
        // TEST 5 : cmd_start held high on two ADJACENT clocks
        //
        // No ideal behaviour is assumed here.  The test records what
        // the RTL actually does with the second assertion and then
        // asserts that recorded behaviour, so that a future change to
        // the RTL has to be a deliberate one.
        // =====================================================
        $display("");
        $display("TEST 5 : cmd_start asserted on two consecutive clocks");
        reset_dut();

        @(negedge clk);
        cmd_write     = 1'b0;
        cmd_address   = 9'h044;
        cmd_writedata = 32'h0000_0000;
        arm_addr_monitor(9'h044);
        cmd_start     = 1'b1;          // assertion 1

        @(posedge clk);                // edge 1 : state is IDLE here
        #1;
        check("TEST5", "clock 1: first assertion is accepted (busy=1)",
              busy === 1'b1, "busy=1", $sformatf("busy=%b", busy));
        check("TEST5", "clock 1: no error on the accepted command",
              error === 1'b0, "error=0", $sformatf("error=%b", error));
        check("TEST5", "clock 1: address latched from the FIRST command",
              core_avl_address === 9'h044, "0x044",
              $sformatf("0x%03h", core_avl_address));
        check("TEST5", "clock 1: read strobe asserted for the first command",
              core_avl_read === 1'b1, "core_avl_read=1",
              $sformatf("%b", core_avl_read));

        // cmd_start is deliberately still high across edge 2.
        @(posedge clk);                // edge 2 : state is no longer IDLE
        #1;
        check("TEST5", "clock 2: second consecutive assertion raises error",
              error === 1'b1, "error=1", $sformatf("error=%b", error));
        check("TEST5", "clock 2: busy stays high, transaction not restarted",
              busy === 1'b1, "busy=1", $sformatf("busy=%b", busy));
        check("TEST5", "clock 2: cycle_count advanced, it did not reset to 0",
              dut.cycle_count === 4'd1, "cycle_count=1",
              $sformatf("cycle_count=%0d", dut.cycle_count));
        check("TEST5", "clock 2: done not asserted",
              done === 1'b0, "done=0", $sformatf("done=%b", done));
        check("TEST5", "clock 2: address unchanged by the rejected command",
              core_avl_address === 9'h044, "0x044",
              $sformatf("0x%03h", core_avl_address));
        check("TEST5", "clock 2: writedata still 0x00, no write was started",
              core_avl_writedata === 8'h00, "0x00",
              $sformatf("0x%02h", core_avl_writedata));

        @(negedge clk);
        cmd_start = 1'b0;
        @(posedge clk);
        #1;
        check("TEST5", "clock 3: the busy-command error is a single-cycle pulse",
              error === 1'b0, "error=0", $sformatf("error=%b", error));

        wait_done("TEST5", 100);
        // done_pulses is registered on the edge AFTER done goes high,
        // so the counter must be sampled one clock later than the
        // done flag itself.
        @(posedge clk);
        #1;
        check("TEST5", "exactly one error pulse for the whole episode",
              error_pulses === 1, "1", $sformatf("%0d", error_pulses));
        check("TEST5", "exactly one done pulse, so only ONE command ran",
              done_pulses === 1, "1", $sformatf("%0d", done_pulses));
        check("TEST5", "the surviving transaction returned the read data",
              cmd_readdata === 32'hDDCC_BBAA, "32'hDDCCBBAA",
              $sformatf("32'h%08h", cmd_readdata));

        addr_check_en = 1'b0;
        $display("  address monitor inspected %0d busy cycles", addr_cycles_checked);
        check("TEST5", "core_avl_address constant on EVERY busy cycle despite the reject",
              addr_violations === 0 && addr_cycles_checked >= 15,
              "0 violations over >= 15 inspected cycles",
              $sformatf("%0d violations over %0d inspected cycles",
                        addr_violations, addr_cycles_checked));

        // =====================================================
        $display("");
        $display("============================================================");
        $display("tb_hvio_avl_master SUMMARY");
        $display("  PASS : %0d", pass_count);
        $display("  FAIL : %0d", fail_count);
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
            $fatal(1, "tb_hvio_avl_master: %0d failed checks", fail_count);
        end
    end

endmodule
