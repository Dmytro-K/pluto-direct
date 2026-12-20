// SPDX-License-Identifier: BSD-2-Clause
// RX of the board into a stream of SDR++. No call blocks for longer than one read of the stream
// (some 20 ms): connecting, closing and every setting of the radio happen on two own threads.
#pragma once

#include <dsp/stream.h>
#include <dsp/types.h>

#include <condition_variable>
#include <cstdint>
#include <limits>
#include <mutex>
#include <string>
#include <thread>

struct iqnet_device;

namespace pluto_direct
{

using SampleStream = dsp::stream<dsp::complex_t>;

// What stays the same while the stream runs
struct StreamSettings
{
    std::string host;
    uint32_t ctrl_port = 0;  // 0 = default of the library, here and below
    uint32_t rx_port = 0;
    uint32_t payload = 0;
    double rate = 0.0;
    uint32_t decimation = 0;  // 0 = automatic
    uint32_t wire = 0;        // IQNET_WIRE_*
    int channel = 0;          // 0 = A, 1 = B
};

// Not equal to anything, so it always has to be set
constexpr double UNKNOWN = std::numeric_limits<double>::quiet_NaN();

// What may be changed at any time. UNKNOWN and -1 are equal to nothing that can be set.
struct RadioSettings
{
    double frequency = UNKNOWN;
    double bandwidth = UNKNOWN;  // 0 = automatic
    int agc = -1;                // IQNET_AGC_*
    double gain = UNKNOWN;       // dB, used with IQNET_AGC_OFF
};

class Receiver
{
public:
    Receiver() = default;
    Receiver(const Receiver &) = delete;
    Receiver &operator=(const Receiver &) = delete;

    /// Connect and stream until stop(). The state is in status().
    void start(const StreamSettings &settings, SampleStream &stream);

    /// After the return the stream is not touched any more. The connection is closed in the
    /// background; a start() that follows waits for it there.
    void stop();

    /// Of several calls in a row only the last one has to reach the radio.
    void tune(const RadioSettings &settings);

    /// For the user. Empty when stopped.
    std::string status() const;

    /// Stop and wait for the threads, which takes seconds if the board does not answer. After it
    /// start() does nothing.
    void shut_down();

private:
    struct StreamUse;

    void stream_main();
    void control_main();
    void receive(uint64_t id, const StreamSettings &settings);
    void read_samples(uint64_t id, const StreamSettings &settings, iqnet_device *device);
    bool is_wanted(uint64_t id) const;
    void set_status(uint64_t id, const std::string &text);
    void adopt(uint64_t id, iqnet_device *new_device, int new_channel,
               const RadioSettings &applied);
    void abandon();

    mutable std::mutex mutex;  // everything below; never held during a call of the library
    std::condition_variable stream_wake;
    std::condition_variable control_wake;
    std::condition_variable released;  // sample_stream or device is not in use any more
    std::thread stream_thread;
    std::thread control_thread;
    bool quit = false;

    uint64_t wanted = 0;  // the start() to be served, 0 = stopped
    uint64_t last_id = 0;
    StreamSettings wanted_settings;
    SampleStream *sample_stream = nullptr;
    bool writing = false;  // the stream thread uses sample_stream

    RadioSettings wanted_radio;
    RadioSettings applied_radio;
    bool radio_changed = false;
    bool adjusting = false;          // the control thread uses device
    iqnet_device *device = nullptr;  // not null while the control thread may use it
    uint64_t device_id = 0;          // the start() that has opened it
    int channel = 0;

    std::string state;
    std::string radio_error;
};

}  // namespace pluto_direct
