// SPDX-License-Identifier: BSD-2-Clause
// RX samples to the ADLNS stream: section 2 of docs/design.md.
//
// Codes of the four rails come at the same time, the blocks of a stream one after the other, so
// the codes of a block wait in one of two banks until the serializer has sent the bank before.
// It moves one item (the scale byte or 8 codes) per clock: 20 at most, while a block takes 32.
//
// Every datagram begins with a block that restarts the prediction. The encoder finds the
// datagrams by counting: payload_words has to be a whole number of blocks of all channels, and
// the consumer has to take the first word after run rises as the first one of a datagram.
module pd_adlns_enc (
    input  logic             clk,
    input  logic             run,            // 0: reset
    input  logic             six,            // static while run = 1, as the next two
    input  logic [1:0]       channels,       // mask
    input  logic [10:0]      payload_words,
    input  logic             in_valid,
    input  logic [3:0][15:0] in_data,        // 12 bits signed, [0] = I of channel A
    output logic             out_valid,      // no back-pressure
    output logic [63:0]      out_data        // first byte in [7:0]
);
    import pd_adlns_pkg::*;

    logic ce;
    assign ce = in_valid && run;

    // ---------------------------------------------------------------- blocks and datagrams

    logic [4:0]  idx;            // of the sample
    logic        restart;        // the next or current block begins a datagram
    logic [13:0] filled;         // bytes of the datagram before this block
    logic [13:0] block_bytes;    // of all channels
    logic [13:0] filled_next;

    always_ff @(posedge clk) begin
        block_bytes <= six ? (channels == 2'b11 ? 14'd100 : 14'd50) :
                             (channels == 2'b11 ? 14'd132 : 14'd66);
    end
    assign filled_next = filled + block_bytes;

    always_ff @(posedge clk) begin
        if (ce) begin
            idx <= idx + 1'b1;
            if (idx == '1) begin
                restart <= filled_next == {payload_words, 3'b000};
                filled  <= filled_next == {payload_words, 3'b000} ? '0 : filled_next;
            end
        end
        if (!run) begin
            idx     <= '0;
            restart <= 1'b1;
            filled  <= '0;
        end
    end

    // ---------------------------------------------------------------- rails

    logic [3:0][7:0] code;
    logic [3:0][3:0] scale;
    logic [3:0]      plain;

    for (genvar r = 0; r < 4; r++) begin : gen_rail
        pd_adlns_rail_enc u_rail (
            .clk       (clk),
            .ce        (ce),
            .six       (six),
            .in_first  (idx == '0),
            .in_restart(restart),
            .in_data   (in_data[r][11:0]),
            .code      (code[r]),
            .scale     (scale[r]),
            .plain     (plain[r])
        );
    end

    // The same position ENC_LATENCY samples ago
    logic [5:0] wait_n;          // samples until the first code
    logic       code_valid;
    logic [4:0] code_idx;
    logic       code_restart;
    logic [1:0] restarts;        // of the blocks on their way: one block and a bit

    assign code_valid = wait_n == '0;

    always_ff @(posedge clk) begin
        if (ce) begin
            if (!code_valid) wait_n <= wait_n - 1'b1;
            else code_idx <= code_idx + 1'b1;
            if (idx == '0) restarts <= {restarts[0], restart};
        end
        if (!run) begin
            wait_n   <= 6'(ENC_LATENCY);
            code_idx <= '0;
        end
    end

    // The code of sample 0 is there a few samples into the next block
    assign code_restart = restarts[1];

    // ---------------------------------------------------------------- banks

    (* ram_style = "distributed" *) logic [255:0] codes[8];  // {bank, group}
    logic [3:0][55:0]     part;              // the first 7 codes of a group
    logic [3:0][7:0][7:0] group;
    logic [3:0][7:0]      heads[2];
    logic                 w_bank;
    logic                 bank_done;         // toggles with every bank written
    logic                 group_en;

    always_comb begin
        for (int r = 0; r < 4; r++) group[r] = {code[r], part[r]};
    end

    assign group_en = ce && code_valid && code_idx[2:0] == 3'd7;

    always_ff @(posedge clk) begin
        if (group_en) codes[{w_bank, code_idx[4:3]}] <= group;
    end

    always_ff @(posedge clk) begin
        bank_done <= 1'b0;
        if (ce && code_valid) begin
            for (int r = 0; r < 4; r++) part[r] <= {code[r], part[r][55:8]};
            // Before the delayed scale changes, after code_restart has: any code of the block
            if (code_idx == 5'd1) begin
                for (int r = 0; r < 4; r++) begin
                    heads[w_bank][r] <= {plain[r], code_restart, 2'b00, scale[r]};
                end
            end
            if (code_idx == '1) begin
                w_bank    <= !w_bank;
                bank_done <= 1'b1;
            end
        end
        if (!run) begin
            w_bank    <= 1'b0;
            bank_done <= 1'b0;
        end
    end

    // ---------------------------------------------------------------- serializer

    logic            busy;
    logic            r_bank;
    logic [1:0]      rail, last_rail;
    logic [2:0]      item;       // 0: scale byte, 1 to 4: groups of codes
    logic [255:0]    r_codes;
    logic [7:0][7:0] r_group;

    logic        i_valid;
    logic [63:0] i_data;
    logic [3:0]  i_bytes;

    assign last_rail = {channels[1], 1'b1};
    assign r_codes   = codes[{r_bank, 2'(item - 3'd1)}];
    assign r_group   = r_codes[64*rail+:64];

    always_ff @(posedge clk) begin
        i_valid <= busy;
        i_data  <= '0;
        i_bytes <= 4'd1;
        if (item == '0) begin
            i_data[7:0] <= heads[r_bank][rail];
        end else if (six) begin
            for (int j = 0; j < 8; j++) i_data[6*j+:6] <= r_group[j][5:0];
            i_bytes <= 4'd6;
        end else begin
            i_data  <= r_group;
            i_bytes <= 4'd8;
        end

        if (busy) begin
            item <= item + 1'b1;
            if (item == 3'd4) begin
                item <= '0;
                rail <= rail + 1'b1;
                if (rail == last_rail) begin
                    busy   <= 1'b0;
                    r_bank <= !r_bank;
                end
            end
        end else if (bank_done) begin
            busy <= 1'b1;
            item <= '0;
            rail <= {channels == 2'b10, 1'b0};
        end
        if (!run) begin
            busy    <= 1'b0;
            r_bank  <= 1'b0;
            i_valid <= 1'b0;
        end
    end

    // Bytes to words
    logic [55:0]  rest;
    logic [2:0]   rest_n;
    logic [119:0] joined;
    logic [3:0]   joined_n;

    assign joined   = {64'd0, rest} | (120'(i_data) << {rest_n, 3'b000});
    assign joined_n = {1'b0, rest_n} + i_bytes;

    always_ff @(posedge clk) begin
        out_valid <= 1'b0;
        if (i_valid) begin
            out_valid <= joined_n[3];
            out_data  <= joined[63:0];
            rest      <= joined_n[3] ? joined[119:64] : joined[55:0];
            rest_n    <= joined_n[2:0];
        end
        if (!run) begin
            out_valid <= 1'b0;
            rest      <= '0;
            rest_n    <= '0;
        end
    end

    logic unused;
    assign unused = &{1'b0, in_data[3][15:12], in_data[2][15:12], in_data[1][15:12],
                      in_data[0][15:12]};
endmodule
