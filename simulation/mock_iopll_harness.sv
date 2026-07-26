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
// Mock HVIO bus master
//
// Replaces rtl/hvio_avl_master.sv.  The real master always
// produces done from its own free-running counters, so a
// timeout can never occur with it in place.  This mock exposes
// a stall control precisely so that the timeout paths in
// iopll_clean_top become reachable and testable.
//
// Controls (driven hierarchically by the testbench):
//   mock_stall        1 = never assert done
//   mock_error_req    1 = assert error on the next active cycle
//   mock_latency      cycles from cmd_start to done
//   mock_rdata_q[0:7] read data returned, in transaction order
//
// Observations:
//   rd_index          number of reads completed
//   wr_count_05c      number of writes issued to address 0x05C
//   last_wr_data      payload of the most recent write
//   last_wr_addr      address of the most recent write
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

    integer      counter;
    reg          active;
    reg          active_is_write;
    reg [8:0]    active_addr;
    reg [31:0]   active_data;

    initial begin : init_q
        integer k;
        for (k = 0; k < 8; k = k + 1) mock_rdata_q[k] = 32'h0000_0000;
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
        end
        else begin
            done  <= 1'b0;
            error <= 1'b0;

            // Injected protocol error, one cycle.
            if (mock_error_req) begin
                error <= 1'b1;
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

                    if (cmd_write) begin
                        last_wr_data <= cmd_writedata;
                        last_wr_addr <= cmd_address;
                        if (cmd_address == 9'h05C)
                            wr_count_05c <= wr_count_05c + 1;
                    end
                end
            end
            else begin
                if (mock_stall) begin
                    // Transaction never finishes: exercises the
                    // timeout guards in iopll_clean_top.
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
