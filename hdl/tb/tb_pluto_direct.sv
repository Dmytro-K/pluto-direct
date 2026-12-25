// SPDX-License-Identifier: BSD-2-Clause
// The whole core between the real ADI FIFOs and packers: an AXI master, an ADC and a DAC on the
// 245.76 MHz interface clock, a GEM and a PHY with Linux traffic both ways, an IIO DMA on each
// side, and a host that reads the RX stream and sends TX datagrams under the flow control of the
// status frames. Four unrelated clocks.
//
// x1 streams are random samples, compared bit by bit with a model written from section 2 of
// docs/design.md. Behind the filters every rail carries a tone of its own
// frequency, which shows a wrong factor, format, rail or byte order at once.
`timescale 1ns / 1ps
module tb_pluto_direct;
    import pd_pkg::*;
    import adlns_ref_pkg::*;

    typedef logic [7:0] bytes_t[$];
    typedef logic [3:0][15:0] sample_t;  // {QB, IB, QA, IA}

    localparam real PI = 3.14159265358979323846;
    localparam real L_MHZ = 245.76;
    localparam int FIFO_BYTES = 262144;
    localparam int TONE_N = 1024;        // samples of the stream in one analysis window
    localparam int TONE_K[4] = '{37, 101, 211, 307};  // cycles in a window, per rail

    // ------------------------------------------------------------ clocks, resets
    logic axi_clk = 0, l_clk = 0, smp_clk = 0, gtx_clk = 0, grx_clk = 0;
    logic grx_on = 1;
    logic [1:0] l_div = 0;
    always #5ns axi_clk = ~axi_clk;
    always #2.0345ns l_clk = ~l_clk;
    always @(posedge l_clk) begin  // util_clkdiv
        l_div   = l_div + 1'b1;
        smp_clk = l_div[1];
    end
    always #4.0003ns gtx_clk = ~gtx_clk;
    always #3.9987ns if (grx_on || grx_clk) grx_clk = ~grx_clk;

    logic axi_rst = 1, l_rst = 1, smp_rst = 1, gtx_rst = 1;
    logic [1:0] speed_mode = SPEED_1G;

    // ------------------------------------------------------------ DUT and the ADI cores
    logic [11:0] awaddr = 0, araddr = 0;
    logic awvalid = 0, awready, wvalid = 0, wready, bvalid, bready = 0;
    logic arvalid = 0, arready, rvalid, rready = 0;
    logic [31:0] wdata = 0, rdata;
    logic [1:0] bresp, rresp;

    logic [3:0] l_enable = 0;            // {Q1, I1, Q0, I0} of the ADC
    logic       l_adc_valid = 0;
    sample_t    l_adc = 0;
    logic       adc_valid;
    logic [3:0] adc_enable, pack_enable;
    sample_t    adc_data, pack_data;
    logic       pack_valid;
    logic       s_wr_en, s_wr_ovf, m_wr_en, m_wr_ovf = 0;
    logic [63:0] s_wr_data, m_wr_data;
    logic       adc_ovf;

    logic       dac_req, dac_rsp_valid, upack_rd_en, upack_rd_valid;
    sample_t    dac_rsp, upack_data, l_dac;
    logic [3:0] dac_enable;
    logic       l_dac_req = 0, l_dac_valid;
    logic       dma_valid = 0, dma_ready;
    logic [63:0] dma_data;

    logic [7:0] gem_txd = 0, phy_txd, phy_rxd = 0, gem_rxd;
    logic gem_tx_en = 0, phy_tx_en, phy_tx_er, phy_rx_dv = 0, gem_rx_dv, gem_rx_er;

    util_wfifo #(
        .NUM_OF_CHANNELS(4), .DIN_ADDRESS_WIDTH(4), .DIN_DATA_WIDTH(16), .DOUT_DATA_WIDTH(16)
    ) u_wfifo (
        .din_rst(l_rst), .din_clk(l_clk),
        .din_enable_0(l_enable[0]), .din_valid_0(l_adc_valid), .din_data_0(l_adc[0]),
        .din_enable_1(l_enable[1]), .din_valid_1(l_adc_valid), .din_data_1(l_adc[1]),
        .din_enable_2(l_enable[2]), .din_valid_2(l_adc_valid), .din_data_2(l_adc[2]),
        .din_enable_3(l_enable[3]), .din_valid_3(l_adc_valid), .din_data_3(l_adc[3]),
        .din_ovf(adc_ovf), .dout_rstn(!smp_rst), .dout_clk(smp_clk),
        .dout_enable_0(adc_enable[0]), .dout_valid_0(adc_valid), .dout_data_0(adc_data[0]),
        .dout_enable_1(adc_enable[1]), .dout_data_1(adc_data[1]),
        .dout_enable_2(adc_enable[2]), .dout_data_2(adc_data[2]),
        .dout_enable_3(adc_enable[3]), .dout_data_3(adc_data[3]),
        .dout_ovf(s_wr_ovf));

    util_cpack2 #(.NUM_OF_CHANNELS(4), .SAMPLE_DATA_WIDTH(16)) u_cpack (
        .clk(smp_clk), .reset(smp_rst),
        .enable_0(pack_enable[0]), .enable_1(pack_enable[1]),
        .enable_2(pack_enable[2]), .enable_3(pack_enable[3]),
        .fifo_wr_en(pack_valid),
        .fifo_wr_data_0(pack_data[0]), .fifo_wr_data_1(pack_data[1]),
        .fifo_wr_data_2(pack_data[2]), .fifo_wr_data_3(pack_data[3]),
        .packed_fifo_wr_en(s_wr_en), .packed_fifo_wr_data(s_wr_data),
        .packed_fifo_wr_overflow(s_wr_ovf));

    util_upack2 #(.NUM_OF_CHANNELS(4), .SAMPLE_DATA_WIDTH(16)) u_upack (
        .clk(smp_clk), .reset(smp_rst),
        .enable_0(dac_enable[0]), .enable_1(dac_enable[1]),
        .enable_2(dac_enable[2]), .enable_3(dac_enable[3]),
        .fifo_rd_en(upack_rd_en), .fifo_rd_valid(upack_rd_valid),
        .fifo_rd_data_0(upack_data[0]), .fifo_rd_data_1(upack_data[1]),
        .fifo_rd_data_2(upack_data[2]), .fifo_rd_data_3(upack_data[3]),
        .s_axis_valid(dma_valid), .s_axis_ready(dma_ready), .s_axis_data(dma_data));

    util_rfifo #(
        .DIN_DATA_WIDTH(16), .DOUT_DATA_WIDTH(16), .DIN_ADDRESS_WIDTH(4)
    ) u_rfifo (
        .din_rstn(!smp_rst), .din_clk(smp_clk),
        .din_enable_0(dac_enable[0]), .din_valid_0(dac_req),
        .din_valid_in_0(dac_rsp_valid), .din_data_0(dac_rsp[0]),
        .din_enable_1(dac_enable[1]), .din_valid_in_1(dac_rsp_valid), .din_data_1(dac_rsp[1]),
        .din_enable_2(dac_enable[2]), .din_valid_in_2(dac_rsp_valid), .din_data_2(dac_rsp[2]),
        .din_enable_3(dac_enable[3]), .din_valid_in_3(dac_rsp_valid), .din_data_3(dac_rsp[3]),
        .din_unf(1'b0), .dout_rst(l_rst), .dout_clk(l_clk),
        .dout_enable_0(1'b1), .dout_valid_0(l_dac_req), .dout_valid_out_0(l_dac_valid),
        .dout_data_0(l_dac[0]),
        .dout_enable_1(1'b1), .dout_valid_1(l_dac_req), .dout_data_1(l_dac[1]),
        .dout_enable_2(1'b1), .dout_valid_2(l_dac_req), .dout_data_2(l_dac[2]),
        .dout_enable_3(1'b1), .dout_valid_3(l_dac_req), .dout_data_3(l_dac[3]));

    pluto_direct dut (
        .s_axi_lite_clk(axi_clk), .s_axi_lite_rst(axi_rst),
        .s_axi_lite_awaddr(awaddr), .s_axi_lite_awprot(3'd0),
        .s_axi_lite_awvalid(awvalid), .s_axi_lite_awready(awready),
        .s_axi_lite_wdata(wdata), .s_axi_lite_wstrb(4'hf),
        .s_axi_lite_wvalid(wvalid), .s_axi_lite_wready(wready),
        .s_axi_lite_bresp(bresp), .s_axi_lite_bvalid(bvalid), .s_axi_lite_bready(bready),
        .s_axi_lite_araddr(araddr), .s_axi_lite_arprot(3'd0),
        .s_axi_lite_arvalid(arvalid), .s_axi_lite_arready(arready),
        .s_axi_lite_rdata(rdata), .s_axi_lite_rresp(rresp),
        .s_axi_lite_rvalid(rvalid), .s_axi_lite_rready(rready),
        .smp_clk(smp_clk), .smp_rst(smp_rst),
        .adc_enable_0(adc_enable[0]), .adc_enable_1(adc_enable[1]),
        .adc_enable_2(adc_enable[2]), .adc_enable_3(adc_enable[3]),
        .adc_valid(adc_valid),
        .adc_data_0(adc_data[0]), .adc_data_1(adc_data[1]),
        .adc_data_2(adc_data[2]), .adc_data_3(adc_data[3]),
        .pack_enable_0(pack_enable[0]), .pack_enable_1(pack_enable[1]),
        .pack_enable_2(pack_enable[2]), .pack_enable_3(pack_enable[3]),
        .pack_valid(pack_valid),
        .pack_data_0(pack_data[0]), .pack_data_1(pack_data[1]),
        .pack_data_2(pack_data[2]), .pack_data_3(pack_data[3]),
        .s_fifo_wr_en(s_wr_en), .s_fifo_wr_data(s_wr_data), .s_fifo_wr_overflow(s_wr_ovf),
        .m_fifo_wr_en(m_wr_en), .m_fifo_wr_data(m_wr_data), .m_fifo_wr_overflow(m_wr_ovf),
        .dac_req(dac_req), .dac_rsp_valid(dac_rsp_valid),
        .dac_rsp_data_0(dac_rsp[0]), .dac_rsp_data_1(dac_rsp[1]),
        .dac_rsp_data_2(dac_rsp[2]), .dac_rsp_data_3(dac_rsp[3]),
        .upack_rd_en(upack_rd_en), .upack_rd_valid(upack_rd_valid),
        .upack_rd_data_0(upack_data[0]), .upack_rd_data_1(upack_data[1]),
        .upack_rd_data_2(upack_data[2]), .upack_rd_data_3(upack_data[3]),
        .gmii_tx_clk(gtx_clk), .gmii_tx_rst(gtx_rst),
        .gem_txd(gem_txd), .gem_tx_en(gem_tx_en), .gem_tx_er(1'b0),
        .phy_txd(phy_txd), .phy_tx_en(phy_tx_en), .phy_tx_er(phy_tx_er),
        .gmii_rx_clk(grx_clk),
        .phy_rxd(phy_rxd), .phy_rx_dv(phy_rx_dv), .phy_rx_er(1'b0),
        .gem_rxd(gem_rxd), .gem_rx_dv(gem_rx_dv), .gem_rx_er(gem_rx_er),
        .speed_mode(speed_mode));

    // The count for channel 0 is a constant, and an always block that waits for a change of it
    // never runs. Without this it would keep the random value of +verilator+rand+reset+2.
    initial begin
        u_cpack.i_cpack.i_pack_shell.genblk1.prefix_count = '0;
        u_upack.i_upack.i_pack_shell.genblk1.prefix_count = '0;
    end

    // ------------------------------------------------------------ registers
    semaphore axi_bus = new(1);

    task automatic wr(logic [11:0] addr, logic [31:0] data);
        logic aw, w;
        axi_bus.get();
        @(posedge axi_clk);
        #1ns;
        awaddr  = addr;
        wdata   = data;
        awvalid = 1;
        wvalid  = 1;
        bready  = 1;
        while (awvalid || wvalid) begin
            @(posedge axi_clk);
            aw = awready;
            w  = wready;
            #1ns;
            if (aw) awvalid = 0;
            if (w) wvalid = 0;
        end
        while (!bvalid) @(posedge axi_clk) #1ns;
        if (bresp != 0) $fatal(1, "bresp");
        @(posedge axi_clk);
        #1ns;
        bready = 0;
        axi_bus.put();
    endtask

    task automatic rd(logic [11:0] addr, output logic [31:0] data);
        logic taken;
        axi_bus.get();
        @(posedge axi_clk);
        #1ns;
        araddr  = addr;
        arvalid = 1;
        rready  = 1;
        taken   = 0;
        while (!taken) begin
            @(posedge axi_clk);
            taken = arready;
            #1ns;
        end
        arvalid = 0;
        while (!rvalid) @(posedge axi_clk) #1ns;
        data = rdata;
        @(posedge axi_clk);
        #1ns;
        rready = 0;
        axi_bus.put();
    endtask

    task automatic rd64(logic [11:0] addr, output longint data);
        logic [31:0] lo, hi;
        rd(addr, lo);
        rd(addr + 12'd4, hi);
        data = {hi, lo};
    endtask

    task automatic expect_reg(logic [11:0] addr, logic [31:0] want);
        logic [31:0] got;
        rd(addr, got);
        if (got != want) $fatal(1, "register %h: %h, expected %h", addr, got, want);
    endtask

    // Waits until (register & mask) == want
    task automatic poll(logic [11:0] addr, logic [31:0] mask, logic [31:0] want, string what);
        logic [31:0] got;
        for (int i = 0; i < 5000; i++) begin
            rd(addr, got);
            if ((got & mask) == want) return;
        end
        $fatal(1, "%s: register %h stays %h", what, addr, got);
    endtask

    // ------------------------------------------------------------ frames
    logic [31:0] crc_table[256];
    initial begin
        for (int i = 0; i < 256; i++) begin
            logic [31:0] c;
            c = i;
            repeat (8) c = c[0] ? (c >> 1) ^ 32'hEDB8_8320 : c >> 1;
            crc_table[i] = c;
        end
    end

    function automatic logic [31:0] crc32(ref bytes_t f, input int from);
        logic [31:0] c;
        c = '1;
        for (int i = from; i < f.size(); i++) c = (c >> 8) ^ crc_table[c[7:0] ^ f[i]];
        return c;
    endfunction

    function automatic void put(ref bytes_t f, input logic [63:0] v, input int n);
        for (int i = n - 1; i >= 0; i--) f.push_back(v[8*i+:8]);  // network order
    endfunction

    function automatic void put_le(ref bytes_t f, input logic [63:0] v, input int n);
        for (int i = 0; i < n; i++) f.push_back(v[8*i+:8]);
    endfunction

    function automatic void put_fcs(ref bytes_t f);
        put_le(f, 64'(~crc32(f, 0)), 4);
    endfunction

    function automatic logic [63:0] be(ref bytes_t f, input int at, input int n);
        be = 0;
        for (int i = 0; i < n; i++) be = be << 8 | 64'(f[at+i]);
    endfunction

    function automatic logic [63:0] le(ref bytes_t f, input int at, input int n);
        le = 0;
        for (int i = 0; i < n; i++) le[8*i+:8] = f[at+i];
    endfunction

    function automatic net_cfg_t random_cfg(logic [15:0] local_port);
        net_cfg_t c;
        c = {$urandom, $urandom, $urandom, $urandom, $urandom, $urandom, $urandom};
        c.host_mac[40]  = 0;
        c.local_mac[40] = 0;
        c.local_port    = local_port;
        return c;
    endfunction

    function automatic void linux_frame(ref bytes_t f);
        int n;
        static logic [15:0] types[4] = '{16'h0800, 16'h0806, 16'h86DD, 16'h88B5};
        f.delete();
        case ($urandom_range(3))
            0:       n = 60;
            1:       n = 1514;
            default: n = $urandom_range(60, 1514);
        endcase
        repeat (12) f.push_back(8'($urandom));
        put(f, 64'(types[$urandom_range(3)]), 2);
        while (f.size() < n) f.push_back(8'($urandom));
        put_fcs(f);
    endfunction

    // ------------------------------------------------------------ formats, contract section 2
    // Appends the bytes of 8 samples (CS12 packs no fewer) with lanes rails from `first` on.
    // Values are right aligned integers of the width of the format.
    function automatic void encode8(ref bytes_t f, input fmt_t fmt, input int first,
                                    input int lanes, input sample_t s[8]);
        logic [95:0] bits;
        case (fmt)
            FMT_CS12: begin
                logic [95:0] rail[4];
                for (int l = 0; l < lanes; l++) begin
                    for (int k = 0; k < 8; k++) bits[95-12*k-:12] = s[k][first+l][11:0];
                    rail[l] = bits;
                end
                for (int w = 0; w < 6; w++) begin
                    for (int l = 0; l < lanes; l++) begin
                        f.push_back(rail[l][95-16*w-:8]);
                        f.push_back(rail[l][87-16*w-:8]);
                    end
                end
            end
            FMT_CS8: for (int k = 0; k < 8; k++)
                for (int l = 0; l < lanes; l++) f.push_back(s[k][first+l][7:0]);
            default: for (int k = 0; k < 8; k++)
                for (int l = 0; l < lanes; l++) put_le(f, 64'(s[k][first+l]), 2);
        endcase
    endfunction

    // Rail `l` of `lanes` of sample k, right aligned and sign extended
    function automatic int decode(ref bytes_t f, input int at, input fmt_t fmt, input int lanes,
                                  input int l, input int k);
        logic [11:0] v;
        case (fmt)
            FMT_CS12: begin
                for (int b = 0; b < 12; b++) begin
                    int n;
                    n = 12 * k + b;
                    v[11-b] = f[at + (n/16)*2*lanes + 2*l + (n/8)%2][7-n%8];
                end
                return int'($signed(v));
            end
            FMT_CS8: return int'($signed(f[at+k*lanes+l]));
            default: return int'($signed(16'(le(f, at + 2 * (k * lanes + l), 2))));
        endcase
    endfunction

    function automatic int bytes_per_rail_x2(fmt_t fmt);
        return fmt == FMT_CS16 ? 4 : fmt == FMT_CS12 ? 3 : 2;
    endfunction

    // Level of a tone against everything else in the window, in dB, or -1 for a wrong amplitude
    function automatic real tone_snr(ref real x[$], input int from, input int n, input int cycles,
                                     input real amplitude);
        real c, s, p, a2, w;
        c = 0.0;
        s = 0.0;
        p = 0.0;
        w = 2.0 * PI * cycles / n;
        for (int i = 0; i < n; i++) begin
            c += x[from+i] * $cos(w * i);
            s += x[from+i] * $sin(w * i);
            p += x[from+i] * x[from+i];
        end
        a2 = (c * c + s * s) * 4.0 / n / n;
        if (a2 < amplitude * amplitude * 0.97 || a2 > amplitude * amplitude * 1.03) return -1.0;
        return 10.0 * $log10(a2 / 2.0 / (p / n - a2 / 2.0 + 1.0e-9));
    endfunction

    // ------------------------------------------------------------ ADC
    int adc_every = 4;     // l_clk cycles per sample
    logic adc_on = 0;
    logic adc_tone = 0;
    int adc_factor = 1;
    int adc_cnt = 0;
    longint adc_n = 0;

    function automatic sample_t adc_next();
        sample_t s;
        for (int r = 0; r < 4; r++) begin
            if (adc_tone) s[r] = 16'(int'(1800.0 * $sin(2.0 * PI * TONE_K[r] * adc_n
                                                        / (TONE_N * adc_factor))));
            else s[r] = 16'($signed(12'($urandom)));
        end
        return s;
    endfunction

    always @(posedge l_clk) begin
        l_adc_valid <= 0;
        if (adc_on) begin
            adc_cnt <= adc_cnt + 1 >= adc_every ? 0 : adc_cnt + 1;
            if (adc_cnt == 0) begin
                l_adc_valid <= 1;
                l_adc       <= adc_next();
                adc_n++;
            end
        end
    end

    // ------------------------------------------------------------ model of the packed stream
    localparam logic [7:0] SYNC[20] = '{
        8'ha1, 8'h5c, 8'h1e, 8'hab, 8'hd2, 8'hc5, 8'hef, 8'h12, 8'h37, 8'h9a,
        8'h4d, 8'h6b, 8'he1, 8'hf0, 8'h8a, 8'h3c, 8'h56, 8'h7d, 8'h91, 8'h24};

    fmt_t rx_fmt = FMT_CS16;
    logic [1:0] rx_mask = 0;
    logic gold_on = 0;
    logic [63:0] gold[$];     // every word util_cpack2 has to deliver since the format change
    bytes_t gold_b;           // bytes of the next one
    int gold_at = 0;          // words delivered
    sample_t g12[8];
    int g12_n = 0, g_burst = 0;
    int g_err[4];
    int sync_n[2] = '{0, 0};
    int sync_words = 0;

    function automatic int cs8_shape(int r, int x);
        int acc, v;
        acc = x + g_err[r];
        v = int'($floor((acc + 8) / 16.0));
        if (v > 127) v = 127;
        if (v < -128) v = -128;
        g_err[r] = acc - 16 * v;
        if (g_err[r] > 2040) g_err[r] = 2040;
        return v;
    endfunction

    function automatic void gold_add(sample_t s);
        int first, lanes;
        first = rx_mask[0] ? 0 : 2;
        lanes = rx_mask == 3 ? 4 : 2;
        case (rx_fmt)
            FMT_CS12: begin
                g12[g12_n] = s;
                g12_n++;
                if (g12_n == 8) begin
                    g12_n = 0;
                    g_burst++;
                    if (g_burst % 32768 == 0) begin
                        for (int c = 0; c < 2; c++) sync_n[c] += int'(rx_mask[c]);
                        for (int b = 0; b < 24; b += 4)
                            for (int c = 0; c < 2; c++)
                                for (int i = b; i < b + 4 && rx_mask[c]; i++)
                                    gold_b.push_back(i < 20 ? SYNC[i] : sync_n[c][8*(i-20)+:8]);
                        sync_words++;
                    end else begin
                        encode8(gold_b, FMT_CS12, first, lanes, g12);
                    end
                end
            end
            FMT_CS8: for (int l = first; l < first + lanes; l++)
                gold_b.push_back(8'(cs8_shape(l, int'($signed(s[l])))));
            default: for (int l = first; l < first + lanes; l++) put_le(gold_b, 64'(s[l]), 2);
        endcase
        while (gold_b.size() >= 8) begin
            logic [63:0] w;
            for (int i = 0; i < 8; i++) w[8*i+:8] = gold_b.pop_front();
            gold.push_back(w);
        end
    endfunction

    longint dma_rx_words = 0;
    logic rx_enabled = 0;     // the last value written to CTRL.enable
    logic rx_armed_tb = 0;    // ... and the armed bit has followed it

    always @(posedge smp_clk) begin
        if (adc_valid && gold_on) gold_add(adc_data);
        if (s_wr_en && gold_on) begin
            if (gold_at >= gold.size()) $fatal(1, "util_cpack2 word without samples");
            if (s_wr_data != gold[gold_at])
                $fatal(1, "fmt %0d mask %b word %0d: %h, expected %h", rx_fmt, rx_mask, gold_at,
                       s_wr_data, gold[gold_at]);
            gold_at++;
        end
        if (m_wr_en) begin
            dma_rx_words++;
            if (!s_wr_en || m_wr_data != s_wr_data) $fatal(1, "RX DMA word");
            if (rx_enabled && rx_armed_tb) $fatal(1, "RX DMA word while streaming");
        end
        if (s_wr_en && !m_wr_en && !rx_enabled && !rx_armed_tb) $fatal(1, "RX DMA word lost");
        if (s_wr_ovf && (!m_wr_ovf || (rx_enabled && rx_armed_tb))) $fatal(1, "RX DMA overflow");
        if (m_wr_ovf && !s_wr_ovf && !rx_enabled && !rx_armed_tb) $fatal(1, "overflow lost");
        m_wr_ovf <= $urandom_range(50) == 0;
    end

    // ------------------------------------------------------------ PHY transmit side
    bytes_t wf;               // frame on the wire, with its preamble
    int wire_idle = 100;
    longint wire_bytes = 0;   // with preamble and the minimum gap
    bytes_t ltx_exp[$];       // frames the GEM has sent
    int ltx_n = 0, st_n = 0, rx_total = 0;

    always @(posedge gtx_clk) begin
        if (gtx_rst) begin
            wf.delete();
        end else if (phy_tx_en) begin
            if (wf.size() == 0 && wire_idle < 12) $fatal(1, "gap of %0d on the wire", wire_idle);
            if (phy_tx_er) $fatal(1, "tx_er on the wire");
            wf.push_back(phy_txd);
            wire_idle = 0;
        end else begin
            wire_idle++;
            if (wf.size() != 0) begin
                wire_bytes += longint'(wf.size()) + 12;
                wire_frame();
                wf.delete();
            end
        end
    end

    function automatic void wire_frame();
        for (int i = 0; i < 8; i++)
            if (wf[i] != (i == 7 ? 8'hD5 : 8'h55)) $fatal(1, "preamble");
        if (crc32(wf, 8) != 32'hDEBB_20E3) $fatal(1, "FCS on the wire");
        if (wf.size() > 70 && le(wf, 50, 4) == 64'(IQNET_MAGIC)) begin
            check_rx_frame();
        end else if (wf.size() > 70 && le(wf, 50, 4) == 64'(IQNET_STATUS_MAGIC)) begin
            check_status();
        end else begin
            if (ltx_exp.size() == 0) $fatal(1, "unknown frame on the wire");
            if (wf.size() != ltx_exp[0].size() + 8) $fatal(1, "Linux TX frame length");
            foreach (ltx_exp[0][i])
                if (wf[i+8] != ltx_exp[0][i]) $fatal(1, "Linux TX frame byte %0d", i);
            void'(ltx_exp.pop_front());
            ltx_n++;
        end
    endfunction

    // Ethernet, IPv4 and UDP headers in front of a payload of n bytes, without the FCS
    function automatic void check_headers(net_cfg_t c, int n, logic udp_csum);
        logic [31:0] sum;
        if (wf.size() != 8 + 14 + 20 + 8 + n + 4) $fatal(1, "frame length %0d", wf.size());
        if (be(wf, 8, 6) != 64'(c.host_mac) || be(wf, 14, 6) != 64'(c.local_mac)
            || be(wf, 20, 4) != 64'h0800_4500 || be(wf, 24, 2) != 64'(28 + n)
            || be(wf, 31, 1) != 64'h11 || be(wf, 34, 4) != 64'(c.local_ip)
            || be(wf, 38, 4) != 64'(c.host_ip) || be(wf, 42, 2) != 64'(c.local_port)
            || be(wf, 44, 2) != 64'(c.host_port) || be(wf, 46, 2) != 64'(8 + n))
            $fatal(1, "headers");
        sum = 0;
        for (int i = 22; i < 42; i += 2) sum += 32'({wf[i], wf[i+1]});
        sum = 32'(sum[15:0]) + 32'(sum[31:16]);
        if (sum != 32'hFFFF) $fatal(1, "IPv4 checksum");
        if (!udp_csum) begin
            if (be(wf, 48, 2) != 0) $fatal(1, "UDP checksum");
        end else begin
            sum = 32'h11 + 32'(8 + n);
            for (int i = 34; i < 50 + n; i += 2) sum += 32'({wf[i], wf[i+1]});
            repeat (2) sum = 32'(sum[15:0]) + 32'(sum[31:16]);
            if (sum != 32'hFFFF) $fatal(1, "UDP checksum");
        end
    endfunction

    // The line is full when a datagram is lost: the FIFOs hold at least 70 us of data, and as long
    // as they hold a frame the wire may not rest for longer than the gap and a hand-over.
    localparam int REST_MAX = 12 + 8;
    realtime wire_rest = 0;   // the last time it did
    logic [63:0] ovf_q = 0;
    int ovf_n = 0;

    always @(posedge gtx_clk)
        if (wire_idle > REST_MAX || speed_mode != SPEED_1G) wire_rest = $realtime;

    always @(posedge smp_clk) begin
        if (!smp_rst && dut.u_rx_stream.ovf > ovf_q) begin
            ovf_n++;
            if (speed_mode == SPEED_1G && $realtime - wire_rest < 50us)
                $fatal(1, "RX datagram lost, but the wire rested %.1f us ago",
                       ($realtime - wire_rest) / 1us);
        end
        ovf_q = dut.u_rx_stream.ovf;
    end

    // ------------------------------------------------------------ host: RX stream
    net_cfg_t rxc;
    int rx_payload = 0;
    logic rx_live = 0;        // stream frames are allowed on the wire
    int rx_n = 0;             // datagrams of this session
    int rx_missing = 0;
    longint rx_next = 0;
    int rx_base = -1;         // index in gold of the first word of the stream
    int rx_from = 0;          // ... which is not below this one
    bytes_t rx_cap;

    function automatic void check_rx_frame();
        longint offset;
        int at, words;
        if (!rx_live) $fatal(1, "RX datagram without a session");
        check_headers(rxc, 16 + rx_payload, 1);
        if (le(wf, 54, 4) != 64'(rx_n)) $fatal(1, "RX seq %0d, not %0d", le(wf, 54, 4), rx_n);
        offset = le(wf, 58, 8);
        if (offset < rx_next || (offset - rx_next) % rx_payload != 0)
            $fatal(1, "RX offset %0d, expected %0d", offset, rx_next);
        rx_missing += int'((offset - rx_next) / rx_payload);
        rx_next = offset + rx_payload;
        rx_n++;
        rx_total++;
        if (!gold_on) begin
            for (int i = 0; i < rx_payload; i++) rx_cap.push_back(wf[66+i]);
            return;
        end
        words = rx_payload / 8;
        if (rx_base < 0) begin
            for (at = rx_from; at + words <= gold.size(); at++) begin
                if (gold[at] == le(wf, 66, 8) && gold[at+1] == le(wf, 74, 8)) break;
            end
            if (at + words > gold.size()) $fatal(1, "RX stream starts with unknown data");
            rx_base = at - int'(offset / 8);
        end
        at = rx_base + int'(offset / 8);
        if (at + words > gold.size()) $fatal(1, "RX data before its samples");
        for (int i = 0; i < words; i++) begin
            if (le(wf, 66 + 8 * i, 8) != gold[at+i])
                $fatal(1, "fmt %0d mask %b: RX word %0d of datagram %0d", rx_fmt, rx_mask, i,
                       rx_n - 1);
        end
    endfunction

    // ------------------------------------------------------------ host: TX stream
    net_cfg_t txc;
    logic tx_live = 0;        // status frames are allowed on the wire
    int tx_st_seq = 0;
    longint tx_sent = 0, tx_consumed = 0;
    int tx_seq = 0;
    longint tx_ends[$];       // ends of the datagrams that are not consumed yet
    logic [31:0] st_underflows = 0;

    function automatic void check_status();
        longint consumed, received;
        if (!tx_live) $fatal(1, "status frame without a session");
        check_headers(txc, 64, 0);
        if (le(wf, 54, 4) != 64'(tx_st_seq)) $fatal(1, "status seq");
        tx_st_seq++;
        consumed = le(wf, 58, 8);
        received = le(wf, 66, 8);
        if (consumed < tx_consumed || consumed > tx_sent || received > tx_sent)
            $fatal(1, "status: consumed %0d after %0d, received %0d, sent %0d", consumed,
                   tx_consumed, received, tx_sent);
        if (le(wf, 98, 4) != 64'(FIFO_BYTES)) $fatal(1, "status capacity");
        tx_consumed   = consumed;
        st_underflows = 32'(le(wf, 78, 4));
        while (tx_ends.size() != 0 && tx_ends[0] <= consumed) void'(tx_ends.pop_front());
        st_n++;
    endfunction

    function automatic void tx_frame(ref bytes_t f, input longint offset, input logic eob,
                                     ref bytes_t data);
        int n;
        n = data.size();
        f.delete();
        put(f, 64'(txc.local_mac), 6);
        put(f, 64'(txc.host_mac), 6);
        put(f, 64'h0800_4500, 4);
        put(f, 64'(44 + n), 2);
        put(f, 64'h1234_4000_4011_0000, 8);  // the PL does not look at the header checksum
        put(f, 64'(txc.host_ip), 4);
        put(f, 64'(txc.local_ip), 4);
        put(f, 64'(txc.host_port), 2);
        put(f, 64'(txc.local_port), 2);
        put(f, 64'(24 + n), 2);
        put(f, 0, 2);
        put_le(f, 64'(IQNET_TX_MAGIC), 4);
        put_le(f, 64'(tx_seq), 4);
        put_le(f, 64'(offset) | 64'(eob) << 48, 8);
        foreach (data[i]) f.push_back(data[i]);
        put_fcs(f);
        tx_seq++;
    endfunction

    // A frame of the stream with one wrong header field: it belongs to Linux
    function automatic void decoy_frame(ref bytes_t f);
        bytes_t data;
        int at;
        static int fields[10] = '{0, 12, 14, 20, 21, 23, 29, 33, 35, 37};
        repeat (24) data.push_back(8'($urandom));
        tx_frame(f, tx_sent, 0, data);
        tx_seq--;
        repeat (4) void'(f.pop_back());
        at = fields[$urandom_range(9)];
        f[at] = f[at] ^ (at == 20 ? 8'h20 : 8'h01);
        put_fcs(f);
    endfunction

    // ------------------------------------------------------------ PHY receive side
    bytes_t lrx_q[$], ptx_q[$];
    bytes_t gem_exp[$];
    logic lrx_turn = 0;
    logic stray_ok = 0;       // TX starts or stops: stream frames may pass to the GEM
    int lrx_n = 0, stray_n = 0, decoy_n = 0;

    initial forever begin
        bytes_t f;
        if (lrx_q.size() != 0 && (lrx_turn || ptx_q.size() == 0)) begin
            f = lrx_q.pop_front();
            gem_exp.push_back(f);
            lrx_turn = 0;
        end else if (ptx_q.size() != 0) begin
            f = ptx_q.pop_front();
            lrx_turn = 1;
        end else begin
            @(posedge grx_clk);
            continue;
        end
        for (int i = 0; i < 8 + f.size(); i++) begin
            @(posedge grx_clk);
            phy_rx_dv <= 1;
            phy_rxd   <= i < 7 ? 8'h55 : i == 7 ? 8'hD5 : f[i-8];
        end
        @(posedge grx_clk);
        phy_rx_dv <= 0;
        phy_rxd   <= 0;
        repeat (11) @(posedge grx_clk);
    end

    bytes_t gf;
    always @(posedge grx_clk) begin
        if (gem_rx_er) $fatal(1, "rx_er at the GEM");
        if (gem_rx_dv) begin
            gf.push_back(gem_rxd);
        end else if (gf.size() != 0) begin
            gem_frame();
            gf.delete();
        end
    end

    function automatic void gem_frame();
        logic same;
        same = gem_exp.size() != 0 && gf.size() == gem_exp[0].size() + 8;
        for (int i = 0; same && i < gem_exp[0].size(); i++) same = gf[i+8] == gem_exp[0][i];
        if (same) begin
            void'(gem_exp.pop_front());
            lrx_n++;
        end else if (stray_ok && gf.size() > 70 && crc32(gf, 8) == 32'hDEBB_20E3
                     && le(gf, 50, 4) == 64'(IQNET_TX_MAGIC)) begin
            stray_n++;
        end else begin
            $fatal(1, "GEM received a frame of %0d bytes that is not the next of Linux",
                   gf.size());
        end
    endfunction

    // ------------------------------------------------------------ Linux traffic
    int ltx_load = 5, lrx_load = 5;   // percent of the line

    function automatic int pause(int len, int load);
        return 2 * $urandom_range(len * (100 - load) / load);
    endfunction

    initial forever begin
        bytes_t f;
        if (ltx_load == 0 || gtx_rst) begin
            repeat (100) @(posedge gtx_clk);
            continue;
        end
        linux_frame(f);
        ltx_exp.push_back(f);
        for (int i = 0; i < 8 + f.size(); i++) begin
            @(posedge gtx_clk);
            gem_tx_en <= 1;
            gem_txd   <= i < 7 ? 8'h55 : i == 7 ? 8'hD5 : f[i-8];
        end
        @(posedge gtx_clk);
        gem_tx_en <= 0;
        repeat (11 + pause(f.size(), ltx_load)) @(posedge gtx_clk);
    end

    initial forever begin
        bytes_t f;
        if (lrx_load == 0 || lrx_q.size() > 3) begin
            repeat (100) @(posedge grx_clk);
            continue;
        end
        if (tx_live && $urandom_range(3) == 0) begin
            decoy_frame(f);
            decoy_n++;
        end else begin
            linux_frame(f);
        end
        lrx_q.push_back(f);
        repeat (12 + f.size() + pause(f.size(), lrx_load)) @(posedge grx_clk);
    end

    // ------------------------------------------------------------ IIO TX DMA
    localparam logic [31:0] DMA_TAG = 32'hD3A5_5C3B;
    logic [31:0] dma_tx_n = 0;
    assign dma_data = {DMA_TAG, dma_tx_n};
    always @(posedge smp_clk) begin
        if (dma_valid && dma_ready) dma_tx_n <= dma_tx_n + 1;
        if (!dma_valid || dma_ready) dma_valid <= !smp_rst && $urandom_range(9) != 0;
    end

    // ------------------------------------------------------------ DAC
    typedef enum {D_DMA, D_EXACT, D_TONE} dac_mode_t;
    dac_mode_t dac_mode = D_DMA;
    int dac_every = 4, dac_cnt = 0, dac_n = 0;
    logic tx_armed_tb = 0;
    logic hole_ok = 0;
    logic [31:0] dma_dac_n = 0;
    longint dma_dac_total = 0;
    sample_t dq[$];           // what the DAC has to play
    int played = 0;
    sample_t dcap[$];

    always @(posedge l_clk) begin
        l_dac_req <= 0;
        if (!l_rst) begin
            dac_cnt <= dac_cnt + 1 >= dac_every ? 0 : dac_cnt + 1;
            l_dac_req <= dac_cnt == 0;
        end
        if (l_dac_valid) begin
            dac_n++;
            if (dac_n > 64) dac_sample(l_dac);  // util_rfifo starts with what its RAM held
        end
    end

    function automatic void dac_sample(sample_t s);
        if (s[3:2] == DMA_TAG) begin
            if (tx_armed_tb) $fatal(1, "DMA sample during a TX session");
            if (dma_dac_total != 0 && s[1:0] != dma_dac_n + 1)
                $fatal(1, "DMA sample %0d after %0d", s[1:0], dma_dac_n);
            dma_dac_n = s[1:0];
            dma_dac_total++;
        end else if (dac_mode == D_TONE) begin
            if (s != 0 || dcap.size() != 0) dcap.push_back(s);
        end else if (s != 0) begin
            if (dq.size() == 0) $fatal(1, "DAC plays %h, nothing was sent", s);
            if (s != dq[0]) $fatal(1, "DAC sample %0d: %h, expected %h", played, s, dq[0]);
            void'(dq.pop_front());
            played++;
        end else if (tx_armed_tb && dac_mode == D_EXACT && played != 0 && dq.size() != 0
                     && !hole_ok) begin
            $fatal(1, "hole after %0d samples, %0d to play", played, dq.size());
        end
    endfunction

    // ------------------------------------------------------------ RX sessions
    // Payload bytes per microsecond that fit next to headers, status frames and some Linux
    function automatic real line_rate(int payload);
        return 125.0 * payload / (payload + 100) * 0.8;
    endfunction

    function automatic int slowest(fmt_t fmt, int lanes, real factor, int payload);
        int e;
        e = int'($ceil(bytes_per_rail_x2(fmt) * lanes / 2.0 * L_MHZ / factor
                       / line_rate(payload)));
        return e < 4 ? 4 : e;
    endfunction

    // AD9361 and IIO side: format, channels and factor; the ADC pauses so that the model knows
    // the first sample
    task automatic rx_setup(fmt_t fmt, logic [1:0] mask, int dlog, int every);
        logic [1:0] pair;
        adc_on = 0;
        repeat (400) @(posedge l_clk);
        l_enable = 0;
        repeat (100) @(posedge l_clk);
        gold_on = 0;
        wr(12'h074, 32'(dlog));
        expect_reg(12'h074, 32'(dlog));
        pair = fmt == FMT_CS16 ? 2'b11 : fmt == FMT_CS8 ? 2'b01 : 2'b10;  // {Q, I}
        l_enable   = {mask[1] ? pair : 2'b00, mask[0] ? pair : 2'b00};
        rx_fmt     = fmt;
        rx_mask    = mask;
        adc_every  = every;
        adc_tone   = dlog != 0;
        adc_factor = 1 << dlog;
        gold.delete();
        gold_b.delete();
        gold_at = 0;
        g12_n   = 0;
        g_burst = 0;
        g_err   = '{0, 0, 0, 0};
        repeat (200) @(posedge l_clk);
        gold_on = dlog == 0;
        adc_on  = 1;
    endtask

    int rx_l0, rx_l1;   // Linux frames on the wire around the start of the session

    task automatic rx_start(int payload);
        rxc        = random_cfg(16'($urandom));
        rx_payload = payload;
        wr(12'h010, rxc.host_mac[31:0]);
        wr(12'h014, 32'(rxc.host_mac[47:32]));
        wr(12'h018, rxc.local_mac[31:0]);
        wr(12'h01C, 32'(rxc.local_mac[47:32]));
        wr(12'h020, rxc.local_ip);
        wr(12'h024, rxc.host_ip);
        wr(12'h028, {rxc.local_port, rxc.host_port});
        wr(12'h02C, 32'(payload));
        rx_n       = 0;
        rx_missing = 0;
        rx_next    = 0;
        rx_base    = -1;
        rx_from    = gold_at;
        rx_cap.delete();
        rx_live    = 1;
        rx_l0      = ltx_n;
        rx_enabled = 1;
        wr(12'h008, 32'h3);
        poll(12'h00C, 32'h7, 32'h7, "RX armed, streaming, 1G");
        rx_armed_tb = 1;
        rx_l1 = ltx_n;
    endtask

    // The snapshot lies between two counts of the host
    task automatic rx_snapshot_running();
        int n0, n1, missing;
        longint d, b, o, f, x;
        logic [31:0] hwm;
        n0 = rx_n;
        missing = rx_missing;
        wr(12'h008, 32'h7);
        poll(12'h00C, 32'h8, 32'h8, "RX snapshot");
        n1 = rx_n;
        rd64(12'h040, d);
        rd64(12'h048, b);
        rd64(12'h050, o);
        rd64(12'h058, f);
        rd64(12'h060, x);
        rd(12'h068, hwm);
        // A frame counts when it leaves the framer, a few clocks before the host has it
        if (d < n0 || d > n1 + 1 || b != d * rx_payload || o < missing || x != 0
            || f < ltx_n - rx_l1 - 20 || hwm > 4096)
            $fatal(1, "RX snapshot: %0d datagrams (%0d..%0d), %0d bytes, %0d overflows, Linux %0d",
                   d, n0, n1, b, o, f);
    endtask

    task automatic rx_stop(logic clean);
        longint d, b, o, f, x;
        int l0, l1;
        l0 = ltx_n;
        rx_enabled  = 0;
        wr(12'h008, 32'h2);
        poll(12'h00C, 32'h1, 32'h0, "RX disarmed");
        rx_armed_tb = 0;
        rx_live     = 0;
        l1 = ltx_n;
        wr(12'h008, 32'h6);
        poll(12'h00C, 32'h8, 32'h8, "RX snapshot");
        rd64(12'h040, d);
        rd64(12'h048, b);
        rd64(12'h050, o);
        rd64(12'h058, f);
        rd64(12'h060, x);
        if (d != rx_n || b != d * rx_payload || x != 0)
            $fatal(1, "RX counters: %0d datagrams, host has %0d, Linux drops %0d", d, rx_n, x);
        if (o < rx_missing || (clean && o != 0))
            $fatal(1, "RX overflows %0d, host misses %0d", o, rx_missing);
        if (f < l0 - rx_l1 || f > l1 - rx_l0 + 1)
            $fatal(1, "RX Linux frames %0d, %0d..%0d on the wire", f, l0 - rx_l1, l1 - rx_l0);
    endtask

    task automatic rx_wait(int n);
        for (int i = 0; i < 400000 && rx_n < n; i++) @(posedge axi_clk);
        if (rx_n < n) $fatal(1, "RX: %0d datagrams of %0d", rx_n, n);
    endtask

    task automatic rx_check_tone(int dlog);
        real x[$];
        real snr, worst, want;
        int lanes, first, block, at;
        first = rx_mask[0] ? 0 : 2;
        lanes = rx_mask == 3 ? 4 : 2;
        want  = rx_fmt == FMT_CS8 ? 38.0 : 55.0;
        worst = 0.0;
        // A CS12 stream starts anywhere in a packet
        block = rx_fmt == FMT_CS12 ? 12 * lanes : 8;
        for (at = 0; at < block; at += 8) begin
            worst = 1000.0;
            for (int l = 0; l < lanes; l++) begin
                x.delete();
                for (int k = 0; k < TONE_N; k++)
                    x.push_back(real'(decode(rx_cap, at, rx_fmt, lanes, l, 64 + k)));
                snr = tone_snr(x, 0, TONE_N, TONE_K[first+l],
                               rx_fmt == FMT_CS8 ? 1800.0 / 16.0 : 1800.0);
                if (snr < worst) worst = snr;
                if (worst < want) break;
            end
            if (worst >= want) break;
        end
        if (worst < want) $fatal(1, "RX fmt %0d mask %b x%0d: tone not found, SNR %.1f dB",
                                 rx_fmt, rx_mask, 1 << dlog, worst);
    endtask

    int rx_cases = 0;
    task automatic rx_case(fmt_t fmt, logic [1:0] mask, int dlog);
        int payload, lanes, n;
        longint dma;
        static int sizes[4] = '{480, 1440, 4800, 8928};
        payload = sizes[$urandom_range(3)];
        lanes   = mask == 3 ? 4 : 2;
        rx_setup(fmt, mask, dlog, slowest(fmt, lanes, real'(1 << dlog), payload));
        dma = dma_rx_words;
        repeat ($urandom_range(200, 2000)) @(posedge axi_clk);
        if (dma_rx_words == dma && dlog < 3) $fatal(1, "nothing at the RX DMA");
        repeat (dlog == 0 ? $urandom_range(1, 3) : 1) begin
            rx_start(payload);
            n = dlog == 0 ? $urandom_range(1, 12)
                : (TONE_N + 64 + 8) * bytes_per_rail_x2(fmt) * lanes / 2 / payload + 2;
            rx_wait(n);
            rx_snapshot_running();
            if (dlog != 0) rx_check_tone(dlog);
            repeat ($urandom_range(0, 3000)) @(posedge axi_clk);
            rx_stop(1);
            repeat ($urandom_range(0, 1000)) @(posedge axi_clk);
        end
        rx_cases++;
    endtask

    // ------------------------------------------------------------ TX sessions
    task automatic tx_start(fmt_t fmt, logic two, logic sel, int ilog, int start_level,
                            int period);
        txc = random_cfg(16'd30434);
        wr(12'h108, txc.host_mac[31:0]);
        wr(12'h10C, 32'(txc.host_mac[47:32]));
        wr(12'h110, txc.local_mac[31:0]);
        wr(12'h114, 32'(txc.local_mac[47:32]));
        wr(12'h118, txc.host_ip);
        wr(12'h11C, txc.local_ip);
        wr(12'h120, {txc.local_port, txc.host_port});
        wr(12'h124, {26'd0, sel, two, 1'b0, fmt});
        wr(12'h128, 32'(ilog));
        wr(12'h12C, 32'(start_level));
        wr(12'h130, 32'(period));
        tx_sent     = 0;
        tx_consumed = 0;
        tx_seq      = 0;
        tx_st_seq   = 0;
        tx_ends.delete();
        dq.delete();
        dcap.delete();
        played   = 0;
        dac_mode = ilog == 0 ? D_EXACT : D_TONE;
        stray_ok = 1;
        tx_live  = 1;
        wr(12'h100, 32'h3);
        poll(12'h104, 32'h5, 32'h5, "TX armed, 1G");
        // What the DAC took from the DMA before the switch is still in util_rfifo
        repeat (40 * dac_every) @(posedge l_clk);
        tx_armed_tb = 1;
        stray_ok    = 0;
    endtask

    task automatic tx_stop();
        stray_ok    = 1;
        tx_armed_tb = 0;
        wr(12'h100, 32'h2);
        poll(12'h104, 32'h3, 32'h0, "TX disarmed");
        tx_live = 0;
        while (ptx_q.size() != 0) @(posedge grx_clk);
        repeat (10000) @(posedge grx_clk);
        stray_ok = 0;
        repeat (64 * dac_every) @(posedge l_clk);
        dq.delete();
        dac_mode = D_DMA;
    endtask

    int tx_gen = 0;           // samples generated in this session

    function automatic sample_t tx_value(fmt_t fmt, int first, int lanes, int ilog);
        sample_t s;
        int bits;
        bits = fmt == FMT_CS16 ? 16 : fmt == FMT_CS12 ? 12 : 8;
        s = 0;
        for (int l = first; l < first + lanes; l++) begin
            if (ilog == 0) begin
                s[l] = 16'($urandom) & 16'((1 << bits) - 1);
                if (l == first) s[l][0] = 1;  // a zero sample would look like a hole
            end else begin
                s[l] = 16'(int'(0.9 * ((1 << (bits - 1)) - 1)
                                * $sin(2.0 * PI * TONE_K[l] * tx_gen / TONE_N)));
            end
        end
        tx_gen++;
        return s;
    endfunction

    function automatic logic is_adlns(fmt_t fmt);
        return fmt == FMT_AD8 || fmt == FMT_AD6;
    endfunction

    // One datagram of a tone, and what the DAC has to make of it
    function automatic void adlns_datagram(ref bytes_t f, input fmt_t fmt, input logic two,
                                           input logic sel, input int len);
        int nch, bits, n;
        nch  = two ? 2 : 1;
        bits = fmt == FMT_AD6 ? 6 : 8;
        n    = len / (4 * bits + 1) / (2 * nch) * 32;
        ref_clear();
        repeat (n) begin
            real a;
            a = 2.0 * PI * tx_gen / 97.3;
            for (int c = 0; c < nch; c++)
                ref_put_sample(c, int'(29000.0 * $cos(a + c)), int'(29000.0 * $sin(a + c)));
            tx_gen++;
        end
        if (ref_encode(bits, nch) != len) $fatal(1, "ADLNS datagram of %0d bytes", len);
        for (int i = 0; i < len; i++) f.push_back(8'(ref_byte(i)));
        void'(ref_decode(bits, nch));
        for (int k = 0; k < n; k++) begin
            sample_t s;
            s = 0;
            for (int l = 0; l < 2 * nch; l++)
                s[l + (sel && !two ? 2 : 0)] = 16'(ref_sample(l / 2, 2 * k + l % 2));
            dq.push_back(s);
        end
    endfunction

    // Sends n_bytes under flow control, stops early if the session is gone
    task automatic tx_send(fmt_t fmt, logic two, logic sel, int ilog, int n_bytes, logic eob,
                           int size = 0);
        bytes_t stream, data, f;
        sample_t s[8];
        int len, unit, lanes, first, shift, at;
        longint total;
        lanes = two ? 4 : 2;
        first = !two && sel ? 2 : 0;
        shift = fmt == FMT_CS16 ? 0 : fmt == FMT_CS12 ? 4 : 8;
        unit  = fmt == FMT_CS12 && two ? 48 : 24;
        total = tx_sent + n_bytes;
        tx_gen = 0;
        while (tx_sent < total) begin
            if (size != 0) len = size;
            else len = unit * ($urandom_range(2) == 0 ? $urandom_range(1, 8928 / unit)
                               : $urandom_range(1, 1440 / unit));
            if (len > total - tx_sent) len = int'(total - tx_sent);
            if (is_adlns(fmt)) adlns_datagram(stream, fmt, two, sel, len);
            while (stream.size() < len) begin
                foreach (s[i]) s[i] = tx_value(fmt, first, lanes, ilog);
                encode8(stream, fmt, first, lanes, s);
                if (ilog == 0) begin
                    foreach (s[i]) begin
                        for (int l = 0; l < 4; l++) s[i][l] = s[i][l] << shift;
                        dq.push_back(s[i]);
                    end
                end
            end
            while (ptx_q.size() > 1 || tx_ends.size() >= 1000
                   || tx_sent + len - tx_consumed > FIFO_BYTES - 2 * (len + 64))
                @(posedge grx_clk);
            data.delete();
            for (int i = 0; i < len; i++) data.push_back(stream.pop_front());
            tx_frame(f, tx_sent, eob && tx_sent + len == total, data);
            tx_sent += len;
            tx_ends.push_back(tx_sent);
            ptx_q.push_back(f);
        end
    endtask

    task automatic tx_wait_played();
        logic [31:0] status;
        for (int i = 0; i < 100000; i++) begin
            rd(12'h104, status);
            if (!status[1] && tx_consumed == tx_sent) break;
            repeat (50) @(posedge axi_clk);
        end
        if (status[1] || tx_consumed != tx_sent)
            $fatal(1, "TX: consumed %0d of %0d", tx_consumed, tx_sent);
        repeat (64 * dac_every) @(posedge l_clk);
        if (dq.size() != 0) $fatal(1, "TX: %0d samples not played", dq.size());
    endtask

    task automatic tx_check_counters(logic enable, int underflows, int gaps, int late, int drops,
                                     int bad, longint bytes, longint consumed);
        longint v;
        wr(12'h100, {29'd0, 1'b1, 1'b1, enable});
        poll(12'h104, 32'h8, 32'h8, "TX snapshot");
        rd64(12'h140, v);
        if (v != longint'(tx_seq - late - drops - bad)) $fatal(1, "TX_DATAGRAMS %0d", v);
        rd64(12'h148, v);
        if (v != bytes) $fatal(1, "TX_BYTES %0d, sent %0d", v, bytes);
        rd64(12'h150, v);
        if (v != consumed) $fatal(1, "TX_CONSUMED %0d, expected %0d", v, consumed);
        rd64(12'h158, v);
        if (v != consumed) $fatal(1, "TX_RECEIVED %0d, expected %0d", v, consumed);
        expect_reg(12'h160, 32'(underflows));
        expect_reg(12'h164, 32'(gaps));
        expect_reg(12'h168, 32'(late));
        expect_reg(12'h16C, 32'(drops));
        expect_reg(12'h170, 32'(bad));
        expect_reg(12'h174, 0);
        rd64(12'h178, v);
        if ((v != 0) != (underflows != 0)) $fatal(1, "TX_UNDERFLOW_SAMPLES %0d", v);
    endtask

    task automatic tx_check_tone(fmt_t fmt, logic two, logic sel, int ilog);
        real x[$];
        real snr, want, full;
        int n;
        n    = TONE_N << ilog;
        want = fmt == FMT_CS16 ? 65.0 : fmt == FMT_CS12 ? 58.0 : 42.0;
        full = fmt == FMT_CS16 ? 32767.0 : fmt == FMT_CS12 ? 2047.0 * 16 : 127.0 * 256;
        for (int r = 0; r < 4; r++) begin
            if (two || (r >= 2) == sel) begin
                x.delete();
                for (int i = 0; i < n; i++)
                    x.push_back(real'(int'($signed(dcap[(64<<ilog)+i][r]))));
                snr = tone_snr(x, 0, n, TONE_K[r], 0.9 * full);
                if (snr < want) $fatal(1, "TX fmt %0d two %b sel %b x%0d rail %0d: SNR %.1f dB",
                                       fmt, two, sel, 1 << ilog, r, snr);
            end else begin
                foreach (dcap[i]) if (dcap[i][r] != 0) $fatal(1, "sample on the idle channel");
            end
        end
    endtask

    int tx_cases = 0;
    task automatic tx_case(fmt_t fmt, logic two, logic sel, int ilog);
        int lanes, n, level;
        lanes = two ? 4 : 2;
        if (ilog != 0) n = 1536 * bytes_per_rail_x2(fmt) * lanes / 2;
        else n = 192 * $urandom_range(25, 375);  // whole groups of 8 samples
        // Either the DAC waits for the whole burst and then runs at full speed, or it starts
        // early and the line has to keep up
        dac_every = 4;
        level     = FIFO_BYTES;
        if ($urandom_range(1) == 0) begin
            dac_every = slowest(fmt, lanes, real'(1 << ilog), 400) + 2;
            level     = 24000;
        end
        tx_start(fmt, two, sel, ilog, level, $urandom_range(2500, 10000));
        tx_send(fmt, two, sel, ilog, n, 1);
        tx_wait_played();
        if (ilog != 0) tx_check_tone(fmt, two, sel, ilog);
        tx_check_counters(1, 0, 0, 0, 0, 0, tx_sent, tx_sent);
        tx_stop();
        tx_check_counters(0, 0, 0, 0, 0, 0, tx_sent, tx_sent);
        tx_cases++;
    endtask

    // enable falls anywhere: before the start, while the host sends, while the DAC plays
    task automatic tx_abort();
        dac_every = 24;
        tx_start(FMT_CS16, 1, 0, 0, 8000, 2000);
        fork
            tx_send(FMT_CS16, 1, 0, 0, 120000, 1);
            repeat ($urandom_range(0, 90000)) @(posedge axi_clk);
        join_any
        tx_stop();
        // The window of the dead session will never open again
        tx_consumed = tx_sent + 1000000;
        tx_ends.delete();
        wait fork;
        ptx_q.delete();
        dq.delete();
    endtask

    // ------------------------------------------------------------ scenarios
    task automatic drain_linux();
        int l, r;
        l = ltx_load;
        r = lrx_load;
        ltx_load = 0;
        lrx_load = 0;
        for (int i = 0; i < 100000 && (ltx_exp.size() != 0 || gem_exp.size() != 0
                                       || lrx_q.size() != 0 || gem_tx_en); i++) @(posedge axi_clk);
        repeat (3000) @(posedge axi_clk);
        if (ltx_exp.size() != 0 || gem_exp.size() != 0 || lrx_q.size() != 0)
            $fatal(1, "Linux frames lost: TX %0d, RX %0d", ltx_exp.size(), gem_exp.size());
        ltx_load = l;
        lrx_load = r;
    endtask

    // All formats, channels and factors in both directions at the same time, each side in its
    // own order and with its own pace, so the sessions start and stop at random moments
    task automatic matrix();
        int rx_order[36], tx_order[36];
        foreach (rx_order[i]) rx_order[i] = i;
        foreach (tx_order[i]) tx_order[i] = i;
        rx_order.shuffle();
        tx_order.shuffle();
        fork
            foreach (rx_order[i]) begin
                int c;
                c = rx_order[i];
                rx_case(fmt_t'(c % 3), 2'(c / 3 % 3 + 1), c / 9);
                // The model does not follow the sync counter behind the decimator
                if (i == 35) adc_on = 0;
            end
            foreach (tx_order[i]) begin
                int c, ch;
                c  = tx_order[i];
                ch = c / 3 % 3;
                tx_case(fmt_t'(c % 3), ch == 2, ch == 1, c / 9);
                if (i % 4 == 3) tx_abort();
            end
        join
        $display("matrix: %0d RX and %0d TX cases, %0d strays at TX stops", rx_cases, tx_cases,
                 stray_n);
    endtask

    // Both directions at the rate of the line, with Linux on top
    task automatic full_duplex(fmt_t fmt, logic two, int every, int payload, int tx_bytes);
        longint b0;
        realtime t0;
        real us;
        int ltx0, lrx0, n0;
        rx_setup(fmt, two ? 2'b11 : 2'b01, 0, every);
        dac_every = every;
        tx_start(fmt, two, 0, 0, FIFO_BYTES / 2, 25000);
        rx_start(payload);
        b0   = wire_bytes;
        t0   = $realtime;
        ltx0 = ltx_n;
        lrx0 = lrx_n;
        n0   = rx_n;
        tx_send(fmt, two, 0, 0, tx_bytes, 1, payload);
        us = ($realtime - t0) / 1us;
        $display("full duplex fmt %0d: RX %.1f MB/s, TX %.1f MB/s, wire to the host %.1f %% full,",
                 fmt, (rx_n - n0) * payload / us, tx_sent / us, (wire_bytes - b0) / us / 1.25);
        $display("    Linux frames %0d out, %0d in, RX datagrams lost %0d of %0d", ltx_n - ltx0,
                 lrx_n - lrx0, rx_missing, rx_n);
        rx_snapshot_running();
        tx_wait_played();
        rx_stop(0);
        tx_check_counters(1, 0, 0, 0, 0, 0, tx_sent, tx_sent);
        tx_stop();
        if (rx_missing > rx_n / 50) $fatal(1, "%0d of %0d datagrams lost", rx_missing, rx_n);
    endtask

    // ADLNS both ways at once. The samples on the host are decoded by the codec of the host; the
    // tones in them have to be clean, over the ends of blocks and datagrams too.
    task automatic adlns_duplex(fmt_t fmt, logic [1:0] mask, int dlog, int every, int groups);
        int payload, nch, bits, per_payload, n, first;
        real x[4][$];
        real snr, worst;
        logic two;
        two     = mask == 3;
        nch     = two ? 2 : 1;
        bits    = fmt == FMT_AD6 ? 6 : 8;
        payload = groups * (fmt == FMT_AD6 ? 600 : 264);
        per_payload = payload / (4 * bits + 1) / (2 * nch) * 32;
        rx_setup(FMT_CS16, mask, dlog, every);
        adc_tone = 1;
        gold_on  = 0;
        wr(12'h078, {26'd0, mask, 1'b0, fmt});
        dac_every = every;
        repeat (2) begin
            n = (2 * TONE_N + per_payload - 1) / per_payload + 1;
            tx_start(fmt, two, mask == 2, 0, FIFO_BYTES / 2, 2500);
            rx_start(payload);
            tx_send(fmt, two, mask == 2, 0, payload * (n + 20), 1, payload);
            tx_wait_played();
            rx_wait(n);
            rx_stop(1);
            tx_check_counters(1, 0, 0, 0, 0, 0, tx_sent, tx_sent);
            tx_stop();
            if (rx_missing != 0) $fatal(1, "ADLNS: %0d datagrams missing", rx_missing);
            for (int l = 0; l < 4; l++) x[l].delete();
            for (int d = 0; d < n; d++) begin
                ref_clear();
                for (int i = 0; i < payload; i++) ref_put_byte(32'(rx_cap[d*payload+i]));
                void'(ref_decode(bits, nch));
                for (int k = 0; k < per_payload; k++)
                    for (int l = 0; l < 2 * nch; l++)
                        x[l].push_back(real'(ref_sample(l / 2, 2 * k + l % 2)));
            end
            first = mask == 2 ? 2 : 0;
            worst = 1000.0;
            for (int l = 0; l < 2 * nch; l++) begin
                // The first samples are still those of the filter
                snr = tone_snr(x[l], 64, TONE_N, TONE_K[first+l], 1800.0);
                if (snr < worst) worst = snr;
                snr = tone_snr(x[l], x[l].size() - TONE_N, TONE_N, TONE_K[first+l], 1800.0);
                if (snr < worst) worst = snr;
            end
            if (worst < (fmt == FMT_AD6 ? 28.0 : 40.0))
                $fatal(1, "ADLNS fmt %0d mask %b: SNR %.1f dB", fmt, mask, worst);
        end
        wr(12'h078, 0);
        $display("ADLNS fmt %0d mask %b x%0d, a sample in %0d clocks, payload %0d: SNR %.1f dB",
                 fmt, mask, 1 << dlog, every, payload, worst);
    endtask

    // Stops at every phase of a payload: none may leave a loss in the counters
    task automatic rx_restarts();
        rx_setup(FMT_CS16, 2'b01, 0, slowest(FMT_CS16, 2, 1.0, 24));
        repeat (400) begin
            rx_start(24);
            rx_wait(1);
            repeat ($urandom_range(60)) @(posedge axi_clk);
            rx_stop(1);
        end
    endtask

    // More samples than the line takes, and Linux wants half of it: datagrams are lost whole,
    // Linux loses nothing
    task automatic rx_overload();
        ltx_load = 50;
        rx_setup(FMT_CS16, 2'b01, 0, 4);
        rx_start(1440);
        rx_wait(120);
        rx_snapshot_running();
        if (rx_missing == 0) $fatal(1, "no overflow");
        rx_stop(0);
        ltx_load = 5;
        $display("overload: %0d datagrams, %0d lost", rx_n, rx_missing);
    endtask

    // Every TX error counter through the registers
    task automatic tx_errors();
        bytes_t data, f;
        sample_t s;
        longint bytes;
        dac_every = 4;
        hole_ok   = 1;
        tx_start(FMT_CS16, 1, 0, 0, 8, 1000);
        bytes = 0;
        for (int i = 0; i < 7; i++) begin
            int at;
            // 0 good, 1 bad FCS, 2 never sent, 3 good after a gap, 4 late, 5 good after a gap
            // (the place of 4 stays empty), 6 good; the pauses make every one an underflow
            at = i == 4 ? 0 : i * 48;
            data.delete();
            for (int k = 0; k < 6; k++) begin
                s = {16'(i), 16'(k), 16'hBEEF, 16'h1234};
                for (int l = 0; l < 4; l++) put_le(data, 64'(s[l]), 2);
                if (i == 0 || i == 3 || i > 4) dq.push_back(s);
            end
            tx_sent = longint'(at) + 48 > tx_sent ? longint'(at) + 48 : tx_sent;
            if (i == 2) continue;
            tx_frame(f, longint'(at), 0, data);
            if (i == 1) f[60] = ~f[60];
            else if (i != 4) bytes += 48;
            ptx_q.push_back(f);
            repeat (3000) @(posedge axi_clk);
        end
        if (dq.size() != 0) $fatal(1, "TX errors: %0d samples left", dq.size());
        tx_check_counters(1, 4, 2, 1, 0, 1, bytes, 48 * 7);
        if (st_underflows != 4) $fatal(1, "underflows in the status: %0d", st_underflows);
        tx_stop();

        // Nobody plays, the host ignores the window
        tx_start(FMT_CS16, 1, 0, 0, FIFO_BYTES, 2000);
        dac_every = 1 << 20;
        data.delete();
        repeat (8952) data.push_back(8'h55);
        for (int i = 0; i < 31; i++) begin
            tx_sent = 8952 * longint'(i + 1);
            tx_frame(f, 8952 * longint'(i), 0, data);
            ptx_q.push_back(f);
        end
        while (ptx_q.size() != 0) @(posedge grx_clk);
        repeat (12000) @(posedge grx_clk);
        wr(12'h100, 32'h7);
        poll(12'h104, 32'h8, 32'h8, "TX snapshot");
        expect_reg(12'h158, 8952 * 29);
        expect_reg(12'h16C, 2);
        expect_reg(12'h174, 8952 * 29);
        dac_every = 4;
        dac_cnt   = 0;
        tx_stop();
        hole_ok = 0;
    endtask

    // The PHY stops its receive clock without a link: RX and the DAC must not care
    task automatic no_rx_clock();
        logic [31:0] status;
        rx_setup(FMT_CS16, 2'b11, 0, 20);
        while (phy_rx_dv || gem_rx_dv) @(posedge grx_clk);
        grx_on = 0;
        rx_start(1440);
        rx_wait(5);
        wr(12'h100, 32'h3);
        repeat (2000) @(posedge axi_clk);
        rd(12'h104, status);
        if (status[0]) $fatal(1, "TX armed without gmii_rx_clk");
        wr(12'h100, 32'h0);
        poll(12'h104, 32'h1, 32'h0, "TX disarmed without gmii_rx_clk");
        rx_stop(1);
        grx_on = 1;
        repeat (200) @(posedge axi_clk);
    endtask

    // At 100M nothing of the streams may reach the wire
    task automatic slow_link();
        int n, s;
        rx_setup(FMT_CS16, 2'b11, 0, 20);
        dac_every = 4;
        tx_start(FMT_CS16, 1, 0, 0, 0, 500);
        rx_start(1440);
        rx_wait(3);
        speed_mode = 2'b01;
        repeat (3000) @(posedge axi_clk);
        n = rx_n;
        s = tx_st_seq;
        repeat (5000) @(posedge axi_clk);
        if (rx_n != n || tx_st_seq != s) $fatal(1, "stream frames on a 100M link");
        poll(12'h00C, 32'h7, 32'h1, "RX armed, not streaming");
        speed_mode = SPEED_1G;
        rx_wait(n + 3);
        rx_stop(0);
        tx_stop();
    endtask

    initial begin
        repeat (20) @(posedge axi_clk);
        axi_rst = 0;
        @(posedge l_clk) #1ns l_rst = 0;
        @(posedge smp_clk) #1ns smp_rst = 0;
        @(posedge gtx_clk) #1ns gtx_rst = 0;
        repeat (100) @(posedge axi_clk);

        expect_reg(12'h000, 32'h4C50_5149);
        expect_reg(12'h004, 32'h0001_0002);
        expect_reg(12'h06C, 4096);
        expect_reg(12'h070, 32'h0000_031F);
        expect_reg(12'h134, FIFO_BYTES);

        matrix();
        drain_linux();
        rx_restarts();
        tx_errors();
        rx_overload();
        full_duplex(FMT_CS16, 1, 17, 8952, 600 * 8952);
        // Long enough for a sync packet of CS12
        full_duplex(FMT_CS12, 0, 7, 8928, 90 * 8928);
        if (sync_words == 0) $fatal(1, "no CS12 sync packet");
        // Full sample rate, in ADLNS6 for one channel only: the line takes no more
        adlns_duplex(FMT_AD6, 1, 0, 4, 14);
        adlns_duplex(FMT_AD6, 2, 0, 5, 2);
        adlns_duplex(FMT_AD6, 3, 0, 9, 2);
        adlns_duplex(FMT_AD8, 1, 0, 6, 5);
        adlns_duplex(FMT_AD8, 2, 1, 4, 1);
        adlns_duplex(FMT_AD8, 3, 0, 11, 33);
        // The ordinary formats work as before
        rx_case(FMT_CS12, 3, 0);
        tx_case(FMT_CS12, 1, 0, 0);
        slow_link();
        no_rx_clock();
        drain_linux();
        if (dma_dac_total < 1000 || dma_rx_words < 1000 || decoy_n == 0)
            $fatal(1, "DMA samples: %0d TX, %0d RX", dma_dac_total, dma_rx_words);
        $display("Linux frames %0d out, %0d in (%0d decoys); RX datagrams %0d, status frames %0d",
                 ltx_n, lrx_n, decoy_n, rx_total, st_n);
        $display("PASS tb_pluto_direct");
        $finish;
    end

    initial begin
        #200ms;
        $fatal(1, "timeout");
    end
endmodule
