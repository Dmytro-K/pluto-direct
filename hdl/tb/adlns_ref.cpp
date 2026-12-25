// SPDX-License-Identifier: BSD-2-Clause
// The codec of the host as the reference for tb_adlns, through DPI.
#include "../../SoapyPlutoPAPR/iqnet/adlns.cpp"

static std::vector<int16_t> samples[2];
static std::vector<uint8_t> bytes;

extern "C"
{
    void ref_clear()
    {
        samples[0].clear();
        samples[1].clear();
        bytes.clear();
    }

    void ref_put_sample(int ch, int i, int q)
    {
        samples[ch].push_back(int16_t(i));
        samples[ch].push_back(int16_t(q));
    }

    void ref_put_byte(int value)
    {
        bytes.push_back(uint8_t(value));
    }

    int ref_sample(int ch, int k)
    {
        return samples[ch][size_t(k)];
    }

    int ref_byte(int k)
    {
        return bytes[size_t(k)];
    }

    // one datagram: samples to bytes, returns the number of bytes
    int ref_encode(int bits, int nch)
    {
        const size_t n = samples[0].size() / 2;
        const int16_t *const iq[2] = {samples[0].data(), samples[1].data()};
        bytes.resize(n / iqnet::ADLNS_SAMPLES * 2 * size_t(nch) *
                     iqnet::adlns_block_bytes(unsigned(bits)));
        iqnet::adlns_encode(unsigned(bits), iq, size_t(nch), bytes.data(), n);
        return int(bytes.size());
    }

    // one datagram: bytes to samples, returns the number of samples
    int ref_decode(int bits, int nch)
    {
        const size_t n = bytes.size() / (2 * size_t(nch)) /
                         iqnet::adlns_block_bytes(unsigned(bits)) * iqnet::ADLNS_SAMPLES;
        samples[0].assign(2 * n, 0);
        samples[1].assign(2 * n, 0);
        int16_t *const iq[2] = {samples[0].data(), samples[1].data()};
        iqnet::adlns_decode(unsigned(bits), bytes.data(), size_t(nch), iq, n);
        return int(n);
    }
}
