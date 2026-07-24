module iopll_clean_top (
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
    // One-time safe startup sequence
    //
    // 1. Wait for pll_locked to remain high for 8 CLOCK_50 cycles.
    // 2. Write 0x00000001 to address 0x010.
    //    This enables the HVIO IOPLL reconfiguration registers.
    // 3. Read C0 from address 0x05C.
    // 4. Save the readback permanently for SignalTap.
    //
    // This sequence DOES NOT write C0, M, N, reset, calibration,
    // or phase settings. PLL output remains at its generated value.
    // =========================================================

    typedef enum logic [2:0] {
        SEQ_WAIT_LOCK,
        SEQ_START_ENABLE,
        SEQ_WAIT_ENABLE,
        SEQ_START_READ,
        SEQ_WAIT_READ,
        SEQ_COMPLETE,
        SEQ_ERROR
    } seq_state_t;

    seq_state_t seq_state;

    logic [3:0] lock_stable_count;

    // Fan-out-free debug registers must be retained for SignalTap.
    (* noprune *) logic [31:0] c0_readback;
    (* noprune *) logic        c0_read_valid;
    (* noprune *) logic        register_enable_done;
    (* noprune *) logic        sequence_complete;
    (* noprune *) logic        sequence_error;

    always_ff @(posedge CLOCK_50 or negedge master_rst_n) begin
        if (!master_rst_n) begin
            seq_state            <= SEQ_WAIT_LOCK;
            lock_stable_count    <= 4'd0;

            cmd_start            <= 1'b0;
            cmd_write            <= 1'b0;
            cmd_address          <= 9'd0;
            cmd_writedata        <= 32'd0;

            c0_readback          <= 32'd0;
            c0_read_valid        <= 1'b0;
            register_enable_done <= 1'b0;
            sequence_complete    <= 1'b0;
            sequence_error       <= 1'b0;
        end
        else begin
            // Default: cmd_start is a one-CLOCK_50-cycle pulse.
            cmd_start <= 1'b0;

            // Any bus-master protocol error is made sticky.
            if (avl_error) begin
                sequence_error <= 1'b1;
                seq_state      <= SEQ_ERROR;
            end
            else begin
                case (seq_state)

                    SEQ_WAIT_LOCK: begin
                        if (!pll_locked_sync) begin
                            lock_stable_count <= 4'd0;
                        end
                        else if (lock_stable_count == 4'd7) begin
                            lock_stable_count <= lock_stable_count;
                            seq_state         <= SEQ_START_ENABLE;
                        end
                        else begin
                            lock_stable_count <= lock_stable_count + 4'd1;
                        end
                    end

                    // Present command fields and raise cmd_start for one cycle.
                    SEQ_START_ENABLE: begin
                        cmd_write     <= 1'b1;
                        cmd_address   <= 9'h010;
                        cmd_writedata <= 32'h0000_0001;
                        cmd_start     <= 1'b1;
                        seq_state     <= SEQ_WAIT_ENABLE;
                    end

                    SEQ_WAIT_ENABLE: begin
                        if (avl_done) begin
                            register_enable_done <= 1'b1;
                            seq_state            <= SEQ_START_READ;
                        end
                    end

                    // C0 read only. No divide/phase register is written.
                    SEQ_START_READ: begin
                        cmd_write     <= 1'b0;
                        cmd_address   <= 9'h05C;
                        cmd_writedata <= 32'h0000_0000;
                        cmd_start     <= 1'b1;
                        seq_state     <= SEQ_WAIT_READ;
                    end

                    SEQ_WAIT_READ: begin
                        if (avl_done) begin
                            c0_readback       <= cmd_readdata;
                            c0_read_valid     <= 1'b1;
                            sequence_complete <= 1'b1;
                            seq_state         <= SEQ_COMPLETE;
                        end
                    end

                    SEQ_COMPLETE: begin
                        // Hold all captured results for SignalTap.
                        sequence_complete <= 1'b1;
                    end

                    SEQ_ERROR: begin
                        // Stop permanently. A new FPGA configuration resets it.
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
