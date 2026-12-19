// SPDX-License-Identifier: BSD-2-Clause
// GMII TX arbiter between the PS Ethernet controller (GEM) and two PL frame sources.
//
// GMII has no back-pressure, so every GEM byte goes through a FIFO. The output is chosen per
// frame: Linux first, then TX status, then RX data. A PL frame starts only when the FIFO is
// empty and GEM is not inside a frame. GEM needs 12 idle cycles between its own frames, so the
// FIFO never holds more than the longest PL frame (9022 bytes) plus the gap and the pipeline,
// and GEM frames are not dropped. Without PL traffic the output is the input delayed by
// 5 cycles, which is also what makes the 10/100 Mbit/s nibble mode work.
//
// The overflow logic covers what the analysis above rules out (a source that violates the frame
// length, or a smaller LINUX_DEPTH). An overflowing frame of which nothing was read is removed
// whole. If a part of it is already on its way out, it is ended with a tx_er byte, so that no
// receiver takes the truncated frame for a good one. Both are counted in linux_drops.
module pd_gmii_arb #(
    parameter int LINUX_DEPTH = 16384  // power of two
) (
    input  logic        clk,
    input  logic        rst,
    input  logic [7:0]  gem_txd,
    input  logic        gem_tx_en,
    input  logic        gem_tx_er,
    output logic [7:0]  phy_txd,
    output logic        phy_tx_en,
    output logic        phy_tx_er,
    input  logic        st_pending,
    input  logic        st_allowed,
    output logic        st_go,
    input  logic [7:0]  st_txd,
    input  logic        st_tx_en,
    input  logic        rx_pending,
    input  logic        rx_allowed,
    output logic        rx_go,
    input  logic [7:0]  rx_txd,
    input  logic        rx_tx_en,
    input  logic        clear,
    output logic [63:0] linux_frames,
    output logic [63:0] linux_drops
);
    localparam int AW = $clog2(LINUX_DEPTH);
    localparam logic [3:0] MIN_IFG = 4'd12;
    // A grant is followed by two more idle cycles: the go register and the framer's own.
    localparam logic [3:0] GRANT_IFG = MIN_IFG - 4'd2;
    // A source whose session was stopped in the cycle of the grant never answers it.
    localparam logic [3:0] WAIT_MAX = 4'd8;

    if (LINUX_DEPTH < 4 || (LINUX_DEPTH & (LINUX_DEPTH - 1)) != 0) begin : g_bad_depth
        $error("LINUX_DEPTH must be a power of two");
    end

    typedef struct packed {
        logic       er;
        logic       last;
        logic [7:0] d;
    } word_t;

    // Input stage: one cycle of delay to know which byte is the last one.
    logic       d1_en, d1_er, d1_prev_en;
    logic [7:0] d1_d;
    logic       w_first, w_last;

    always_ff @(posedge clk) begin
        d1_en      <= gem_tx_en;
        d1_er      <= gem_tx_er;
        d1_d       <= gem_txd;
        d1_prev_en <= d1_en;
        if (rst) begin
            d1_en      <= 1'b0;
            d1_prev_en <= 1'b0;
        end
    end
    assign w_first = d1_en && !d1_prev_en;
    assign w_last  = d1_en && !gem_tx_en;

    // Writer. level counts the words in the RAM that were not fetched yet, older those of them
    // that were stored before the current input frame.
    logic [AW-1:0] wr_ptr, rd_ptr, frame_ptr;
    logic [AW:0]   level, older;
    logic          older_left;
    logic          touched;   // a word of the current frame was fetched
    logic          discard;   // the rest of the current input frame is dropped
    logic          wr_block;  // waiting for the reader to abort a truncated frame
    logic          full, skip, overflow, rewind, truncate, we, re, abort_now;

    assign full       = level[AW];
    assign older_left = older != '0;
    assign skip       = w_first ? wr_block : discard;
    assign overflow   = d1_en && !skip && full;
    assign we         = d1_en && !skip && !full;
    assign truncate   = overflow && !w_first && (touched || (re && !older_left));
    assign rewind     = overflow && !w_first && !truncate;

    always_ff @(posedge clk) begin
        if (d1_en) begin
            discard <= !w_last && (skip || overflow);
        end
        if (w_first) begin
            frame_ptr <= wr_ptr;
            older     <= level - (AW + 1)'(re);
            touched   <= 1'b0;
        end else if (re) begin
            older   <= older - (AW + 1)'(older_left);
            touched <= touched || !older_left;
        end
        if (rewind) begin
            wr_ptr <= frame_ptr;
            level  <= older - (AW + 1)'(re);
        end else begin
            wr_ptr <= wr_ptr + AW'(we);
            level  <= level + (AW + 1)'(we) - (AW + 1)'(re);
        end
        if (truncate) begin
            wr_block <= 1'b1;
        end else if (abort_now) begin
            wr_block <= 1'b0;
        end
        if (rst) begin
            wr_ptr   <= '0;
            level    <= '0;
            older    <= '0;
            touched  <= 1'b0;
            discard  <= 1'b0;
            wr_block <= 1'b0;
        end
    end

    // Block RAM with its output register; head is a first-word-fall-through stage. The RAM is
    // never read and written at the same address in one cycle. Its words are flat, because Vivado
    // splits an array of structs into one RAM per field.
    (* ram_style = "block" *) logic [$bits(word_t)-1:0] mem [LINUX_DEPTH];
    word_t ram_q, head;
    logic  ram_valid, head_valid, move, take;

    assign move = ram_valid && (!head_valid || take);
    assign re   = level != '0 && (!ram_valid || move);

    always_ff @(posedge clk) begin
        if (we) begin
            mem[wr_ptr] <= {d1_er, w_last, d1_d};
        end
    end
    always_ff @(posedge clk) begin
        if (re) begin
            ram_q <= word_t'(mem[rd_ptr]);
        end
        if (move) begin
            head <= ram_q;
        end
    end
    always_ff @(posedge clk) begin
        if (re) begin
            rd_ptr <= rd_ptr + 1'b1;
        end
        ram_valid  <= re || (ram_valid && !move);
        head_valid <= move || (head_valid && !take);
        if (rst) begin
            rd_ptr     <= '0;
            ram_valid  <= 1'b0;
            head_valid <= 1'b0;
        end
    end

    // Per-frame selection.
    typedef enum logic [1:0] {IDLE, GEM, GRANT, STREAM} state_t;
    state_t     state;
    logic       sel_rx;   // source of the granted frame: 0 status, 1 RX data
    logic       src_en;
    logic [7:0] src_d;
    logic [3:0] idle_n;   // idle cycles on the output so far, the current one included
    logic [3:0] wait_n;
    logic       quiet;    // no Linux byte anywhere between the input and the output

    assign src_en = sel_rx ? rx_tx_en : st_tx_en;
    assign src_d  = sel_rx ? rx_txd : st_txd;
    assign quiet  = !gem_tx_en && !d1_en && level == '0 && !ram_valid && !head_valid;

    assign take      = head_valid && (state == GEM || (state == IDLE && idle_n == MIN_IFG));
    // The writer keeps up with the reader, so running dry inside a frame means truncation.
    assign abort_now = state == GEM && !head_valid;

    always_ff @(posedge clk) begin
        st_go <= 1'b0;
        rx_go <= 1'b0;
        case (state)
            IDLE: begin
                wait_n <= '0;
                if (take) begin
                    if (!head.last) begin
                        state <= GEM;
                    end
                end else if (quiet && idle_n >= GRANT_IFG) begin
                    if (st_pending && st_allowed) begin
                        st_go  <= 1'b1;
                        sel_rx <= 1'b0;
                        state  <= GRANT;
                    end else if (rx_pending && rx_allowed) begin
                        rx_go  <= 1'b1;
                        sel_rx <= 1'b1;
                        state  <= GRANT;
                    end
                end
            end
            GEM: begin
                if (abort_now || head.last) begin
                    state <= IDLE;
                end
            end
            GRANT: begin
                wait_n <= wait_n + 1'b1;
                if (src_en) begin
                    state <= STREAM;
                end else if (wait_n == WAIT_MAX) begin
                    state <= IDLE;
                end
            end
            default: begin
                if (!src_en) begin
                    state <= IDLE;
                end
            end
        endcase
        if (rst) begin
            state <= IDLE;
            st_go <= 1'b0;
            rx_go <= 1'b0;
        end
    end

    // Output register.
    logic fwd, out_en;
    assign fwd    = (state == GRANT || state == STREAM) && src_en;
    assign out_en = take || abort_now || fwd;

    always_ff @(posedge clk) begin
        phy_tx_en <= out_en;
        phy_tx_er <= take ? head.er : abort_now;
        phy_txd   <= take ? head.d : (fwd ? src_d : 8'd0);
        if (out_en) begin
            idle_n <= '0;
        end else if (idle_n != MIN_IFG) begin
            idle_n <= idle_n + 1'b1;
        end
        if (rst) begin
            phy_tx_en <= 1'b0;
            phy_tx_er <= 1'b0;
            idle_n    <= '0;
        end
    end

    always_ff @(posedge clk) begin
        if (take && head.last) begin
            linux_frames <= linux_frames + 1'b1;
        end
        if (overflow || (w_first && wr_block)) begin
            linux_drops <= linux_drops + 1'b1;
        end
        if (clear || rst) begin
            linux_frames <= '0;
            linux_drops  <= '0;
        end
    end
endmodule
