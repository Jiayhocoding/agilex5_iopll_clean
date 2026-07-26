`timescale 1ns/1ps

// ============================================================
// Simulation-only mock harness for iopll_clean_top
//
// These modules deliberately reuse the production module NAMES
// so that iopll_clean_top binds to them without any change to
// production RTL.  Compile these files INSTEAD OF
// rtl/hvio_avl_master.sv and the generated IP.
//
// SCOPE WARNING
// -------------
// None of these models represent real Agilex 5 hardware.  The
// IOPLL mock has no analogue behaviour: no VCO, no lock time,
// no calibration, no jitter.  The bus mock implements a
// convenient abstraction, NOT the real HVIO byte-stream
// protocol.  Passing these tests says something about the
// CONTROL LOGIC in iopll_clean_top and nothing whatsoever about
// hardware correctness.
//
// CLOCK DISCIPLINE
// ----------------
// Every control field below is sampled by this harness on
// posedge clk.  The testbench must therefore drive them on
// negedge clk.  Driving a control on posedge would put the
// write and the sample in the same simulation timestep, and the
// result would depend on simulator scheduling order rather than
// on the design.  All observation fields are likewise updated
// on posedge, so the testbench must read them after the edge
// (posedge followed by #1, or on the next negedge).
// ============================================================


// ------------------------------------------------------------
// Mock reset release IP
// ------------------------------------------------------------
module reset_release_core (
    output wire ninit_done
);
    // Held high at time 0, released by the testbench.
    reg mock_ninit_done = 1'b1;
    assign ninit_done = mock_ninit_done;
endmodule


// ------------------------------------------------------------
// Mock IOPLL
//
// Provides a controllable lock indication and a free-running
// output clock.  The core_avl_* ports are accepted and ignored
// because the bus master itself is mocked.
// ------------------------------------------------------------
module iopll_core (
    input  wire       refclk,
    output wire       locked,
    input  wire       rst,
    input  wire [8:0] core_avl_address,
    input  wire       core_avl_clk,
    input  wire       core_avl_read,
    output wire [7:0] core_avl_readdata,
    input  wire       core_avl_write,
    input  wire [7:0] core_avl_writedata,
    output wire       outclk_0
);
    // Testbench-controlled lock state.
    reg mock_locked = 1'b0;
    assign locked = mock_locked;

    assign core_avl_readdata = 8'h00;

    // 100 MHz free-running output (10 ns period).
    reg mock_outclk = 1'b0;
    always #5 mock_outclk = ~mock_outclk;
    assign outclk_0 = mock_outclk;
endmodule


// ------------------------------------------------------------
// Mock HVIO bus master  --  STATEFUL TRANSACTION MODEL
//
// Replaces rtl/hvio_avl_master.sv.  The real master always
// produces done from its own free-running counters, so a
// timeout can never occur with it in place.  This mock exposes
// stall and error controls precisely so that the timeout and
// bus-error paths in iopll_clean_top become reachable.
//
// "Stateful" means the model keeps the transaction it accepted:
// direction, address and payload are latched at acceptance and
// held until the transaction retires.  A second cmd_start while
// a transaction is in flight is therefore observable and is
// counted, instead of silently restarting the model.
//
// Controls (driven hierarchically by the testbench, ON NEGEDGE):
//   mock_stall        1 = hold the transaction, never assert done.
//                     Clearing it once counter >= mock_latency
//                     makes done appear on the next posedge, so
//                     the testbench can place done on an exactly
//                     chosen clock edge.
//   mock_error_req    ONE-SHOT.  Set it to 1; the harness asserts
//                     avl_error for exactly one clock and clears
//                     the request itself.  The testbench never
//                     has to clear it, which removes the old
//                     testbench-vs-harness same-edge race.
//   mock_latency      cycles from cmd_start to done
//   mock_rdata_q[0:7] read data returned, in transaction order
//
// Observations (updated on posedge, read after the edge):
//   rd_index          number of reads completed since reset
//   wr_count_05c      writes issued to address 0x05C.  Its exact
//                     scope matters, so state it plainly:
//                       - it is NOT cleared by the DUT reset
//                         (rst_n), so a reset cannot hide a write
//                         that already happened;
//                       - it IS cleared deliberately by the
//                         testbench task harness_reset(), which
//                         means it counts within one test case, at
//                         case boundaries, and not across the run;
//                       - it is therefore NOT the whole-run safety
//                         check.  For ENABLE_C0_NOOP_WRITE = 0 the
//                         testbench runs a separate global
//                         violation monitor that is never cleared
//                         at a case boundary, and that monitor is
//                         what guarantees address 0x05C is never
//                         written anywhere in the run.
//   last_wr_data      payload of the most recent write
//   last_wr_addr      address of the most recent write
//
// Command scoreboard log (see cmd_log_* below):
//   cmd_count         commands ACCEPTED
//   cmd_starts        cmd_start pulses SEEN
//   cmd_rejected      cmd_start pulses seen while already active.
//                     A correct sequencer never produces one, so
//                     this must stay 0.
// ------------------------------------------------------------
module hvio_avl_master (
    input  logic        clk,
    input  logic        rst_n,

    input  logic        cmd_start,
    input  logic        cmd_write,
    input  logic [8:0]  cmd_address,
    input  logic [31:0] cmd_writedata,

    output logic [31:0] cmd_readdata,
    output logic        busy,
    output logic        done,
    output logic        error,

    output logic [8:0]  core_avl_address,
    output logic        core_avl_read,
    input  logic [7:0]  core_avl_readdata,
    output logic        core_avl_write,
    output logic [7:0]  core_avl_writedata
);

    // ---- testbench controls ----
    reg          mock_stall     = 1'b0;
    reg          mock_error_req = 1'b0;
    integer      mock_latency   = 15;
    reg [31:0]   mock_rdata_q [0:7];

    // ---- observations ----
    integer      rd_index     = 0;
    integer      wr_count_05c = 0;
    reg [31:0]   last_wr_data = 32'h0;
    reg [8:0]    last_wr_addr = 9'h0;

    // ---- command scoreboard log ----
    // Records every ACCEPTED command in issue order.  The
    // testbench clears these directly to scope a scoreboard to
    // one sequence.
    parameter integer CMD_LOG_DEPTH = 32;

    integer      cmd_count    = 0;
    integer      cmd_starts   = 0;
    integer      cmd_rejected = 0;
    reg          cmd_log_write [0:CMD_LOG_DEPTH-1];
    reg [8:0]    cmd_log_addr  [0:CMD_LOG_DEPTH-1];
    reg [31:0]   cmd_log_data  [0:CMD_LOG_DEPTH-1];

    integer      counter;
    reg          active;
    reg          active_is_write;
    reg [8:0]    active_addr;
    reg [31:0]   active_data;

    initial begin : init_arrays
        integer k;
        for (k = 0; k < 8; k = k + 1) mock_rdata_q[k] = 32'h0000_0000;
        for (k = 0; k < CMD_LOG_DEPTH; k = k + 1) begin
            cmd_log_write[k] = 1'b0;
            cmd_log_addr[k]  = 9'h0;
            cmd_log_data[k]  = 32'h0;
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            counter            <= 0;
            active             <= 1'b0;
            active_is_write    <= 1'b0;
            active_addr        <= 9'h0;
            active_data        <= 32'h0;
            busy               <= 1'b0;
            done               <= 1'b0;
            error              <= 1'b0;
            cmd_readdata       <= 32'h0;
            core_avl_address   <= 9'h0;
            core_avl_read      <= 1'b0;
            core_avl_write     <= 1'b0;
            core_avl_writedata <= 8'h0;

            // Reset re-arms the read queue so that a sequence
            // restarted after reset replays from entry 0.  Without
            // this the "reset, then complete a normal sequence
            // with no second reset" tests could not be written.
            //
            // wr_count_05c is deliberately absent from this reset
            // branch: a write already issued must stay counted even
            // if the design is reset afterwards.
            rd_index           <= 0;
        end
        else begin
            done  <= 1'b0;
            error <= 1'b0;

            // One-shot injected protocol error.  The request is
            // consumed here, so exactly one avl_error cycle is
            // produced per request no matter how long the
            // testbench leaves the field set.
            if (mock_error_req) begin
                error          <= 1'b1;
                mock_error_req <= 1'b0;
            end

            if (cmd_start) begin
                cmd_starts <= cmd_starts + 1;
            end

            if (!active) begin
                busy <= 1'b0;
                if (cmd_start) begin
                    active          <= 1'b1;
                    busy            <= 1'b1;
                    counter         <= 0;
                    active_is_write <= cmd_write;
                    active_addr     <= cmd_address;
                    active_data     <= cmd_writedata;

                    core_avl_address <= cmd_address;
                    core_avl_read    <= ~cmd_write;
                    core_avl_write   <=  cmd_write;

                    if (cmd_count < CMD_LOG_DEPTH) begin
                        cmd_log_write[cmd_count] <= cmd_write;
                        cmd_log_addr[cmd_count]  <= cmd_address;
                        cmd_log_data[cmd_count]  <= cmd_writedata;
                    end
                    cmd_count <= cmd_count + 1;

                    if (cmd_write) begin
                        last_wr_data <= cmd_writedata;
                        last_wr_addr <= cmd_address;
                        if (cmd_address == 9'h05C)
                            wr_count_05c <= wr_count_05c + 1;
                    end
                end
            end
            else begin
                // A command arriving while a transaction is in
                // flight is recorded, never accepted.
                if (cmd_start) begin
                    cmd_rejected <= cmd_rejected + 1;
                end

                if (mock_stall) begin
                    // Transaction is held: exercises the timeout
                    // guards in iopll_clean_top.  The counter keeps
                    // running so that clearing mock_stall produces
                    // done on the very next posedge.
                    counter <= counter + 1;
                end
                else if (counter >= mock_latency) begin
                    active         <= 1'b0;
                    busy           <= 1'b0;
                    done           <= 1'b1;
                    core_avl_read  <= 1'b0;
                    core_avl_write <= 1'b0;

                    if (!active_is_write) begin
                        cmd_readdata <= mock_rdata_q[rd_index[2:0]];
                        rd_index     <= rd_index + 1;
                    end
                end
                else begin
                    counter <= counter + 1;
                end
            end
        end
    end

endmodule
