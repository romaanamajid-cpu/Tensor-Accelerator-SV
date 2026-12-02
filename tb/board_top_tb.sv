// board_top_tb.sv
// Testbench for the board wrapper (fpga/board_top.sv, M8 step 5).
//
// Several cases of board_top run side by side on one clock. For each case the
// testbench works out the expected product ITSELF (its own loops, not the
// wrapper's built-in table) and checks:
//   1. the wrapper's verdict (PASS or FAIL) is the expected one
//   2. every row the core streams out equals the testbench's own product
//   3. the core streamed exactly ROWS rows (one job, nothing missing or extra)
//   4. the LED matches the verdict: steady low (on) for PASS, both levels
//      seen for FAIL (blinking)
//   5. the power-on reset is low for exactly 16 cycles
//   6. the operand load wrote exactly K_DEPTH slices and exactly one job was
//      started
//   7. no job_err pulse in the cases that must work
// Cases: the default 4x4, a deliberately wrong expected value (must FAIL), a
// too-short watchdog (must FAIL), and odd shapes (2x3 with K=5, 1x1 with K=1,
// 3x2 with K=7 and a 20-bit accumulator).
// Run (from the repo root):
//   iverilog -g2012 -o sim/board_top.vvp rtl/mac_unit.sv rtl/mac_pe.sv rtl/mac_array.sv rtl/skew_buffer.sv rtl/matrix_engine.sv rtl/operand_buffer.sv rtl/tile_ctrl.sv rtl/tensor_core.sv fpga/board_top.sv tb/board_top_tb.sv && vvp sim/board_top.vvp
`timescale 1ns/1ps

module board_top_case #(
    parameter ROWS           = 4,
    parameter COLS           = 4,
    parameter DATA_WIDTH     = 8,
    parameter ACC_WIDTH      = 32,
    parameter K_DEPTH        = 16,
    parameter INJECT_FAULT   = 0,
    parameter TIMEOUT_CYCLES = 4 * (K_DEPTH + ROWS + COLS) + 64,
    parameter EXPECT_PASS    = 1,
    parameter NAME           = "case",
    parameter RUN_CYCLES     = 1500
)(
    input  logic clk,
    output logic finished,
    output int   checks,
    output int   fails
);

    logic led_n;

    board_top #(
        .ROWS          (ROWS),
        .COLS          (COLS),
        .DATA_WIDTH    (DATA_WIDTH),
        .ACC_WIDTH     (ACC_WIDTH),
        .K_DEPTH       (K_DEPTH),
        .INJECT_FAULT  (INJECT_FAULT),
        .TIMEOUT_CYCLES(TIMEOUT_CYCLES),
        .BLINK_BIT     (2)              // fast blink so the test is short
    ) dut (
        .clk  (clk),
        .led_n(led_n)
    );

    // Expected product, worked out independently of the wrapper
    int exp_c [ROWS][COLS];

    initial begin
        for (int r = 0; r < ROWS; r++)
            for (int c = 0; c < COLS; c++) begin
                exp_c[r][c] = 0;
                for (int k = 0; k < K_DEPTH; k++)
                    exp_c[r][c] += (((r * 7 + k * 3 + 1) % 13) - 6) *
                                   (((k * 5 + c * 11 + 2) % 17) - 8);
            end
    end

    // Monitors
    int cyc, rows_cnt, row_errs, rst_low, ld_cnt, start_cnt, err_cnt;
    int low_seen, high_seen;

    initial begin
        cyc = 0; rows_cnt = 0; row_errs = 0; rst_low = 0;
        ld_cnt = 0; start_cnt = 0; err_cnt = 0; low_seen = 0; high_seen = 0;
        finished = 0; checks = 0; fails = 0;
    end

    always @(posedge clk) begin
        cyc <= cyc + 1;
        if (dut.rst_n === 1'b0) rst_low <= rst_low + 1;
        if (dut.ld_en === 1'b1 && dut.u_core.busy === 1'b0) ld_cnt <= ld_cnt + 1;
        if (dut.job_start === 1'b1) start_cnt <= start_cnt + 1;
        if (dut.job_err === 1'b1)   err_cnt <= err_cnt + 1;
        if (dut.u_core.res_valid === 1'b1) begin
            rows_cnt <= rows_cnt + 1;
            for (int c = 0; c < COLS; c++)
                if (dut.u_core.res_data[c] !== ACC_WIDTH'(exp_c[dut.u_core.res_row][c]))
                    row_errs <= row_errs + 1;
        end
        // LED levels over the last 200 cycles of the run
        if (cyc >= RUN_CYCLES - 200) begin
            if (led_n === 1'b0) low_seen  <= low_seen + 1;
            if (led_n === 1'b1) high_seen <= high_seen + 1;
        end
    end

    task automatic check(input bit ok, input string what);
        checks++;
        if (!ok) begin
            fails++;
            $display("FAIL [%0s]: %0s", NAME, what);
        end
    endtask

    initial begin
        repeat (RUN_CYCLES) @(posedge clk);
        #1;
        if (EXPECT_PASS != 0) begin
            check(dut.st_pass === 1'b1 && dut.st_fail === 1'b0, "verdict should be PASS");
            check(low_seen == 200 && high_seen == 0,           "LED should be steady on (led_n low)");
            check(err_cnt == 0,                                "unexpected job_err pulse");
        end else begin
            check(dut.st_fail === 1'b1 && dut.st_pass === 1'b0, "verdict should be FAIL");
            check(low_seen > 0 && high_seen > 0,               "LED should blink");
            check(1'b1,                                        "(job_err not checked in a FAIL case)");
        end
        check(row_errs == 0,           "a streamed row differs from the testbench product");
        check(rows_cnt == ROWS,        "core did not stream exactly ROWS rows");
        check(rst_low == 16,           "power-on reset should be low for exactly 16 cycles");
        check(ld_cnt == K_DEPTH && start_cnt == 1, "expected K_DEPTH loads and exactly one job_start");
        $display("  %0s: %0d checks, %0d failed (rows=%0d, loads=%0d)", NAME, checks, fails, rows_cnt, ld_cnt);
        finished = 1;
    end

endmodule

module board_top_tb;
    logic clk = 0;
    always #20 clk = ~clk;      // 25 MHz, the board oscillator

    localparam N = 6;
    logic finished [N];
    int   checks   [N];
    int   fails    [N];

    board_top_case #(.NAME("default 4x4"))
        c0 (.clk(clk), .finished(finished[0]), .checks(checks[0]), .fails(fails[0]));
    board_top_case #(.NAME("wrong expected value"), .INJECT_FAULT(1), .EXPECT_PASS(0))
        c1 (.clk(clk), .finished(finished[1]), .checks(checks[1]), .fails(fails[1]));
    board_top_case #(.NAME("watchdog too short"), .TIMEOUT_CYCLES(5), .EXPECT_PASS(0))
        c2 (.clk(clk), .finished(finished[2]), .checks(checks[2]), .fails(fails[2]));
    board_top_case #(.NAME("2x3 K=5"), .ROWS(2), .COLS(3), .K_DEPTH(5))
        c3 (.clk(clk), .finished(finished[3]), .checks(checks[3]), .fails(fails[3]));
    board_top_case #(.NAME("1x1 K=1"), .ROWS(1), .COLS(1), .K_DEPTH(1))
        c4 (.clk(clk), .finished(finished[4]), .checks(checks[4]), .fails(fails[4]));
    board_top_case #(.NAME("3x2 K=7 acc20"), .ROWS(3), .COLS(2), .K_DEPTH(7), .ACC_WIDTH(20))
        c5 (.clk(clk), .finished(finished[5]), .checks(checks[5]), .fails(fails[5]));

    int total_checks, total_fails;

    initial begin
        wait (finished[0] && finished[1] && finished[2] && finished[3] && finished[4] && finished[5]);
        total_checks = 0; total_fails = 0;
        for (int i = 0; i < N; i++) begin
            total_checks += checks[i];
            total_fails  += fails[i];
        end
        $display("==============================================");
        $display("SUMMARY: %0d / %0d checks passed (%0d failed)",
                  total_checks - total_fails, total_checks, total_fails);
        if (total_fails == 0) $display("RESULT: PASS");
        else                  $display("RESULT: FAIL (%0d failed checks)", total_fails);
        $display("Testbench complete.");
        $finish;
    end
endmodule