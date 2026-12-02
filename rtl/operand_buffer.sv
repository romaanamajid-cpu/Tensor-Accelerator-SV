// operand_buffer.sv
// Small synchronous RAM that holds k-slices for the matrix engine.
//
// One word is one k-slice of one operand:
//   A buffer: WIDTH = ROWS * DATA_WIDTH  (one column of A)
//   B buffer: WIDTH = COLS * DATA_WIDTH  (one row of B)
// so a single read hands the engine exactly the slice it wants.
//
// Behaviour
//   - One write port (wr_en / wr_addr / wr_data), one read port (rd_addr).
//   - The read is registered: rd_data shows mem[rd_addr] ONE cycle after
//     rd_addr was applied. The controller relies on this fixed latency.
//   - Read-during-write to the same address returns the OLD word (read-first);
//     the new word is visible from the next cycle on.
//   - Addresses >= DEPTH (only possible when DEPTH is not a power of two):
//     writes are ignored and reads return 0.
//   - No reset and no initial contents (that is what lets FPGA tools map it to
//     block RAM). Words must be written before they are read.
//
// RAM_STYLE (synthesis hint only, simulation behaviour is identical)
//   "auto"         let the tool choose (Yosys / ECP5, 4x4 and 8-bit data: LUT RAM
//                  up to DEPTH 48, block RAM from DEPTH 64; the switch point
//                  depends on WIDTH)
//   "distributed"  LUT RAM: output ready right after the clock edge, so the
//                  design reaches about 100 MHz (4x4, DEPTH 16, ECP5-25F), but the
//                  area grows with DEPTH
//   "block"        block RAM: area stays small at large DEPTH, but its output is
//                  slow (about 5.6 ns clock-to-out on ECP5), which lowers Fmax to
//                  about 63 MHz (4x4, DEPTH 16) because the buffer output feeds
//                  the multiplier directly
module operand_buffer #(
    parameter WIDTH = 32,
    parameter DEPTH = 16,
    parameter RAM_STYLE = "auto",
    localparam ADDR_W = (DEPTH > 1) ? $clog2(DEPTH) : 1
)(
    input  logic               clk,

    input  logic               wr_en,
    input  logic [ADDR_W-1:0]  wr_addr,
    input  logic [WIDTH-1:0]   wr_data,

    input  logic [ADDR_W-1:0]  rd_addr,
    output logic [WIDTH-1:0]   rd_data
);
    // ------------------------------------------------------------------
    // Parameter legality checks (run once, at time 0)
    // ------------------------------------------------------------------
    initial begin
        if (WIDTH < 1)
            $fatal(1, "operand_buffer: WIDTH (%0d) must be >= 1", WIDTH);
        if (DEPTH < 1)
            $fatal(1, "operand_buffer: DEPTH (%0d) must be >= 1", DEPTH);
        if (RAM_STYLE != "auto" && RAM_STYLE != "distributed" && RAM_STYLE != "block")
            $fatal(1, "operand_buffer: RAM_STYLE (%0s) must be auto, distributed or block", RAM_STYLE);
    end
    
    (* ram_style = RAM_STYLE *) logic [WIDTH-1:0] mem [DEPTH];

    always_ff @(posedge clk) begin
        if (wr_en && (wr_addr < DEPTH))
            mem[wr_addr] <= wr_data;

        rd_data <= (rd_addr < DEPTH) ? mem[rd_addr] : '0;
    end

endmodule