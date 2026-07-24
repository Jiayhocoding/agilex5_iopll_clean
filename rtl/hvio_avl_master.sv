module hvio_avl_master (
    input  logic        clk,
    input  logic        rst_n,

    // =========================================================
    // Command interface from upper-level controller
    //
    // cmd_start must be a one-clock pulse.
    //
    // cmd_write:
    //   0 = read
    //   1 = write
    // =========================================================

    input  logic        cmd_start,
    input  logic        cmd_write,
    input  logic [8:0]  cmd_address,
    input  logic [31:0] cmd_writedata,

    output logic [31:0] cmd_readdata,
    output logic        busy,
    output logic        done,
    output logic        error,

    // =========================================================
    // Agilex 5 HVIO IOPLL core_avl interface
    // =========================================================

    output logic [8:0]  core_avl_address,
    output logic        core_avl_read,
    input  logic [7:0]  core_avl_readdata,
    output logic        core_avl_write,
    output logic [7:0]  core_avl_writedata
);

    // =========================================================
    // Transaction states
    // =========================================================

    typedef enum logic [1:0] {
        STATE_IDLE,
        STATE_READ,
        STATE_WRITE,
        STATE_GAP
    } state_t;

    state_t state;

    // Counts transaction cycles 0...9
    logic [3:0] cycle_count;

    // Counts required idle cycles 0...4
    logic [2:0] gap_count;

    logic [31:0] latched_writedata;


    // =========================================================
    // Fixed-cycle Avalon transaction controller
    // =========================================================

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state                  <= STATE_IDLE;
            cycle_count            <= 4'd0;
            gap_count              <= 3'd0;

            latched_writedata      <= 32'd0;
            cmd_readdata           <= 32'd0;

            busy                   <= 1'b0;
            done                   <= 1'b0;
            error                  <= 1'b0;

            core_avl_address       <= 9'd0;
            core_avl_read          <= 1'b0;
            core_avl_write         <= 1'b0;
            core_avl_writedata     <= 8'd0;
        end
        else begin
            // done and error are one-clock pulses
            done  <= 1'b0;
            error <= 1'b0;

            // Reject a new command while a transaction is active
            if ((state != STATE_IDLE) && cmd_start) begin
                error <= 1'b1;
            end

            case (state)

                // =================================================
                // Wait for one command
                // =================================================

                STATE_IDLE: begin
                    busy               <= 1'b0;
                    core_avl_read      <= 1'b0;
                    core_avl_write     <= 1'b0;
                    core_avl_writedata <= 8'h00;

                    if (cmd_start) begin
                        busy              <= 1'b1;
                        cycle_count       <= 4'd0;
                        gap_count         <= 3'd0;

                        core_avl_address  <= cmd_address;
                        latched_writedata <= cmd_writedata;

                        if (cmd_write) begin
                            // Write cycle 0 begins with 0x00
                            core_avl_write     <= 1'b1;
                            core_avl_writedata <= 8'h00;
                            state              <= STATE_WRITE;
                        end
                        else begin
                            // Read cycle 0 begins
                            cmd_readdata  <= 32'd0;
                            core_avl_read <= 1'b1;
                            state         <= STATE_READ;
                        end
                    end
                end


                // =================================================
                // Read timing
                //
                // Cycles 0...4 : invalid, discard
                // Cycle  5     : fixed 0x00, discard
                // Cycle  6     : data[7:0]
                // Cycle  7     : data[15:8]
                // Cycle  8     : data[23:16]
                // Cycle  9     : data[31:24]
                // =================================================

                STATE_READ: begin
                    case (cycle_count)
                        4'd6:
                            cmd_readdata[7:0] <= core_avl_readdata;

                        4'd7:
                            cmd_readdata[15:8] <= core_avl_readdata;

                        4'd8:
                            cmd_readdata[23:16] <= core_avl_readdata;

                        4'd9: begin
                            cmd_readdata[31:24] <= core_avl_readdata;

                            core_avl_read <= 1'b0;
                            gap_count     <= 3'd0;
                            state         <= STATE_GAP;
                        end

                        default: begin
                            // Cycles 0...5 are intentionally ignored
                        end
                    endcase

                    if (cycle_count != 4'd9) begin
                        cycle_count <= cycle_count + 4'd1;
                    end
                end


                // =================================================
                // Write timing
                //
                // Cycles 0...4 : 0x00 preamble
                // Cycle  5     : data[7:0]
                // Cycle  6     : data[15:8]
                // Cycle  7     : data[23:16]
                // Cycle  8     : data[31:24]
                // Cycle  9     : data[31:24] held again
                // =================================================

                STATE_WRITE: begin
                    case (cycle_count)
                        // Cycle 0 → prepare cycle 1
                        4'd0,
                        4'd1,
                        4'd2,
                        4'd3:
                            core_avl_writedata <= 8'h00;

                        // Cycle 4 ends; cycle 5 sends B0
                        4'd4:
                            core_avl_writedata
                                <= latched_writedata[7:0];

                        // Cycle 5 ends; cycle 6 sends B1
                        4'd5:
                            core_avl_writedata
                                <= latched_writedata[15:8];

                        // Cycle 6 ends; cycle 7 sends B2
                        4'd6:
                            core_avl_writedata
                                <= latched_writedata[23:16];

                        // Cycle 7 ends; cycle 8 sends B3
                        4'd7:
                            core_avl_writedata
                                <= latched_writedata[31:24];

                        // Cycle 8 ends; hold B3 for cycle 9
                        4'd8:
                            core_avl_writedata
                                <= latched_writedata[31:24];

                        // Cycle 9 completed
                        4'd9: begin
                            core_avl_write     <= 1'b0;
                            core_avl_writedata <= 8'h00;

                            gap_count <= 3'd0;
                            state     <= STATE_GAP;
                        end

                        default:
                            core_avl_writedata <= 8'h00;
                    endcase

                    if (cycle_count != 4'd9) begin
                        cycle_count <= cycle_count + 4'd1;
                    end
                end


                // =================================================
                // Mandatory five idle cycles
                // =================================================

                STATE_GAP: begin
                    core_avl_read      <= 1'b0;
                    core_avl_write     <= 1'b0;
                    core_avl_writedata <= 8'h00;

                    if (gap_count == 3'd4) begin
                        busy  <= 1'b0;
                        done  <= 1'b1;
                        state <= STATE_IDLE;
                    end
                    else begin
                        gap_count <= gap_count + 3'd1;
                    end
                end


                default: begin
                    state              <= STATE_IDLE;
                    busy               <= 1'b0;
                    core_avl_read       <= 1'b0;
                    core_avl_write      <= 1'b0;
                    core_avl_writedata  <= 8'h00;
                    error              <= 1'b1;
                end

            endcase
        end
    end

endmodule