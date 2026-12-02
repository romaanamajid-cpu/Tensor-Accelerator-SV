// perf_tb.sv  (M9 step 1)
// Measures throughput and latency of tensor_core. Measurement only: it never
// touches the RTL. Every measured cycle count is also checked against a
// closed-form model, and every result row is checked against a golden model,
// so the numbers cannot silently come from a broken run.
//
// Cycle 0 of a job = the cycle job_start is high. Per case it measures:
//   done   : cycle in which job_done pulses
//   busy   : number of cycles the core stays busy (= first idle cycle)
//   mode 0 : operands already in the buffers, next job starts the first idle cycle
//   mode 1 : load K slices, THEN pulse job_start (K + busy cycles per job)
//   mode 2 : "load-and-go": last load shares the cycle with job_start (K-1 + busy)
//   mode 3 : PING_PONG=1 only: the next job's operands are loaded into the other
//            bank WHILE the current job runs, so the period is just the busy time.
//            Jobs alternate banks and use different operand patterns, short junk
//            loads aimed at the running bank must be ignored, and every result
//            row is checked, so a wrong bank or a lost load shows up as a failure.
// Utilisation = useful MACs (m*n*K) / (ROWS*COLS * cycles per job).
//
// Run (repo root):
//   iverilog -g2012 -o sim/perf.vvp rtl/mac_unit.sv rtl/mac_pe.sv rtl/mac_array.sv rtl/skew_buffer.sv rtl/matrix_engine.sv rtl/operand_buffer.sv rtl/tile_ctrl.sv rtl/tensor_core.sv tb/perf_tb.sv && vvp sim/perf.vvp
// Other sizes: add -Pperf_tb.ROWS=8 -Pperf_tb.COLS=8 -Pperf_tb.K_DEPTH=32 etc.
// Ping-pong core: add -Pperf_tb.PING_PONG=1
module perf_tb #(
    parameter ROWS       = 4,
    parameter COLS       = 4,
    parameter DATA_WIDTH = 8,
    parameter ACC_WIDTH  = 32,
    parameter K_DEPTH    = 16,
    parameter PING_PONG  = 0
);
    localparam ADDR_W = (K_DEPTH > 1) ? $clog2(K_DEPTH) : 1;
    localparam K_W    = $clog2(K_DEPTH + 1);
    localparam M_W    = $clog2(ROWS + 1);
    localparam N_W    = $clog2(COLS + 1);
    localparam NJ     = 4;                 // jobs per measurement batch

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

    // ---------------- golden model (values fit 2-bit signed: -2..1) -------
    // pid = operand pattern id: different ids give different operands, so a job
    // that read the wrong bank or a stale load produces a wrong result.
    function automatic integer a_val(input integer i, input integer k, input integer pid);
        a_val = ((i + 2*k + pid) % 4) - 2;
    endfunction
    function automatic integer b_val(input integer j, input integer k, input integer pid);
        b_val = ((3*j + k + 3*pid) % 4) - 2;
    endfunction
    function automatic integer exp_c(input integer i, input integer j, input integer k,
                                     input integer pid);
        integer kk, s;
        begin
            s = 0;
            for (kk = 0; kk < k; kk = kk + 1) s = s + a_val(i, kk, pid) * b_val(j, kk, pid);
            exp_c = s;
        end
    endfunction

    // ---------------- bookkeeping ----------------------------------------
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

    // settings of the job in flight (used by the monitor)
    integer cur_k = 1, cur_m = 0, cur_n = 0, cur_emit = 0, cur_pid = 0;

    // ---------------- cycle monitor (samples at the clock edge) ----------
    integer cycle = 0, njobs = 0, cur = 0, rows_seen = 0, errs_seen = 0, bad_rows = 0;
    logic   inflight = 0;
    integer ts [0:1023];   // cycle of job_start
    integer td [0:1023];   // job_done cycle, relative to start
    integer ti [0:1023];   // first idle cycle, relative to start
    integer j;
    always @(posedge clk) begin
        if (job_err) errs_seen = errs_seen + 1;
        if (inflight) begin
            if (job_done) td[cur] = cycle - ts[cur];
            if (!busy && cycle > ts[cur]) begin
                ti[cur] = cycle - ts[cur];
                inflight = 0;
            end
        end
        if (job_start && !busy && rst_n) begin
            cur = njobs;
            ts[cur] = cycle;
            njobs = njobs + 1;
            inflight = 1;
        end
        if (res_valid) begin
            rows_seen = rows_seen + 1;
            if (res_last !== ((res_row + 1) == cur_m)) bad_rows = bad_rows + 1;
            for (j = 0; j < COLS; j = j + 1)
                if (res_data[j] !== ((j < cur_n) ? exp_c(res_row, j, cur_k, cur_pid) : 0))
                    bad_rows = bad_rows + 1;
        end
        cycle = cycle + 1;
    end

    // ---------------- driver tasks (all drive 1 time unit after an edge) --
    task automatic next_edge;
        begin @(posedge clk); #1; end
    endtask

    task automatic set_slice(input integer k, bank, pid);
        integer i;
        begin
            ld_en = 1; ld_addr = k; ld_bank = bank;
            for (i = 0; i < ROWS; i = i + 1) ld_a[i] = a_val(i, k, pid);
            for (i = 0; i < COLS; i = i + 1) ld_b[i] = b_val(i, k, pid);
        end
    endtask

    task automatic set_cfg(input integer k, m, n, emit, bank, pid);
        begin
            cfg_k = k; cfg_m = m; cfg_n = n; cfg_emit = emit; cfg_accumulate = 0;
            cfg_bank = bank;
            cur_k = k; cur_m = m; cur_n = n; cur_emit = emit; cur_pid = pid;
            job_start = 1;
        end
    endtask

    // Called with the core idle. Returns with the core idle again.
    task automatic run_one(input integer mode, k, m, n, emit);
        integer i;
        begin
            if (mode == 0) begin
                set_cfg(k, m, n, emit, 0, 0); next_edge; job_start = 0;
            end else if (mode == 1) begin
                for (i = 0; i < k; i = i + 1) begin set_slice(i, 0, 0); next_edge; end
                ld_en = 0; set_cfg(k, m, n, emit, 0, 0); next_edge; job_start = 0;
            end else begin
                for (i = 0; i < k; i = i + 1) begin
                    set_slice(i, 0, 0);
                    if (i == k-1) set_cfg(k, m, n, emit, 0, 0);
                    next_edge;
                end
                ld_en = 0; job_start = 0;
            end
            while (busy) next_edge;
        end
    endtask

    // NJ back-to-back jobs of one kind; checks every one against the model
    task automatic batch(input integer mode, k, m, n, emit,
                         output integer o_done, o_busy, o_period);
        integer base, i, e_done, e_busy, e_period, e_rows, rows0, errs0;
        begin
            if (mode == 0) begin   // bank 0 may hold other patterns after a mode 3 batch
                for (i = 0; i < K_DEPTH; i = i + 1) begin set_slice(i, 0, 0); next_edge; end
                ld_en = 0; next_edge;
            end
            base = njobs; rows0 = rows_seen; errs0 = errs_seen; bad_rows = 0;
            for (i = 0; i < NJ; i = i + 1) run_one(mode, k, m, n, emit);
            next_edge;   // let the monitor see the last idle cycle
            e_done   = k + ROWS + COLS;
            e_busy   = (emit && m > 0) ? (e_done + m + 1) : (e_done + 1);
            e_period = e_busy + ((mode == 0) ? 0 : (mode == 1) ? k : k - 1);
            e_rows   = (emit && m > 0) ? NJ * m : 0;
            chk(njobs == base + NJ, "job count");
            for (i = 0; i < NJ; i = i + 1) begin
                chk(td[base+i] == e_done, "job_done cycle");
                chk(ti[base+i] == e_busy, "busy length");
                if (i > 0) chk(ts[base+i] - ts[base+i-1] == e_period, "cycles per job");
            end
            chk(rows_seen - rows0 == e_rows, "result row count");
            chk(bad_rows == 0, "result rows match the golden model");
            chk(errs_seen == errs0, "no job_err");
            o_done   = td[base+NJ-1];
            o_busy   = ti[base+NJ-1];
            o_period = ts[base+NJ-1] - ts[base+NJ-2];
        end
    endtask

    // Ping-pong batch (PING_PONG = 1): job j reads bank j%2 with pattern j+1. While
    // it runs, a couple of junk loads aim at the running bank (must be ignored: they
    // hit slices that have not been read yet), then the next job's operands go into
    // the other bank. The next job starts the first idle cycle.
    task automatic batch_pp(input integer k, m, n, emit,
                            output integer o_done, o_busy, o_period);
        integer base, i, jb, b, junk, e_done, e_busy, e_rows, rows0, errs0;
        begin
            // stale data in both banks, then job 0's operands in bank 0
            for (i = 0; i < k; i = i + 1) begin set_slice(i, 0, 0); next_edge; end
            for (i = 0; i < k; i = i + 1) begin set_slice(i, 1, 0); next_edge; end
            for (i = 0; i < k; i = i + 1) begin set_slice(i, 0, 1); next_edge; end
            ld_en = 0; next_edge;
            base = njobs; rows0 = rows_seen; errs0 = errs_seen; bad_rows = 0;
            junk = (k / 2 < 2) ? k / 2 : 2;
            for (jb = 0; jb < NJ; jb = jb + 1) begin
                b = jb % 2;
                set_cfg(k, m, n, emit, b, jb + 1); next_edge; job_start = 0;
                for (i = 1; i <= junk; i = i + 1) begin set_slice(k - i, b, 9); next_edge; end
                if (jb < NJ - 1)
                    for (i = 0; i < k; i = i + 1) begin set_slice(i, 1 - b, jb + 2); next_edge; end
                ld_en = 0;
                while (busy) next_edge;
            end
            next_edge;
            e_done = k + ROWS + COLS;
            e_busy = (emit && m > 0) ? (e_done + m + 1) : (e_done + 1);
            e_rows = (emit && m > 0) ? NJ * m : 0;
            chk(njobs == base + NJ, "pp: job count");
            for (i = 0; i < NJ; i = i + 1) begin
                chk(td[base+i] == e_done, "pp: job_done cycle");
                chk(ti[base+i] == e_busy, "pp: busy length");
                if (i > 0) chk(ts[base+i] - ts[base+i-1] == e_busy, "pp: cycles per job");
            end
            chk(rows_seen - rows0 == e_rows, "pp: result row count");
            chk(bad_rows == 0, "pp: result rows match the golden model (bank routing, junk loads)");
            chk(errs_seen == errs0, "pp: no job_err");
            o_done   = td[base+NJ-1];
            o_busy   = ti[base+NJ-1];
            o_period = ts[base+NJ-1] - ts[base+NJ-2];
        end
    endtask

    function automatic real util(input integer k, m, n, p);
        util = 100.0 * m * n * k / (ROWS * COLS * p);
    endfunction

    task automatic row(input integer k, m, n, emit);
        integer d, b0, p0, b1, p1, b2, p2, b3, p3;
        begin
            batch(0, k, m, n, emit, d,  b0, p0);
            batch(1, k, m, n, emit, d,  b1, p1);
            batch(2, k, m, n, emit, d,  b2, p2);
            if (PING_PONG) begin
                batch_pp(k, m, n, emit, d, b3, p3);
                $display("%3d %2d %2d %4d | %4d %4d | %4d %5.1f%% | %4d %5.1f%% | %4d %5.1f%% | %4d %5.1f%%",
                         k, m, n, emit, d, b0, p0, util(k, m, n, p0),
                         p1, util(k, m, n, p1), p2, util(k, m, n, p2), p3, util(k, m, n, p3));
            end else
                $display("%3d %2d %2d %4d | %4d %4d | %4d %5.1f%% | %4d %5.1f%% | %4d %5.1f%%",
                         k, m, n, emit, d, b0, p0, util(k, m, n, p0),
                         p1, util(k, m, n, p1), p2, util(k, m, n, p2));
        end
    endtask

    // ---------------- main ------------------------------------------------
    integer ki, kk, kprev, i0;
    initial begin
        $display("perf_tb: ROWS=%0d COLS=%0d K_DEPTH=%0d DATA_WIDTH=%0d ACC_WIDTH=%0d",
                 ROWS, COLS, K_DEPTH, DATA_WIDTH, ACC_WIDTH);
        $display("peak = %0d MACs per cycle. done = job_done cycle, busy = cycles busy.", ROWS*COLS);
        $display("PING_PONG=%0d (mode 3 runs only when 1)", PING_PONG);
        $display("                 |  latency  | mode 0: operands |  mode 1: load,   | mode 2: load-and-");
        $display("  K  m  n emit   | done busy | already loaded   |  then start      | go (same cycle)");
        $display("                 |           | cyc/job   util   | cyc/job   util   | cyc/job   util   | mode 3: ping-pong");
        repeat (3) @(posedge clk); #1; rst_n = 1;
        repeat (2) next_edge;
        // preload every slice once (the pattern only depends on the slice number)
        for (i0 = 0; i0 < K_DEPTH; i0 = i0 + 1) begin set_slice(i0, 0, 0); next_edge; end
        ld_en = 0; next_edge;

        kprev = 0;
        for (ki = 0; ki < 4; ki = ki + 1) begin
            kk = (ki == 0) ? 1 : (ki == 1) ? K_DEPTH/4 : (ki == 2) ? K_DEPTH/2 : K_DEPTH;
            if (kk < 1) kk = 1;
            if (kk != kprev) begin
                row(kk, ROWS, COLS, 1);
                row(kk, ROWS, COLS, 0);
                row(kk, 1, 1, 1);
                kprev = kk;
            end
        end
        $display("----");
        $display("checks=%0d fails=%0d", checks, fails);
        if (fails == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
        $finish;
    end

    // watchdog
    initial begin
        #50_000_000;
        $display("FAIL: timeout");
        $finish;
    end
endmodule