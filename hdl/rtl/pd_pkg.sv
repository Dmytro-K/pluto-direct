// SPDX-License-Identifier: BSD-2-Clause
// Shared types and constants of the pluto_direct core.
// The wire format constants mirror iqnet_proto.h; keep them in step.
/* verilator lint_off UNUSEDPARAM */
package pd_pkg;

    localparam logic [31:0] IQNET_MAGIC = 32'h3151_4e49;         // 'I' 'N' 'Q' '1'
    localparam logic [31:0] IQNET_TX_MAGIC = 32'h3154_4e49;      // 'I' 'N' 'T' '1'
    localparam logic [31:0] IQNET_STATUS_MAGIC = 32'h3153_4e49;  // 'I' 'N' 'S' '1'

    localparam int IQNET_HDR_LEN = 16;
    localparam int IQNET_BURST = 24;
    localparam int IQNET_MAX_PAYLOAD = 8952;
    localparam int IQNET_STATUS_LEN = 64;

    localparam logic [1:0] SPEED_1G = 2'b10;

    // Values of TX_FORMAT[2:0] and RX_CODEC[2:0]
    typedef enum logic [2:0] {
        FMT_CS16 = 3'd0,
        FMT_CS12 = 3'd1,
        FMT_CS8  = 3'd2,
        FMT_AD8  = 3'd3,  // ADLNS8-B32
        FMT_AD6  = 3'd4   // ADLNS6-B32
    } fmt_t;

    // Network addresses of one stream. MAC byte 0 (first on the wire) is in
    // [47:40], the first IPv4 octet in [31:24].
    typedef struct packed {
        logic [47:0] host_mac;
        logic [47:0] local_mac;
        logic [31:0] host_ip;
        logic [31:0] local_ip;
        logic [15:0] host_port;
        logic [15:0] local_port;
    } net_cfg_t;

    // RX data descriptor: one accepted payload in the data FIFO.
    typedef struct packed {
        logic [15:0] csum;    // folded, not inverted sum of the payload's network order words
        logic [63:0] offset;  // stream byte offset of the payload
        logic [31:0] seq;
    } rx_desc_t;

    // TX data descriptor: one accepted datagram in the TX FIFO. One word is 8 bytes.
    typedef struct packed {
        logic        eob;           // last datagram of a burst
        logic [44:0] offset_words;  // stream offset of the first payload word
        logic [23:0] gap_words;     // words lost before it, played as zeros
        logic [10:0] len_words;     // payload words in the data FIFO (3..1119)
    } tx_desc_t;

    // Counters of the TX ingress (gmii_rx clock)
    typedef struct packed {
        logic [63:0] datagrams;
        logic [63:0] bytes;
        logic [63:0] received;  // end offset of the last accepted datagram
        logic [31:0] gaps;
        logic [31:0] late;
        logic [31:0] drops;
        logic [31:0] bad;
    } tx_in_stats_t;

    // Counters of the TX player (dac clock)
    typedef struct packed {
        logic [63:0] consumed;  // stream offset of the next byte to play
        logic [31:0] fill;      // bytes waiting in the data FIFO
        logic [31:0] underflows;
        logic [63:0] underflow_samples;
        logic        running;
    } tx_out_stats_t;

endpackage
/* verilator lint_on UNUSEDPARAM */
