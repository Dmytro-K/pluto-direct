// SPDX-License-Identifier: BSD-2-Clause
// Streaming one's-complement sum of 64-bit words, one word per clock.
//
// Byte 0 (data[7:0]) goes on the wire first, so the 16-bit network order word k is
// {data[16k+7:16k], data[16k+15:16k+8]}. sum is folded but not inverted: the framer still adds
// the headers. It is 0 only if every word was 0, otherwise 1..FFFF.
//
// A word presented in cycle n, and its last, show up in sum and sum_valid in cycle n + 5.
// clear starts a new sum with the word of the same cycle (or an empty one if valid is low), so
// back-to-back payloads need no idle cycle.
module pd_csum (
    input  logic        clk,
    input  logic        valid,
    input  logic [63:0] data,
    input  logic        clear,
    input  logic        last,
    output logic [15:0] sum,
    output logic        sum_valid
);
    logic [3:0][15:0] lane;
    logic [16:0]      p01, p23;
    logic [17:0]      s2;
    logic [31:0]      acc;
    logic             carry;  // weight 2**32 = 1 mod FFFF, added one cycle later
    logic [17:0]      t;
    logic [16:0]      u;
    logic [1:0]       clear_q;
    logic [3:0]       last_q;

    always_comb begin
        for (int k = 0; k < 4; k++) lane[k] = {data[16*k+:8], data[16*k+8+:8]};
    end

    // u[16] = 1 implies u[15:0] = 0, so OR-ing it in completes the fold
    assign u = {1'b0, t[15:0]} + {15'd0, t[17:16]};

    always_ff @(posedge clk) begin
        p01 <= valid ? {1'b0, lane[0]} + {1'b0, lane[1]} : '0;
        p23 <= valid ? {1'b0, lane[2]} + {1'b0, lane[3]} : '0;
        s2  <= {1'b0, p01} + {1'b0, p23};
        {carry, acc} <= clear_q[1] ? 33'(s2) : {1'b0, acc} + 33'(s2) + 33'(carry);
        t   <= {2'b00, acc[15:0]} + {2'b00, acc[31:16]} + 18'(carry);
        sum <= {u[15:1], u[0] | u[16]};

        clear_q <= {clear_q[0], clear};
        {sum_valid, last_q} <= {last_q, last};
    end
endmodule
