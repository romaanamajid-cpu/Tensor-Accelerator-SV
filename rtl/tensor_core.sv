// tensor_core.sv
// Top level of the accelerator: operand buffers + controller + matrix engine.
//
// Host flow for one job:
//   1. Load k-slices: for each k, pulse ld_en with ld_addr = k,
//      ld_a = column k of A (ROWS values), ld_b = row k of B (COLS values).
//   2. Pulse job_start together with cfg_k / cfg_m / cfg_n / cfg_accumulate /
//      cfg_emit.
//   3. job_done pulses when the engine has finished the tile. If cfg_emit = 1
//      the m active rows then come out on the result stream, one per cycle,
//      starting the cycle after job_done: res_valid, res_row, res_data
//      (COLS values, columns >= cfg_n read 0) and res_last with the final row.
//      cfg_emit = 0 keeps the sums inside (use it for all but the last chunk
//      of a K-split). busy stays high until the last row has gone out.
//
// A job_start that cannot be accepted (bad settings, or a job is already
// running) produces a job_err pulse and changes nothing.
// Loads (ld_en) are only accepted while the core is idle: a load during a job
// is ignored so the operands being streamed can never change under the engine.
//
// PING_PONG = 1 adds a second operand bank. ld_bank picks the bank a load goes
// to, cfg_bank (captured at job_start) the bank the job reads. A load is then
// also accepted WHILE BUSY, as long as it goes to the other bank, so the next
// tile can be loaded while this one computes and streams out. A load into the
// bank the running job reads is ignored, exactly like a load while busy above.
// With PING_PONG = 0 (default) ld_bank and cfg_bank are ignored.
module tensor_core #(
    parameter ROWS       = 4,
    parameter COLS       = 4,
    parameter DATA_WIDTH = 8,
    parameter ACC_WIDTH  = 32,
    parameter K_DEPTH    = 16,
    parameter RAM_STYLE  = "auto",      // operand buffer mapping: auto | distributed | block
    parameter PING_PONG  = 0,           // 1 = two operand banks (load one while the other runs)
    localparam ADDR_W    = (K_DEPTH > 1) ? $clog2(K_DEPTH) : 1,
    localparam K_W       = $clog2(K_DEPTH + 1),
    localparam M_W       = $clog2(ROWS + 1),
    localparam N_W       = $clog2(COLS + 1)
)(
    input  logic                                            clk,
    input  logic                                            rst_n,

    // Operand load (one k-slice per write)
    input  logic                                            ld_en,
    input  logic [ADDR_W-1:0]                               ld_addr,
    input  logic signed [ROWS-1:0][DATA_WIDTH-1:0]          ld_a,
    input  logic signed [COLS-1:0][DATA_WIDTH-1:0]          ld_b,
    input  logic                                            ld_bank,

    // Job command / status
    input  logic                                            job_start,
    input  logic [K_W-1:0]                                  cfg_k,
    input  logic [M_W-1:0]                                  cfg_m,
    input  logic [N_W-1:0]                                  cfg_n,
    input  logic                                            cfg_accumulate,
    input  logic                                            cfg_emit,
    input  logic                                            cfg_bank,
    output logic                                            busy,
    output logic                                            job_done,
    output logic                                            job_err,

    // Result stream: one row of the tile per cycle
    output logic                                            res_valid,
    output logic [M_W-1:0]                                  res_row,
    output logic signed [COLS-1:0][ACC_WIDTH-1:0]           res_data,
    output logic                                            res_last
);

    // ------------------------------------------------------------------
    // Operand buffers: one word = one k-slice
    // ------------------------------------------------------------------
        // ------------------------------------------------------------------
    // Parameter legality checks (run once, at time 0). The width rules
    // (DATA_WIDTH, ACC_WIDTH) are checked inside mac_unit.
    // ------------------------------------------------------------------
    initial begin
        if (ROWS < 1)
            $fatal(1, "tensor_core: ROWS (%0d) must be >= 1", ROWS);
        if (COLS < 1)
            $fatal(1, "tensor_core: COLS (%0d) must be >= 1", COLS);
        if (K_DEPTH < 1)
            $fatal(1, "tensor_core: K_DEPTH (%0d) must be >= 1", K_DEPTH);
        if (PING_PONG != 0 && PING_PONG != 1)
            $fatal(1, "tensor_core: PING_PONG (%0d) must be 0 or 1", PING_PONG);

        // Accumulator headroom (warning only: wrap-around is legal, and a
        // K-split across several jobs can outgrow this on purpose). One job
        // of K_DEPTH worst-case products needs 2*DATA_WIDTH + clog2(K_DEPTH)
        // bits to be sure it never wraps.
        `ifndef SYNTHESIS
        if (ACC_WIDTH < 2*DATA_WIDTH + $clog2(K_DEPTH))
            $warning("tensor_core: ACC_WIDTH (%0d) < %0d: a job of K_DEPTH=%0d worst-case products can wrap around",
                     ACC_WIDTH, 2*DATA_WIDTH + $clog2(K_DEPTH), K_DEPTH);
`endif
    end
    
    logic [ADDR_W-1:0]                      rd_addr;
    logic signed [ROWS-1:0][DATA_WIDTH-1:0] a_slice;
    logic signed [COLS-1:0][DATA_WIDTH-1:0] b_slice;
    logic                                   rd_bank;    // bank the running job reads
    logic                                   ld_ok;      // load accepted

    // Operand storage. PING_PONG = 0: one bank of K_DEPTH slices, loads only while
    // idle. PING_PONG = 1: two banks, the address MSB is the bank; a load is accepted
    // unless it hits the bank the running job reads (and its slice number is legal,
    // because the bank stride is a power of two).
    localparam BUF_DEPTH  = PING_PONG ? (2 << ADDR_W) : K_DEPTH;
    localparam BUF_ADDR_W = (BUF_DEPTH > 1) ? $clog2(BUF_DEPTH) : 1;

    logic [BUF_ADDR_W-1:0] wr_addr_i;
    logic [BUF_ADDR_W-1:0] rd_addr_i;

    generate
        if (PING_PONG) begin : g_pp
            assign wr_addr_i = {ld_bank, ld_addr};
            assign rd_addr_i = {rd_bank, rd_addr};
            assign ld_ok = ld_en && (ld_addr < K_DEPTH) && !(busy && (ld_bank == rd_bank));
        end else begin : g_single
            assign wr_addr_i = ld_addr;
            assign rd_addr_i = rd_addr;
            assign ld_ok = ld_en && !busy;
        end
    endgenerate

    operand_buffer #(
        .WIDTH(ROWS * DATA_WIDTH),
        .DEPTH(BUF_DEPTH),
        .RAM_STYLE(RAM_STYLE)
    ) u_buf_a (
        .clk    (clk),
        .wr_en  (ld_ok),
        .wr_addr(wr_addr_i),
        .wr_data(ld_a),
        .rd_addr(rd_addr_i),
        .rd_data(a_slice)
    );

    operand_buffer #(
        .WIDTH(COLS * DATA_WIDTH),
        .DEPTH(BUF_DEPTH),
        .RAM_STYLE(RAM_STYLE)
    ) u_buf_b (
        .clk    (clk),
        .wr_en  (ld_ok),
        .wr_addr(wr_addr_i),
        .wr_data(ld_b),
        .rd_addr(rd_addr_i),
        .rd_data(b_slice)
    );

    // ------------------------------------------------------------------
    // Controller
    // ------------------------------------------------------------------
    logic           eng_start;
    logic           eng_accumulate;
    logic [M_W-1:0] eng_tile_m;
    logic [N_W-1:0] eng_tile_n;
    logic           eng_in_valid;
    logic           eng_in_last;
    logic           eng_done;
    logic signed [ROWS-1:0][COLS-1:0][ACC_WIDTH-1:0] c_tile;   // full tile inside the engine

    tile_ctrl #(
        .ROWS   (ROWS),
        .COLS   (COLS),
        .K_DEPTH(K_DEPTH)
    ) u_ctrl (
        .clk           (clk),
        .rst_n         (rst_n),
        .job_start     (job_start),
        .cfg_k         (cfg_k),
        .cfg_m         (cfg_m),
        .cfg_n         (cfg_n),
        .cfg_accumulate(cfg_accumulate),
        .cfg_emit      (cfg_emit),
        .cfg_bank      (PING_PONG ? cfg_bank : 1'b0),
        .busy          (busy),
        .job_done      (job_done),
        .job_err       (job_err),
        .res_valid     (res_valid),
        .res_row       (res_row),
        .res_last      (res_last),
        .rd_addr       (rd_addr),
        .rd_bank       (rd_bank),
        .eng_start     (eng_start),
        .eng_accumulate(eng_accumulate),
        .eng_tile_m    (eng_tile_m),
        .eng_tile_n    (eng_tile_n),
        .eng_in_valid  (eng_in_valid),
        .eng_in_last   (eng_in_last),
        .eng_done      (eng_done)
    );

    // ------------------------------------------------------------------
    // The verified M4 engine, unchanged
    // ------------------------------------------------------------------
    matrix_engine #(
        .ROWS      (ROWS),
        .COLS      (COLS),
        .DATA_WIDTH(DATA_WIDTH),
        .ACC_WIDTH (ACC_WIDTH)
    ) u_engine (
        .clk       (clk),
        .rst_n     (rst_n),
        .start     (eng_start),
        .accumulate(eng_accumulate),
        .tile_m    (eng_tile_m),
        .tile_n    (eng_tile_n),
        .busy      (),
        .done      (eng_done),
        .in_valid  (eng_in_valid),
        .in_last   (eng_in_last),
        .in_a      (a_slice),
        .in_b      (b_slice),
        .c_out     (c_tile)
    );

    // ------------------------------------------------------------------
    // Result stream: pick the current row out of the tile. Columns that are
    // not part of the job (>= cfg_n) read 0, and so does the whole bus when
    // no row is being sent. The tile cannot change while rows go out because
    // a new job cannot start until busy is low.
    // ------------------------------------------------------------------
        // The flat view gives every row a power-of-two stride (COLS_P2 columns, padded
    // with zeros when COLS is not a power of two). Indexing with res_row * COLS made
    // the native Yosys build a hardware multiplier and a huge shifter for COLS = 6
    // (M8 step 6: 6x6 grew to 3789 LUT4 and 37 MULT18X18D instead of about 1100 and 36);
    // with a power-of-two stride the multiplication is just a shift. For a power-of-two
    // COLS nothing changes (COLS_P2 = COLS, no padding).
    localparam COLS_P2 = 1 << $clog2(COLS);

    logic [ROWS*COLS*ACC_WIDTH-1:0]    c_flat;  // flat view of the tile
    logic [ROWS*COLS_P2*ACC_WIDTH-1:0] c_pad;   // same, one row every COLS_P2 columns

    assign c_flat = c_tile;

    always_comb begin
        c_pad = '0;
        for (int r = 0; r < ROWS; r++)
            for (int c = 0; c < COLS; c++)
                c_pad[(r * COLS_P2 + c) * ACC_WIDTH +: ACC_WIDTH] = c_flat[(r * COLS + c) * ACC_WIDTH +: ACC_WIDTH];
    end

    always_comb begin
        for (int j = 0; j < COLS; j++)
            res_data[j] = (res_valid && (j < eng_tile_n))
                          ? c_pad[(res_row * COLS_P2 + j) * ACC_WIDTH +: ACC_WIDTH]
                          : '0;
    end

endmodule
