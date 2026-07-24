`timescale 1ns/1ps

module tb_hvio_avl_master;

    logic clk = 1'b0;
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

    always #10 clk = ~clk;  // 50 MHz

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

    // Model read-return timing:
    // first 5 samples invalid, then 00, 78, 56, 34, 12.
    integer read_sample;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            read_sample <= 0;
        end
        else if (core_avl_read) begin
            read_sample <= read_sample + 1;
        end
        else begin
            read_sample <= 0;
        end
    end

    // Drive each byte during the full cycle before the DUT samples it.
    always_comb begin
        case (read_sample)
            0, 1, 2, 3, 4: core_avl_readdata = 8'hXX;
            5:             core_avl_readdata = 8'h00;
            6:             core_avl_readdata = 8'h78;
            7:             core_avl_readdata = 8'h56;
            8:             core_avl_readdata = 8'h34;
            9:             core_avl_readdata = 8'h12;
            default:       core_avl_readdata = 8'hXX;
        endcase
    end

    integer write_cycle;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            write_cycle <= 0;
        end
        else if (core_avl_write) begin
            case (write_cycle)
                0, 1, 2, 3, 4:
                    assert (core_avl_writedata == 8'h00)
                    else $fatal(1, "Write preamble error at cycle %0d", write_cycle);

                5:
                    assert (core_avl_writedata == 8'h01)
                    else $fatal(1, "B0 error");

                6:
                    assert (core_avl_writedata == 8'h00)
                    else $fatal(1, "B1 error");

                7:
                    assert (core_avl_writedata == 8'h00)
                    else $fatal(1, "B2 error");

                8, 9:
                    assert (core_avl_writedata == 8'h00)
                    else $fatal(1, "B3/hold error");
            endcase
            write_cycle <= write_cycle + 1;
        end
        else begin
            write_cycle <= 0;
        end
    end

    initial begin
        cmd_start     = 1'b0;
        cmd_write     = 1'b0;
        cmd_address   = 9'd0;
        cmd_writedata = 32'd0;

        repeat (3) @(posedge clk);
        rst_n = 1'b1;

        // Enable register access: address 0x10, data bit 0 = 1.
        pulse_command(1'b1, 9'h010, 32'h0000_0001);
        wait (done);
        assert (!error) else $fatal(1, "Unexpected write error");

        // Read C0.
        pulse_command(1'b0, 9'h05C, 32'h0000_0000);
        wait (done);
        assert (!error) else $fatal(1, "Unexpected read error");
        assert (cmd_readdata == 32'h1234_5678)
            else $fatal(1, "Readback mismatch: %08h", cmd_readdata);

        $display("PASS: fixed-cycle write/read protocol verified");
        repeat (5) @(posedge clk);
        $finish;
    end

endmodule
