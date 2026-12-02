// board_top.sv
// Board wrapper for the tensor accelerator (M8 step 5): a self-checking demo
// that needs no host, no buttons and no UART. After configuration it
//   1. holds a power-on reset for 16 clock cycles,
//   2. loads a fixed test matrix pair (A and B, built into the design) into the
//      operand buffers,
//   3. runs one job on the tensor_core,
//   4. compares every result row with the expected product (also built in),
//   5. shows the verdict on one LED (led_n, active low):
//        off            = not finished yet (or the board is not configured)
//        steady on      = PASS: all rows matched
//        blinking       = FAIL: wrong result, missing rows, job rejected, or no
//                         answer within TIMEOUT_CYCLES (watchdog)
//
// Test data (A is ROWS x K_DEPTH, B is K_DEPTH x COLS, small signed numbers):
//   A[r][k] = ((r*7 + k*3 + 1) mod 13) - 6        range -6 .. 6
//   B[k][c] = ((k*5 + c*11 + 2) mod 17) - 8       range -8 .. 8
// The expected C = A x B is worked out when the design is built (a constant
// function), so no reference hardware is needed.
//
// The clock goes straight to the core: on a 25 MHz board oscillator the design
// has a large timing margin. A PLL for higher clocks is a later, optional step.
//
// INJECT_FAULT = 1 flips one bit of the expected result so the demo MUST report
// FAIL; it exists only to prove the FAIL path works (testbench) and stays 0.
module board_top #(
    parameter ROWS           = 4,
    parameter COLS           = 4,
    parameter DATA_WIDTH     = 8,
    parameter ACC_WIDTH      = 32,
    parameter K_DEPTH        = 16,
    parameter RAM_STYLE      = "auto",
    parameter INJECT_FAULT   = 0,
    parameter TIMEOUT_CYCLES = 4 * (K_DEPTH + ROWS + COLS) + 64,
    parameter BLINK_BIT      = 21,      // blink rate: clk / 2^(BLINK_BIT+1)
    localparam ADDR_W        = (K_DEPTH > 1) ? $clog2(K_DEPTH) : 1,
    localparam K_W           = $clog2(K_DEPTH + 1),
    localparam M_W           = $clog2(ROWS + 1),
    localparam N_W           = $clog2(COLS + 1),
    localparam T_W           = $clog2(TIMEOUT_CYCLES + 1) + 1
)(
    input  logic clk,
    output logic led_n
);

    initial begin
        if (DATA_WIDTH < 5)
            $fatal(1, "board_top: DATA_WIDTH (%0d) must be >= 5 (test data reaches +-8)", DATA_WIDTH);
        if (TIMEOUT_CYCLES < 1)
            $fatal(1, "board_top: TIMEOUT_CYCLES (%0d) must be >= 1", TIMEOUT_CYCLES);
    end

    // ------------------------------------------------------------------
    // Built-in test data, all constants fixed when the design is built
    // ------------------------------------------------------------------
    function automatic int a_val(input int r, input int k);
        a_val = ((r * 7 + k * 3 + 1) % 13) - 6;
    endfunction

    function automatic int b_val(input int k, input int c);
        b_val = ((k * 5 + c * 11 + 2) % 17) - 8;
    endfunction

    // Flat vectors: element (x, y) sits at bit (x*Y + y) * W
    function automatic logic [K_DEPTH*ROWS*DATA_WIDTH-1:0] build_a();
        integer k, r;
        logic [K_DEPTH*ROWS*DATA_WIDTH-1:0] v;
        v = '0;
        for (k = 0; k < K_DEPTH; k = k + 1)
            for (r = 0; r < ROWS; r = r + 1)
                v[(k * ROWS + r) * DATA_WIDTH +: DATA_WIDTH] = DATA_WIDTH'(a_val(r, k));
        build_a = v;
    endfunction

    function automatic logic [K_DEPTH*COLS*DATA_WIDTH-1:0] build_b();
        integer k, c;
        logic [K_DEPTH*COLS*DATA_WIDTH-1:0] v;
        v = '0;
        for (k = 0; k < K_DEPTH; k = k + 1)
            for (c = 0; c < COLS; c = c + 1)
                v[(k * COLS + c) * DATA_WIDTH +: DATA_WIDTH] = DATA_WIDTH'(b_val(k, c));
        build_b = v;
    endfunction

    function automatic logic [ROWS*COLS*ACC_WIDTH-1:0] build_c();
        integer r, c, k, sum;
        logic [ROWS*COLS*ACC_WIDTH-1:0] v;
        v = '0;
        for (r = 0; r < ROWS; r = r + 1)
            for (c = 0; c < COLS; c = c + 1) begin
                sum = 0;
                for (k = 0; k < K_DEPTH; k = k + 1)
                    sum = sum + a_val(r, k) * b_val(k, c);
                if (INJECT_FAULT != 0 && r == 0 && c == 0)
                    sum = sum ^ 1;
                v[(r * COLS + c) * ACC_WIDTH +: ACC_WIDTH] = ACC_WIDTH'(sum);
            end
        build_c = v;
    endfunction

    localparam logic [K_DEPTH*ROWS*DATA_WIDTH-1:0] ROM_A = build_a();
    localparam logic [K_DEPTH*COLS*DATA_WIDTH-1:0] ROM_B = build_b();
    localparam logic [ROWS*COLS*ACC_WIDTH-1:0]     ROM_C = build_c();

    // ------------------------------------------------------------------
    // Power-on reset: low for 16 clock cycles after configuration. The core
    // uses a synchronous reset, so the clock must be running (it is).
    // ------------------------------------------------------------------
    logic [4:0] por_cnt = '0;
    logic       rst_n;

    assign rst_n = por_cnt[4];      // goes high after 16 clock edges and stays high

    always_ff @(posedge clk)
        if (!rst_n) por_cnt <= por_cnt + 1'b1;

    // ------------------------------------------------------------------
    // The accelerator
    // ------------------------------------------------------------------
    logic                                       ld_en;
    logic [ADDR_W-1:0]                          ld_addr;
    logic signed [ROWS-1:0][DATA_WIDTH-1:0]     ld_a;
    logic signed [COLS-1:0][DATA_WIDTH-1:0]     ld_b;
    logic                                       job_start;
    logic                                       job_err;
    logic                                       res_valid;
    logic [M_W-1:0]                             res_row;
    logic signed [COLS-1:0][ACC_WIDTH-1:0]      res_data;
    logic                                       res_last;

    tensor_core #(
        .ROWS      (ROWS),
        .COLS      (COLS),
        .DATA_WIDTH(DATA_WIDTH),
        .ACC_WIDTH (ACC_WIDTH),
        .K_DEPTH   (K_DEPTH),
        .RAM_STYLE (RAM_STYLE)
    ) u_core (
        .clk           (clk),
        .rst_n         (rst_n),
        .ld_en         (ld_en),
        .ld_addr       (ld_addr),
        .ld_a          (ld_a),
        .ld_b          (ld_b),
        .ld_bank       (1'b0),
        .job_start     (job_start),
        .cfg_k         (K_W'(K_DEPTH)),
        .cfg_m         (M_W'(ROWS)),
        .cfg_n         (N_W'(COLS)),
        .cfg_accumulate(1'b0),
        .cfg_emit      (1'b1),
        .cfg_bank      (1'b0),
        .busy          (),
        .job_done      (),
        .job_err       (job_err),
        .res_valid     (res_valid),
        .res_row       (res_row),
        .res_data      (res_data),
        .res_last      (res_last)
    );

    // ------------------------------------------------------------------
    // Sequencer: LOAD -> START -> WAIT (compare rows) -> PASS or FAIL
    // ------------------------------------------------------------------
    typedef enum logic [2:0] {S_LOAD, S_START, S_WAIT, S_PASS, S_FAIL} state_t;
    state_t state;

    logic [ADDR_W-1:0] k_idx;       // slice being loaded
    logic [T_W-1:0]    timer;       // watchdog
    logic [M_W-1:0]    rows_seen;   // result rows compared so far
    logic              bad_r;       // a row did not match

    assign ld_en     = rst_n && (state == S_LOAD);
    assign ld_addr   = k_idx;
    assign ld_a      = ROM_A[(k_idx * ROWS) * DATA_WIDTH +: ROWS * DATA_WIDTH];
    assign ld_b      = ROM_B[(k_idx * COLS) * DATA_WIDTH +: COLS * DATA_WIDTH];
    assign job_start = (state == S_START);

    // Expected row for the row on the result stream
    logic [COLS*ACC_WIDTH-1:0] exp_row;
    logic                      row_bad;
    logic                      bad_next;
    logic [M_W-1:0]            rows_next;

    assign exp_row   = (res_row < ROWS) ? ROM_C[(res_row * COLS) * ACC_WIDTH +: COLS * ACC_WIDTH] : '0;
    assign row_bad   = res_valid && (res_data != exp_row);
    assign bad_next  = bad_r || row_bad;
    assign rows_next = rows_seen + M_W'(res_valid);

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state     <= S_LOAD;
            k_idx     <= '0;
            timer     <= '0;
            rows_seen <= '0;
            bad_r     <= 1'b0;
        end else begin
            case (state)
                S_LOAD: begin
                    if (k_idx == ADDR_W'(K_DEPTH - 1)) state <= S_START;
                    else                               k_idx <= k_idx + 1'b1;
                end

                S_START: begin
                    timer <= '0;
                    state <= S_WAIT;
                end

                S_WAIT: begin
                    timer     <= timer + 1'b1;
                    rows_seen <= rows_next;
                    bad_r     <= bad_next;
                    if (job_err || timer == T_W'(TIMEOUT_CYCLES))
                        state <= S_FAIL;
                                        else if (res_last) begin
                        if (bad_next || rows_next != M_W'(ROWS)) state <= S_FAIL;
                        else                                     state <= S_PASS;
                    end
                end

                default: ;      // S_PASS / S_FAIL: stay until the next reset
            endcase
        end
    end

    // ------------------------------------------------------------------
    // LED: steady on = PASS, blinking = FAIL, off otherwise
    // ------------------------------------------------------------------
    logic [BLINK_BIT:0] blink;
    logic               st_pass, st_fail, led_on;

    assign st_pass = (state == S_PASS);
    assign st_fail = (state == S_FAIL);
    assign led_on  = st_pass | (st_fail & blink[BLINK_BIT]);
    assign led_n   = ~led_on;

    always_ff @(posedge clk)
        if (!rst_n) blink <= '0;
        else        blink <= blink + 1'b1;

endmodule