// workload_tb.sv  (M10 step 3)
// Runs ONE whole matrix multiply C[MxN] = A[MxK] * B[KxN] on tensor_core, the way a
// host would: tile the output by ROWS x COLS, split K into chunks of at most K_DEPTH
// (first chunk clears, later chunks accumulate, only the last chunk emits), load
// operands, start jobs, read the rows back. Measurement only: the RTL is untouched.
//
// Host schedule:
//   PING_PONG=0: for each job, load its slices into the single bank with the last
//                load in the same cycle as job_start (load-and-go), wait until idle.
//   PING_PONG=1: job 0 is loaded first; then each job starts and, while it runs, the
//                next job's operands are loaded into the other bank.
// Reported: total cycles from the first load to the first idle cycle after the last
// job, compared with a closed-form model built from the M9 cycle formulas.
// Every result row is checked against a golden model, every C element must be
// produced exactly once, and no job_err is allowed.
//
// Run (repo root; note the extra -P lines for other sizes):
//   iverilog -g2012 -Pworkload_tb.ROWS=4 -Pworkload_tb.COLS=4 -Pworkload_tb.PING_PONG=1 \
//     -o sim/workload.vvp rtl/mac_unit.sv rtl/mac_pe.sv rtl/mac_array.sv rtl/skew_buffer.sv \
//     rtl/matrix_engine.sv rtl/operand_buffer.sv rtl/tile_ctrl.sv rtl/tensor_core.sv \
//     tb/workload_tb.sv && vvp sim/workload.vvp
module workload_tb #(
    parameter ROWS       = 4,
    parameter COLS       = 4,
    parameter DATA_WIDTH = 8,
    parameter ACC_WIDTH  = 32,
    parameter K_DEPTH    = 16,
    parameter PING_PONG  = 0,
    parameter M          = 32,
    parameter N          = 32,
    parameter K          = 32
);
    localparam ADDR_W = (K_DEPTH > 1) ? $clog2(K_DEPTH) : 1;
    localparam K_W    = $clog2(K_DEPTH + 1);
    localparam M_W    = $clog2(ROWS + 1);
    localparam N_W    = $clog2(COLS + 1);
    localparam NTI    = (M + ROWS - 1) / ROWS;
    localparam NTJ    = (N + COLS - 1) / COLS;
    localparam NCH    = (K + K_DEPTH - 1) / K_DEPTH;
    localparam NJOBS  = NTI * NTJ * NCH;

    initial begin
        if (M < 1 || N < 1 || K < 1) $fatal(1, "workload_tb: M, N, K must be >= 1");
        if (DATA_WIDTH < 2 || DATA_WIDTH > 16) $fatal(1, "workload_tb: DATA_WIDTH must be 2..16");
        if (ACC_WIDTH < 2*DATA_WIDTH + $clog2(K) + 1)
            $fatal(1, "workload_tb: ACC_WIDTH too small for a wrap-free full-K sum");
    end

    logic clk = 0;
    logic rst_n = 0;
    always #5 clk = ~clk;

    logic                                   ld_en = 0;
    logic [ADDR_W-1:0]                      ld_addr = '0;
    logic signed [ROWS-1:0][DATA_WIDTH-1:0] ld_a = '0;
    logic signed [COLS-1:0][DATA_WIDTH-1:0] ld_b = '0;
    logic                                   ld_bank = 0;
    logic                                   job_start = 0;
    logic [K_W-1:0]                         cfg_k = '0;
    logic [M_W-1:0]                         cfg_m = '0;
    logic [N_W-1:0]                         cfg_n = '0;
    logic                                   cfg_accumulate = 0;
    logic                                   cfg_emit = 1;
    logic                                   cfg_bank = 0;
    wire                                    busy, job_done, job_err, res_valid, res_last;
    wire [M_W-1:0]                          res_row;
    wire signed [COLS-1:0][ACC_WIDTH-1:0]   res_data;

    tensor_core #(.ROWS(ROWS), .COLS(COLS), .DATA_WIDTH(DATA_WIDTH),
                  .ACC_WIDTH(ACC_WIDTH), .K_DEPTH(K_DEPTH),
                  .PING_PONG(PING_PONG)) dut (
        .clk, .rst_n, .ld_en, .ld_addr, .ld_a, .ld_b, .ld_bank,
        .job_start, .cfg_k, .cfg_m, .cfg_n, .cfg_accumulate, .cfg_emit, .cfg_bank,
        .busy, .job_done, .job_err, .res_valid, .res_row, .res_data, .res_last);

    // ---------------- operands and golden model ---------------------------
    // Full-range signed values of DATA_WIDTH bits, fixed pseudo-random pattern.
    function automatic integer fit(input integer x);
        fit = (x % (1 << DATA_WIDTH)) - (1 << (DATA_WIDTH - 1));
    endfunction
    integer a_m [0:M-1][0:K-1];
    integer b_m [0:K-1][0:N-1];
    integer c_e [0:M-1][0:N-1];
    integer seen [0:M-1][0:N-1];
    integer gi, gj, gk, gs;
    initial begin
        for (gi = 0; gi < M; gi = gi + 1)
            for (gk = 0; gk < K; gk = gk + 1) a_m[gi][gk] = fit(gi*37 + gk*91 + 13*gi*gk + 7);
        for (gk = 0; gk < K; gk = gk + 1)
            for (gj = 0; gj < N; gj = gj + 1) b_m[gk][gj] = fit(gk*53 + gj*29 + 11*gk*gj + 3);
        for (gi = 0; gi < M; gi = gi + 1)
            for (gj = 0; gj < N; gj = gj + 1) begin
                gs = 0;
                for (gk = 0; gk < K; gk = gk + 1) gs = gs + a_m[gi][gk] * b_m[gk][gj];
                c_e[gi][gj] = gs;
                seen[gi][gj] = 0;
            end
    end

    // ---------------- job list: tile-major, K chunks innermost ------------
    function automatic integer job_ti(input integer jb); job_ti = (jb / NCH) / NTJ; endfunction
    function automatic integer job_tj(input integer jb); job_tj = (jb / NCH) % NTJ; endfunction
    function automatic integer job_ch(input integer jb); job_ch = jb % NCH; endfunction
    function automatic integer job_i0(input integer jb); job_i0 = job_ti(jb) * ROWS; endfunction
    function automatic integer job_j0(input integer jb); job_j0 = job_tj(jb) * COLS; endfunction
    function automatic integer job_k0(input integer jb); job_k0 = job_ch(jb) * K_DEPTH; endfunction
    function automatic integer job_kc(input integer jb);
        job_kc = (K - job_k0(jb) < K_DEPTH) ? (K - job_k0(jb)) : K_DEPTH;
    endfunction
    function automatic integer job_m(input integer jb);
        job_m = (M - job_i0(jb) < ROWS) ? (M - job_i0(jb)) : ROWS;
    endfunction
    function automatic integer job_n(input integer jb);
        job_n = (N - job_j0(jb) < COLS) ? (N - job_j0(jb)) : COLS;
    endfunction
    function automatic integer job_emit(input integer jb); job_emit = (job_ch(jb) == NCH - 1); endfunction
    function automatic integer job_busy(input integer jb);   // closed form, M9
        job_busy = job_kc(jb) + ROWS + COLS + 1 + ((job_emit(jb) && job_m(jb) > 0) ? job_m(jb) : 0);
    endfunction

    // ---------------- bookkeeping -----------------------------------------
    integer checks = 0, fails = 0;
    task automatic chk(input logic ok, input string what);
        begin
            checks = checks + 1;
            if (ok !== 1'b1) begin
                fails = fails + 1;
                $display("FAIL: %s (t=%0t)", what, $time);
            end
        end
    endtask

    // job in flight (read by the monitor; only changed at job_start, and a new
    // job never starts before the previous readout is finished, because busy covers it)
    integer cur_i0 = 0, cur_j0 = 0, cur_m = 0, cur_n = 0;

    integer cycle = 0, first_ld = -1, last_busy = -1, rows_seen = 0, errs_seen = 0, bad_rows = 0;
    integer jj;
    always @(posedge clk) begin
        if (job_err) errs_seen = errs_seen + 1;
        if (ld_en && first_ld < 0) first_ld = cycle;
        if (busy) last_busy = cycle;
        if (res_valid) begin
            rows_seen = rows_seen + 1;
            if (res_last !== ((res_row + 1) == cur_m)) bad_rows = bad_rows + 1;
            for (jj = 0; jj < COLS; jj = jj + 1) begin
                if (jj < cur_n) begin
                    if (res_data[jj] !== c_e[cur_i0 + res_row][cur_j0 + jj]) bad_rows = bad_rows + 1;
                    seen[cur_i0 + res_row][cur_j0 + jj] = seen[cur_i0 + res_row][cur_j0 + jj] + 1;
                end else if (res_data[jj] !== 0) bad_rows = bad_rows + 1;
            end
        end
        cycle = cycle + 1;
    end

    // ---------------- host driver (drives 1 time unit after an edge) -----
    task automatic next_edge;
        begin @(posedge clk); #1; end
    endtask

    task automatic load_slice(input integer jb, s, bank);
        integer i, i0, j0, k0;
        begin
            i0 = job_i0(jb); j0 = job_j0(jb); k0 = job_k0(jb);
            ld_en = 1; ld_addr = s; ld_bank = bank;
            for (i = 0; i < ROWS; i = i + 1) ld_a[i] = (i0 + i < M) ? a_m[i0 + i][k0 + s] : 0;
            for (i = 0; i < COLS; i = i + 1) ld_b[i] = (j0 + i < N) ? b_m[k0 + s][j0 + i] : 0;
        end
    endtask

    task automatic start_job(input integer jb, bank);
        begin
            cfg_k = job_kc(jb); cfg_m = job_m(jb); cfg_n = job_n(jb);
            cfg_emit = job_emit(jb); cfg_accumulate = (job_ch(jb) != 0); cfg_bank = bank;
            cur_i0 = job_i0(jb); cur_j0 = job_j0(jb); cur_m = job_m(jb); cur_n = job_n(jb);
            job_start = 1;
        end
    endtask

    // ---------------- main -------------------------------------------------
    integer jb, s, b, total, expected, tdone, hidden, nbad;
    initial begin
        repeat (3) @(posedge clk); #1; rst_n = 1;
        repeat (2) next_edge;
        if (PING_PONG == 0) begin
            for (jb = 0; jb < NJOBS; jb = jb + 1) begin
                for (s = 0; s < job_kc(jb); s = s + 1) begin
                    load_slice(jb, s, 0);
                    if (s == job_kc(jb) - 1) start_job(jb, 0);
                    next_edge;
                end
                ld_en = 0; job_start = 0;
                while (busy) next_edge;
            end
        end else begin
            for (s = 0; s < job_kc(0); s = s + 1) begin load_slice(0, s, 0); next_edge; end
            ld_en = 0;
            for (jb = 0; jb < NJOBS; jb = jb + 1) begin
                b = jb % 2;
                start_job(jb, b); next_edge; job_start = 0;
                if (jb < NJOBS - 1)
                    for (s = 0; s < job_kc(jb + 1); s = s + 1) begin load_slice(jb + 1, s, 1 - b); next_edge; end
                ld_en = 0;
                while (busy) next_edge;
            end
        end
        repeat (3) next_edge;

        total = last_busy + 1 - first_ld;
        // closed-form expectation (M9 formulas)
        expected = 0; hidden = 1;
        if (PING_PONG == 0) begin
            for (jb = 0; jb < NJOBS; jb = jb + 1) expected = expected + job_kc(jb) - 1 + job_busy(jb);
        end else begin
            expected = job_kc(0);
            for (jb = 0; jb < NJOBS; jb = jb + 1) begin
                expected = expected + job_busy(jb);
                if (jb < NJOBS - 1 && job_kc(jb + 1) > job_busy(jb) - 1) hidden = 0;
            end
        end
        if (!hidden) expected = -1;       // loads would not fit under the running job: no model

        nbad = 0;
        for (gi = 0; gi < M; gi = gi + 1)
            for (gj = 0; gj < N; gj = gj + 1) if (seen[gi][gj] != 1) nbad = nbad + 1;
        chk(nbad == 0, "every C element produced exactly once");
        chk(bad_rows == 0, "all result rows match the golden model");
        chk(errs_seen == 0, "no job_err");
        chk(rows_seen == M * NTJ, "result row count");
        chk(first_ld >= 0 && last_busy >= first_ld, "cycle window valid");
        if (expected >= 0) chk(total == expected, "total cycles match the closed-form model");

        $display("WORKLOAD ROWS=%0d COLS=%0d PING_PONG=%0d M=%0d N=%0d K=%0d K_DEPTH=%0d jobs=%0d cycles=%0d expected=%0d macs=%0d",
                 ROWS, COLS, PING_PONG, M, N, K, K_DEPTH, NJOBS, total, expected, M * N * K);
        $display("checks=%0d fails=%0d", checks, fails);
        if (fails == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
        $finish;
    end

    initial begin
        #200_000_000;
        $display("FAIL: timeout");
        $finish;
    end
endmodule