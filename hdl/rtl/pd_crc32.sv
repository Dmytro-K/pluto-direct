// SPDX-License-Identifier: BSD-2-Clause
// One byte step of the Ethernet CRC-32 (reflected, polynomial 0x04C11DB7), combinational.
// Start from 32'hFFFF_FFFF; the FCS on the wire is ~crc, least significant byte first. After a
// frame with a good FCS has gone through, FCS included, crc is 32'hDEBB_20E3.
module pd_crc32 (
    input  logic [31:0] crc_in,
    input  logic [7:0]  data,
    output logic [31:0] crc_out
);
    always_comb begin
        crc_out = crc_in ^ {24'd0, data};
        for (int i = 0; i < 8; i++) begin
            crc_out = {1'b0, crc_out[31:1]} ^ (crc_out[0] ? 32'hEDB8_8320 : 32'd0);
        end
    end
endmodule
