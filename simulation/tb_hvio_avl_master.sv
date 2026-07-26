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
// ============================================================

module tb_hvio_avl_master;

    // ---------------- scoreboard ----------------
    integer pass_count = 0;
    integer fail_count = 0;
    integer cycle_num  = 0;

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

    logic [8:0] core_avl_address;
    logic       core_avl_read;
    logic [7:0] core_avl_readdata;
    logic       core_avl_write;
    logic [7:0] core_avl_writedata;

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

    // ---------------- observation recorders ----------------
    integer      wr_cycle;
    logic [7:0]  wr_byte   [0:15];   // core_avl_writedata per write cycle
    logic [8:0]  wr_addr   [0:15];   // core_avl_address per write cycle
    integer      wr_len;

    integer      rd_addr_stable;
    logic [8:0]  rd_addr_first;

    integer      done_pulses;
    integer      error_pulses;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_cycle       <= 0;
            wr_len         <= 0;
            rd_addr_stable <= 1;
            rd_addr_first  <= 9'h1FF;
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

            if (core_avl_read) begin
                if (read_cycle == 0) rd_addr_first <= core_avl_address;
                else if (core_avl_address !== rd_addr_first) rd_addr_stable <= 0;
            end
        end
    end

    // done / error pulse counters, cleared by the test sequencer
    logic clear_counters;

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
            cmd_start     = 1'b1;
            @(negedge clk);
            cmd_start     = 1'b0;
        end
    endtask

    task automatic reset_dut;
        begin
            rst_n = 1'b0;
            cmd_start = 1'b0; cmd_write = 1'b0;
            cmd_address = 9'd0; cmd_writedata = 32'd0;
            clear_counters = 1'b1;
            repeat (3) @(posedge clk);
            @(negedge clk);
            rst_n = 1'b1;
            clear_counters = 1'b0;
            @(negedge clk);
        end
    endtask

    integer i;
    integer guard;
    string  s_exp, s_act;

    initial begin
        $dumpfile("simulation/waves_hvio_avl_master.vcd");
        $dumpvars(0, tb_hvio_avl_master);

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

        // cmd_start must be accepted exactly once: it is already
        // deasserted by pulse_command after one cycle.
        check("TEST1", "busy asserted after command accepted",
              busy === 1'b1, "busy=1", $sformatf("busy=%b", busy));

        guard = 0;
        while (!done && guard < 100) begin
            @(posedge clk);
            guard = guard + 1;
        end

        check("TEST1", "done asserted within 100 cycles",
              done === 1'b1, "done=1", $sformatf("done=%b after %0d cycles", done, guard));

        check("TEST1", "assembled 32-bit read data",
              cmd_readdata === 32'hDDCC_BBAA,
              "32'hDDCCBBAA  (cycle6->[7:0], 7->[15:8], 8->[23:16], 9->[31:24])",
              $sformatf("32'h%08h", cmd_readdata));

        check("TEST1", "address held constant for whole read",
              rd_addr_stable === 1, "address never changes",
              $sformatf("stable=%0d, first=0x%03h", rd_addr_stable, rd_addr_first));

        check("TEST1", "no error raised",
              error_pulses === 0, "0 error pulses", $sformatf("%0d", error_pulses));

        @(posedge clk);
        check("TEST1", "done is a single-cycle pulse",
              done_pulses === 1, "1 done pulse", $sformatf("%0d", done_pulses));

        repeat (2) @(posedge clk);
        check("TEST1", "busy returns to 0 after transaction",
              busy === 1'b0, "busy=0", $sformatf("busy=%b", busy));

        // =====================================================
        // TEST 2 : 32-bit write transaction
        // =====================================================
        $display("");
        $display("TEST 2 : 32-bit write transaction, data 32'h12345678");
        reset_dut();

        pulse_command(1'b1, 9'h05C, 32'h1234_5678);

        guard = 0;
        while (!done && guard < 100) begin
            @(posedge clk);
            guard = guard + 1;
        end

        check("TEST2", "done asserted within 100 cycles",
              done === 1'b1, "done=1", $sformatf("done=%b", done));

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

        check("TEST2", "address held constant for whole write",
              (wr_addr[0]===9'h05C && wr_addr[5]===9'h05C && wr_addr[9]===9'h05C),
              "0x05C on every write cycle",
              $sformatf("c0=0x%03h c5=0x%03h c9=0x%03h", wr_addr[0], wr_addr[5], wr_addr[9]));

        $display("  NOTE: the above records what THIS RTL emits.");
        $display("        It does NOT prove the real HVIO protocol wants the same.");

        // =====================================================
        // TEST 3 : cmd_start while busy
        // =====================================================
        $display("");
        $display("TEST 3 : second cmd_start while a transaction is active");
        reset_dut();

        pulse_command(1'b0, 9'h05C, 32'h0000_0000);
        repeat (3) @(posedge clk);

        check("TEST3", "transaction is active (busy=1) before 2nd command",
              busy === 1'b1, "busy=1", $sformatf("busy=%b", busy));

        clear_counters = 1'b1; @(posedge clk); clear_counters = 1'b0;

        pulse_command(1'b0, 9'h010, 32'h0000_0000);
        // Sample after the non-blocking update has settled.  Reading
        // error_pulses at the posedge itself returns the pre-update
        // value and would report a false negative.
        @(posedge clk);
        #1;

        check("TEST3", "error raised when command arrives while busy",
              error_pulses >= 1, ">=1 error pulse",
              $sformatf("%0d error pulses", error_pulses));

        $display("  OBSERVED behaviour: RTL flags error and does NOT restart");
        $display("        (rtl/hvio_avl_master.sv:86-88 raises error, state unchanged)");

        guard = 0;
        while (!done && guard < 100) begin
            @(posedge clk);
            guard = guard + 1;
        end
        check("TEST3", "original transaction still completes",
              done === 1'b1, "done=1", $sformatf("done=%b", done));

        // =====================================================
        // TEST 4 : reset during a transaction
        // =====================================================
        $display("");
        $display("TEST 4 : assert reset in the middle of a transaction");
        reset_dut();

        pulse_command(1'b1, 9'h05C, 32'hDEAD_BEEF);
        repeat (4) @(posedge clk);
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
        guard = 0;
        while (!done && guard < 100) begin
            @(posedge clk);
            guard = guard + 1;
        end
        check("TEST4", "master usable again after reset release",
              done === 1'b1 && cmd_readdata === 32'hDDCC_BBAA,
              "done=1, readdata=32'hDDCCBBAA",
              $sformatf("done=%b readdata=32'h%08h", done, cmd_readdata));

        // =====================================================
        $display("");
        $display("============================================================");
        $display("tb_hvio_avl_master SUMMARY");
        $display("  PASS : %0d", pass_count);
        $display("  FAIL : %0d", fail_count);
        if (fail_count == 0) $display("  RESULT: ALL TESTS PASSED");
        else                 $display("  RESULT: FAILURES PRESENT");
        $display("============================================================");

        repeat (5) @(posedge clk);
        $finish;
    end

endmodule
