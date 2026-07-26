module iopll_clean_top #(
    // =========================================================
    // C0 no-op write arming
    //
    // 1'b0 : read-only build.  The FSM performs the enable write
    //        to 0x010, reads 0x05C twice, and stops.  No write to
    //        0x05C is ever issued.  This is the baseline behavior.
    //
    // 1'b1 : no-op write build.  After the two reads of 0x05C
    //        agree, the FSM writes that same value back to 0x05C
    //        unchanged and reads it a third time to confirm the
    //        round trip.
    //
    // The write path byte alignment is still unverified against
    // official documentation: hvio_avl_master presents write data
    // on cycles 5..8 but samples read data on cycles 6..9.  Keep
    // this parameter at 1'b0 until a read-only build has shown a
    // stable readback on hardware.
    // =========================================================
    parameter bit ENABLE_C0_NOOP_WRITE = 1'b0
) (
    input logic CLOCK_50
);

    // =========================================================
    // Reset Release IP
    //
    // ninit_done = 1 : device is not fully in user mode yet
    // ninit_done = 0 : device has entered user mode
    // =========================================================

    logic ninit_done;

    reset_release_core u_reset_release_core (
        .ninit_done (ninit_done)
    );


    // =========================================================
    // Asynchronous assertion, synchronous deassertion
    //
    // ninit_done becoming 1 immediately asserts reset.
    // After ninit_done becomes 0, reset is released only after
    // two rising edges of CLOCK_50.
    // =========================================================

    logic [1:0] reset_sync_ff;
    logic       master_rst_n;

    always_ff @(posedge CLOCK_50 or posedge ninit_done) begin
        if (ninit_done) begin
            reset_sync_ff <= 2'b00;
        end
        else begin
            reset_sync_ff <= {reset_sync_ff[0], 1'b1};
        end
    end

    assign master_rst_n = reset_sync_ff[1];


    // =========================================================
    // IOPLL signals
    // =========================================================

    logic pll_clk_100m;
    logic pll_locked;

    logic [8:0] avl_address;
    logic       avl_read;
    logic [7:0] avl_readdata;
    logic       avl_write;
    logic [7:0] avl_writedata;

    iopll_core u_iopll_core (
        .refclk             (CLOCK_50),
        .locked             (pll_locked),
        .rst                (1'b0),

        .core_avl_address   (avl_address),
        .core_avl_clk       (CLOCK_50),
        .core_avl_read      (avl_read),
        .core_avl_readdata  (avl_readdata),
        .core_avl_write     (avl_write),
        .core_avl_writedata (avl_writedata),

        .outclk_0           (pll_clk_100m)
    );


    // =========================================================
    // Consume the IOPLL output clock in real fabric logic
    //
    // Merely wiring outclk_0 to an otherwise unused internal net is
    // not enough: Quartus can optimize the net away and the Fitter then
    // reports that no IOPLL output clock is connected.  This retained
    // counter is also useful as a SignalTap activity probe.
    // =========================================================

    logic [1:0] pll_clk_reset_sync_ff;
    logic       pll_clk_rst_n;

    always_ff @(posedge pll_clk_100m or posedge ninit_done) begin
        if (ninit_done) begin
            pll_clk_reset_sync_ff <= 2'b00;
        end
        else begin
            pll_clk_reset_sync_ff <= {pll_clk_reset_sync_ff[0], 1'b1};
        end
    end

    assign pll_clk_rst_n = pll_clk_reset_sync_ff[1];

    (* noprune *) logic [31:0] probe_counter;

    always_ff @(posedge pll_clk_100m or negedge pll_clk_rst_n) begin
        if (!pll_clk_rst_n) begin
            probe_counter <= 32'd0;
        end
        else begin
            probe_counter <= probe_counter + 32'd1;
        end
    end


    // =========================================================
    // Synchronize pll_locked into CLOCK_50 control domain
    // =========================================================

    logic pll_locked_meta;
    logic pll_locked_sync;

    always_ff @(posedge CLOCK_50 or negedge master_rst_n) begin
        if (!master_rst_n) begin
            pll_locked_meta <= 1'b0;
            pll_locked_sync <= 1'b0;
        end
        else begin
            pll_locked_meta <= pll_locked;
            pll_locked_sync <= pll_locked_meta;
        end
    end


    // =========================================================
    // Command interface to HVIO fixed-cycle master
    // =========================================================

    logic        cmd_start;
    logic        cmd_write;
    logic [8:0]  cmd_address;
    logic [31:0] cmd_writedata;

    logic [31:0] cmd_readdata;
    logic        avl_busy;
    logic        avl_done;
    logic        avl_error;

    hvio_avl_master u_hvio_avl_master (
        .clk                (CLOCK_50),
        .rst_n              (master_rst_n),

        .cmd_start          (cmd_start),
        .cmd_write          (cmd_write),
        .cmd_address        (cmd_address),
        .cmd_writedata      (cmd_writedata),

        .cmd_readdata       (cmd_readdata),
        .busy               (avl_busy),
        .done               (avl_done),
        .error              (avl_error),

        .core_avl_address   (avl_address),
        .core_avl_read      (avl_read),
        .core_avl_readdata  (avl_readdata),
        .core_avl_write     (avl_write),
        .core_avl_writedata (avl_writedata)
    );


    // =========================================================
    // Loss-of-lock diagnostic
    //
    // These two bits are OBSERVATION ONLY.  They are never read by
    // the sequencer, never gate a transaction, and never trigger a
    // PLL reset, recalibration, or rollback.  Recovery behavior is
    // deliberately deferred to a later stage.
    //
    // The design cannot currently recover from a loss of lock: the
    // PLL reset input is tied inactive and self-reset is disabled
    // in the IP.  Recording the event is the only thing available,
    // and without it the event would pass with no trace at all.
    // =========================================================

    (* noprune *) logic lock_ever_seen;
    (* noprune *) logic lock_lost;

    always_ff @(posedge CLOCK_50 or negedge master_rst_n) begin
        if (!master_rst_n) begin
            lock_ever_seen <= 1'b0;
            lock_lost      <= 1'b0;
        end
        else begin
            if (pll_locked_sync) begin
                lock_ever_seen <= 1'b1;
            end
            else if (lock_ever_seen) begin
                lock_lost <= 1'b1;
            end
        end
    end


    // =========================================================
    // One-time C0 no-op write verification sequence
    //
    // 1. Wait for pll_locked to remain high for 8 CLOCK_50 cycles.
    // 2. Write 0x00000001 to address 0x010.
    //    Repository comments describe this as enabling the HVIO
    //    IOPLL reconfiguration registers.  That meaning is NOT
    //    independently documented anywhere in this repository.
    // 3. Read 0x05C and save it as golden_c0_value.
    // 4. Read 0x05C again and save it as verify_c0_value.
    //    Two full 32-bit identical reads are required before any
    //    write is permitted: writing back a value that could not
    //    be read twice the same way would put an unknown value
    //    into C0.  A mismatch is error_code 6.
    // 5. If ENABLE_C0_NOOP_WRITE is 1'b0, stop here.  No write to
    //    0x05C is issued in this build.
    // 6. If ENABLE_C0_NOOP_WRITE is 1'b1, write golden_c0_value
    //    back to 0x05C unchanged, read 0x05C a third time, and
    //    compare all 32 bits.  A mismatch is error_code 5.
    //
    // This sequence never computes a divider value.  The only
    // value it can write to 0x05C is a value it just read from
    // 0x05C.  No M, N, reset, calibration, or phase register is
    // touched, and no frequency or phase change is performed.
    // =========================================================

    typedef enum logic [3:0] {
        SEQ_BOOT,
        SEQ_ENABLE_START,
        SEQ_ENABLE_WAIT,
        SEQ_READ_GOLDEN_START,
        SEQ_READ_GOLDEN_WAIT,
        SEQ_VERIFY_READ_START,
        SEQ_VERIFY_READ_WAIT,
        SEQ_VERIFY_GOLDEN,
        SEQ_WRITE_SAME_START,
        SEQ_WRITE_SAME_WAIT,
        SEQ_READBACK_START,
        SEQ_READBACK_WAIT,
        SEQ_COMPARE,
        SEQ_COMPLETE,
        SEQ_ERROR
    } seq_state_t;

    (* noprune *) seq_state_t seq_state;

    logic [3:0] lock_stable_count;

    // =========================================================
    // Shared transaction timeout
    //
    // One counter serves every WAIT state.  It is cleared when a
    // transaction is launched and again when avl_done arrives, so
    // each WAIT state always begins its own count from zero.
    //
    // 4096 CLOCK_50 cycles is about 82 us, far beyond the 15-cycle
    // transaction length of hvio_avl_master (10 transfer cycles
    // plus 5 mandatory idle cycles).
    // =========================================================

    localparam logic [11:0] TIMEOUT_LIMIT = 12'd4095;

    (* noprune *) logic [11:0] timeout_counter;

    // =========================================================
    // Error codes.  Latched once and held until master_rst_n.
    // =========================================================

    localparam logic [2:0] ERR_NONE              = 3'd0;
    localparam logic [2:0] ERR_ENABLE_TIMEOUT    = 3'd1;
    localparam logic [2:0] ERR_READ_TIMEOUT      = 3'd2;
    localparam logic [2:0] ERR_WRITE_TIMEOUT     = 3'd3;
    localparam logic [2:0] ERR_READBACK_TIMEOUT  = 3'd4;
    localparam logic [2:0] ERR_READBACK_MISMATCH = 3'd5;
    localparam logic [2:0] ERR_READ_UNSTABLE     = 3'd6;
    localparam logic [2:0] ERR_BUS_PROTOCOL      = 3'd7;

    // Fan-out-free debug registers must be retained for SignalTap.
    // c0_readback, c0_read_valid, register_enable_done,
    // sequence_complete and sequence_error keep their original
    // names so that the existing iopll_first_read.stp still binds.
    (* noprune *) logic [31:0] c0_readback;         // mirror of golden
    (* noprune *) logic [31:0] golden_c0_value;     // read 1 of 0x05C
    (* noprune *) logic [31:0] verify_c0_value;     // read 2 of 0x05C
    (* noprune *) logic [31:0] written_c0_value;    // payload actually sent
    (* noprune *) logic [31:0] readback_c0_value;   // read 3, after write
    (* noprune *) logic        c0_read_valid;
    (* noprune *) logic        register_enable_done;
    (* noprune *) logic        read_stable;         // read 1 == read 2
    (* noprune *) logic        noop_write_issued;
    (* noprune *) logic        noop_match;          // read 3 == golden
    (* noprune *) logic        write_was_armed;     // records build variant
    (* noprune *) logic        sequence_complete;
    (* noprune *) logic        sequence_error;
    (* noprune *) logic [2:0]  error_code;

    always_ff @(posedge CLOCK_50 or negedge master_rst_n) begin
        if (!master_rst_n) begin
            seq_state            <= SEQ_BOOT;
            lock_stable_count    <= 4'd0;
            timeout_counter      <= 12'd0;

            cmd_start            <= 1'b0;
            cmd_write            <= 1'b0;
            cmd_address          <= 9'd0;
            cmd_writedata        <= 32'd0;

            c0_readback          <= 32'd0;
            golden_c0_value      <= 32'd0;
            verify_c0_value      <= 32'd0;
            written_c0_value     <= 32'd0;
            readback_c0_value    <= 32'd0;
            c0_read_valid        <= 1'b0;
            register_enable_done <= 1'b0;
            read_stable          <= 1'b0;
            noop_write_issued    <= 1'b0;
            noop_match           <= 1'b0;
            write_was_armed      <= 1'b0;
            sequence_complete    <= 1'b0;
            sequence_error       <= 1'b0;
            error_code           <= ERR_NONE;
        end
        else begin
            // Default: cmd_start is a one-CLOCK_50-cycle pulse.
            // Every START state overrides this for exactly one cycle;
            // no WAIT state ever asserts it, so a transaction can
            // never be launched twice.
            cmd_start <= 1'b0;

            // Any bus-master protocol error is made sticky.  The
            // error_code guard keeps the first cause latched.
            if (avl_error) begin
                sequence_error <= 1'b1;
                if (seq_state != SEQ_ERROR) begin
                    error_code <= ERR_BUS_PROTOCOL;
                end
                seq_state <= SEQ_ERROR;
            end
            else begin
                case (seq_state)

                    // =================================================
                    // Wait for a stable lock before touching the bus.
                    // =================================================
                    SEQ_BOOT: begin
                        if (!pll_locked_sync) begin
                            lock_stable_count <= 4'd0;
                        end
                        else if (lock_stable_count == 4'd7) begin
                            lock_stable_count <= lock_stable_count;
                            seq_state         <= SEQ_ENABLE_START;
                        end
                        else begin
                            lock_stable_count <= lock_stable_count + 4'd1;
                        end
                    end

                    // =================================================
                    // Enable write to 0x010.
                    // =================================================
                    SEQ_ENABLE_START: begin
                        cmd_write       <= 1'b1;
                        cmd_address     <= 9'h010;
                        cmd_writedata   <= 32'h0000_0001;
                        cmd_start       <= 1'b1;
                        timeout_counter <= 12'd0;
                        seq_state       <= SEQ_ENABLE_WAIT;
                    end

                    SEQ_ENABLE_WAIT: begin
                        if (avl_done) begin
                            register_enable_done <= 1'b1;
                            timeout_counter      <= 12'd0;
                            seq_state            <= SEQ_READ_GOLDEN_START;
                        end
                        else if (timeout_counter == TIMEOUT_LIMIT) begin
                            error_code     <= ERR_ENABLE_TIMEOUT;
                            sequence_error <= 1'b1;
                            seq_state      <= SEQ_ERROR;
                        end
                        else begin
                            timeout_counter <= timeout_counter + 12'd1;
                        end
                    end

                    // =================================================
                    // First read of 0x05C.  Nothing is written here.
                    // =================================================
                    SEQ_READ_GOLDEN_START: begin
                        cmd_write       <= 1'b0;
                        cmd_address     <= 9'h05C;
                        cmd_writedata   <= 32'h0000_0000;
                        cmd_start       <= 1'b1;
                        timeout_counter <= 12'd0;
                        seq_state       <= SEQ_READ_GOLDEN_WAIT;
                    end

                    SEQ_READ_GOLDEN_WAIT: begin
                        if (avl_done) begin
                            golden_c0_value <= cmd_readdata;
                            c0_readback     <= cmd_readdata;
                            c0_read_valid   <= 1'b1;
                            timeout_counter <= 12'd0;
                            seq_state       <= SEQ_VERIFY_READ_START;
                        end
                        else if (timeout_counter == TIMEOUT_LIMIT) begin
                            error_code     <= ERR_READ_TIMEOUT;
                            sequence_error <= 1'b1;
                            seq_state      <= SEQ_ERROR;
                        end
                        else begin
                            timeout_counter <= timeout_counter + 12'd1;
                        end
                    end

                    // =================================================
                    // Second read of 0x05C, still before any write.
                    // =================================================
                    SEQ_VERIFY_READ_START: begin
                        cmd_write       <= 1'b0;
                        cmd_address     <= 9'h05C;
                        cmd_writedata   <= 32'h0000_0000;
                        cmd_start       <= 1'b1;
                        timeout_counter <= 12'd0;
                        seq_state       <= SEQ_VERIFY_READ_WAIT;
                    end

                    SEQ_VERIFY_READ_WAIT: begin
                        if (avl_done) begin
                            verify_c0_value <= cmd_readdata;
                            timeout_counter <= 12'd0;
                            seq_state       <= SEQ_VERIFY_GOLDEN;
                        end
                        else if (timeout_counter == TIMEOUT_LIMIT) begin
                            error_code     <= ERR_READ_TIMEOUT;
                            sequence_error <= 1'b1;
                            seq_state      <= SEQ_ERROR;
                        end
                        else begin
                            timeout_counter <= timeout_counter + 12'd1;
                        end
                    end

                    // =================================================
                    // Read stability gate and build-variant branch.
                    //
                    // This is the ONLY state with an edge into
                    // SEQ_WRITE_SAME_START, and that edge is guarded
                    // by ENABLE_C0_NOOP_WRITE.  With the parameter at
                    // 1'b0 the branch is a constant-false condition,
                    // so no reachable path issues a write to 0x05C.
                    // =================================================
                    SEQ_VERIFY_GOLDEN: begin
                        write_was_armed <= ENABLE_C0_NOOP_WRITE;

                        if (golden_c0_value != verify_c0_value) begin
                            error_code     <= ERR_READ_UNSTABLE;
                            sequence_error <= 1'b1;
                            seq_state      <= SEQ_ERROR;
                        end
                        else begin
                            read_stable <= 1'b1;

                            if (ENABLE_C0_NOOP_WRITE) begin
                                seq_state <= SEQ_WRITE_SAME_START;
                            end
                            else begin
                                sequence_complete <= 1'b1;
                                seq_state         <= SEQ_COMPLETE;
                            end
                        end
                    end

                    // =================================================
                    // The only write this design ever makes to 0x05C.
                    //
                    // The payload is a direct copy of golden_c0_value.
                    // No divider is recomputed and no bit is altered.
                    // =================================================
                    SEQ_WRITE_SAME_START: begin
                        cmd_write         <= 1'b1;
                        cmd_address       <= 9'h05C;
                        cmd_writedata     <= golden_c0_value;
                        written_c0_value  <= golden_c0_value;
                        cmd_start         <= 1'b1;
                        noop_write_issued <= 1'b1;
                        timeout_counter   <= 12'd0;
                        seq_state         <= SEQ_WRITE_SAME_WAIT;
                    end

                    SEQ_WRITE_SAME_WAIT: begin
                        if (avl_done) begin
                            timeout_counter <= 12'd0;
                            seq_state       <= SEQ_READBACK_START;
                        end
                        else if (timeout_counter == TIMEOUT_LIMIT) begin
                            error_code     <= ERR_WRITE_TIMEOUT;
                            sequence_error <= 1'b1;
                            seq_state      <= SEQ_ERROR;
                        end
                        else begin
                            timeout_counter <= timeout_counter + 12'd1;
                        end
                    end

                    // =================================================
                    // Third read of 0x05C, after the no-op write.
                    // =================================================
                    SEQ_READBACK_START: begin
                        cmd_write       <= 1'b0;
                        cmd_address     <= 9'h05C;
                        cmd_writedata   <= 32'h0000_0000;
                        cmd_start       <= 1'b1;
                        timeout_counter <= 12'd0;
                        seq_state       <= SEQ_READBACK_WAIT;
                    end

                    SEQ_READBACK_WAIT: begin
                        if (avl_done) begin
                            readback_c0_value <= cmd_readdata;
                            timeout_counter   <= 12'd0;
                            seq_state         <= SEQ_COMPARE;
                        end
                        else if (timeout_counter == TIMEOUT_LIMIT) begin
                            error_code     <= ERR_READBACK_TIMEOUT;
                            sequence_error <= 1'b1;
                            seq_state      <= SEQ_ERROR;
                        end
                        else begin
                            timeout_counter <= timeout_counter + 12'd1;
                        end
                    end

                    // =================================================
                    // Full 32-bit equality.  No masking, no partial
                    // field compare.
                    // =================================================
                    SEQ_COMPARE: begin
                        if (golden_c0_value == readback_c0_value) begin
                            noop_match        <= 1'b1;
                            sequence_complete <= 1'b1;
                            seq_state         <= SEQ_COMPLETE;
                        end
                        else begin
                            error_code     <= ERR_READBACK_MISMATCH;
                            sequence_error <= 1'b1;
                            seq_state      <= SEQ_ERROR;
                        end
                    end

                    SEQ_COMPLETE: begin
                        // Hold all captured results for SignalTap.
                        sequence_complete <= 1'b1;
                    end

                    SEQ_ERROR: begin
                        // Stop permanently.  error_code is not touched
                        // here, so the first latched cause is held
                        // until master_rst_n.  A new FPGA
                        // configuration resets it.
                        sequence_error <= 1'b1;
                    end

                    default: begin
                        sequence_error <= 1'b1;
                        seq_state      <= SEQ_ERROR;
                    end

                endcase
            end
        end
    end

endmodule
