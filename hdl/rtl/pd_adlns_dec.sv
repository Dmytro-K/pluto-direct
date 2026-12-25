// SPDX-License-Identifier: BSD-2-Clause
// ADLNS stream (section 2 of docs/design.md) to samples: the counterpart of pd_tx_unpack, with the
// same ports. Sustains one sample per clock.
//
// The first word after rst begins a block of the first rail. The blocks of a stream come one after
// the other, the samples of all rails at the same time, so the codes wait in one of two banks
// until the blocks of all rails are there.
module pd_adlns_dec (
    input  logic             clk,
    input  logic             rst,
    input  logic             six,       // ADLNS6-B32, otherwise ADLNS8-B32
    input  logic             two_ch,
    input  logic             ch_sel,    // channel of a one-channel stream
    input  logic             in_valid,
    output logic             in_ready,
    input  logic [63:0]      in_data,   // first byte in [7:0]
    output logic             out_valid,
    input  logic             out_ready,
    output logic [3:0][15:0] out_data,  // {QB, IB, QA, IA}
    output logic             busy       // samples are left inside, not counting incomplete blocks
);
    import pd_adlns_pkg::*;

    localparam logic [3:0] MAX_SCALE = 4'd12;

    typedef struct packed {
        logic       plain;
        logic       restart;
        logic [3:0] scale;
    } head_t;

    // ---------------------------------------------------------------- words to items

    // An item is the scale byte or a group of 8 codes. buf_n bytes wait in buffer.
    logic [119:0] buffer;
    logic [3:0]   buf_n = '0;
    logic [2:0]   item = '0;     // 0: scale byte, 1 to 4: groups of codes
    logic [1:0]   rail = '0, last_rail;
    logic [3:0]   need, left;
    logic         take, item_ok;
    logic         w_bank = 1'b0;
    logic [1:0]   full = '0;     // the bank waits for the reader or is being read
    logic         bank_end;

    assign last_rail = {two_ch, 1'b1};
    assign need      = item == '0 ? 4'd1 : six ? 4'd6 : 4'd8;
    assign item_ok   = buf_n >= need && !full[w_bank];
    assign take      = item_ok;
    assign left      = take ? buf_n - need : buf_n;
    assign in_ready  = left <= 4'd7;
    assign bank_end  = take && item == 3'd4 && rail == last_rail;

    logic [119:0] shifted;
    always_comb begin
        if (!take) shifted = buffer;
        else if (item == '0) shifted = buffer >> 8;
        else shifted = six ? buffer >> 48 : buffer >> 64;
    end

    always_ff @(posedge clk) begin
        if (in_valid && in_ready) begin
            // Above the bytes left there may be anything
            for (int i = 0; i < 15; i++) begin
                if (4'(i) < left) buffer[8*i+:8] <= shifted[8*i+:8];
                else buffer[8*i+:8] <= in_data[8*(3'(4'(i) - left))+:8];
            end
        end else begin
            buffer <= shifted;
        end
        if (rst) begin
            buf_n  <= '0;
            item   <= '0;
            rail   <= '0;
            w_bank <= 1'b0;
        end else begin
            buf_n <= left + (in_valid && in_ready ? 4'd8 : 4'd0);
            if (take) begin
                item <= item == 3'd4 ? '0 : item + 1'b1;
                if (item == 3'd4) rail <= bank_end ? '0 : rail + 1'b1;
                if (bank_end) w_bank <= !w_bank;
            end
        end
    end

    // ---------------------------------------------------------------- banks

    logic [7:0][7:0] w_group;
    head_t           heads[2][4];
    logic            r_bank = 1'b0;
    logic [4:0]      idx = '0;
    logic [3:0][7:0][7:0] r_group;

    always_comb begin
        for (int j = 0; j < 8; j++) w_group[j] = six ? {2'b00, buffer[6*j+:6]} : buffer[8*j+:8];
    end

    always_ff @(posedge clk) begin
        if (take && item == '0) begin
            heads[w_bank][rail] <= '{
                plain: buffer[7],
                restart: buffer[6],
                scale: buffer[3:0] > MAX_SCALE ? MAX_SCALE : buffer[3:0]
            };
        end
    end

    for (genvar r = 0; r < 4; r++) begin : gen_bank
        (* ram_style = "distributed" *) logic [63:0] codes[8];  // {bank, group}
        always_ff @(posedge clk) begin
            if (take && item != '0 && rail == 2'(r)) codes[{w_bank, 2'(item - 3'd1)}] <= w_group;
        end
        assign r_group[r] = codes[{r_bank, idx[4:3]}];
    end

    // ---------------------------------------------------------------- samples

    logic advance, read;
    logic a_valid = 1'b0, b_valid = 1'b0, c_valid = 1'b0, o_valid = 1'b0;

    assign advance = !o_valid || out_ready;
    assign read    = advance && full[r_bank];

    always_ff @(posedge clk) begin
        if (rst) begin
            full    <= '0;
            r_bank  <= 1'b0;
            idx     <= '0;
            a_valid <= 1'b0;
            b_valid <= 1'b0;
            c_valid <= 1'b0;
            o_valid <= 1'b0;
        end else begin
            if (bank_end) full[w_bank] <= 1'b1;
            if (read) begin
                idx <= idx + 1'b1;
                if (idx == '1) begin
                    full[r_bank] <= 1'b0;
                    r_bank       <= !r_bank;
                end
            end
            if (advance) begin
                a_valid <= full[r_bank];
                b_valid <= a_valid;
                c_valid <= b_valid;
                o_valid <= c_valid;
            end
        end
    end

    logic [3:0][15:0] y;

    for (genvar r = 0; r < 4; r++) begin : gen_rail
        logic        a_first, a_plain, a_restart;
        logic [3:0]  a_scale;
        logic [7:0]  a_code;
        logic        b_first, b_plain, b_restart, b_neg;
        logic [3:0]  b_scale;
        level_t      b_level;
        logic        c_plain, c_restart, c_neg;
        logic [19:0] c_error;
        logic [29:0] c_scaled;
        logic signed [15:0] p, value;
        logic signed [21:0] sum;

        assign c_scaled = 30'(b_level) << b_scale;

        always_comb begin
            p = c_plain || c_restart ? '0 : predict(value);
            sum = c_neg ? 22'(p) - $signed({2'b00, c_error}) : 22'(p) + $signed({2'b00, c_error});
        end

        always_ff @(posedge clk) begin
            if (advance) begin
                a_first   <= idx == '0;
                a_plain   <= heads[r_bank][r].plain;
                a_restart <= heads[r_bank][r].restart;
                a_scale   <= heads[r_bank][r].scale;
                a_code    <= r_group[r][idx[2:0]];

                b_first   <= a_first;
                b_plain   <= a_plain;
                b_restart <= a_restart;
                b_scale   <= a_scale;
                b_neg     <= six ? a_code[5] : a_code[7];
                b_level   <= six ? LEVEL6[{2'b00, a_code[4:0]}] : LEVEL8[a_code[6:0]];

                c_plain   <= b_plain;
                c_restart <= b_restart && b_first;
                c_neg     <= b_neg;
                c_error   <= 20'((31'(c_scaled) + 31'd512) >> 10);

                if (c_valid) begin
                    if (sum > 22'sd32767) value <= 16'sh7fff;
                    else if (sum < -22'sd32768) value <= 16'sh8000;
                    else value <= 16'(sum);
                end
            end
            if (rst) value <= '0;
        end

        assign y[r] = value;
    end

    assign out_valid = o_valid;
    assign out_data  = two_ch ? y : ch_sel ? {y[1:0], 32'd0} : {32'd0, y[1:0]};
    assign busy      = item_ok || full != '0 || a_valid || b_valid || c_valid || o_valid;
endmodule
