// SPDX-License-Identifier: BSD-2-Clause
// The codec of the host as the reference of the testbenches, see adlns_ref.cpp
package adlns_ref_pkg;
    import "DPI-C" function void ref_clear();
    import "DPI-C" function void ref_put_sample(input int ch, input int i, input int q);
    import "DPI-C" function void ref_put_byte(input int value);
    import "DPI-C" function int ref_sample(input int ch, input int k);
    import "DPI-C" function int ref_byte(input int k);
    import "DPI-C" function int ref_encode(input int bits, input int nch);
    import "DPI-C" function int ref_decode(input int bits, input int nch);
endpackage
