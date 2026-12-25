// SPDX-License-Identifier: BSD-2-Clause
#include "receiver.hpp"

#include <iqnet.h>
#include <utils/flog.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <memory>
#include <stdexcept>

namespace pluto_direct
{

using Clock = std::chrono::steady_clock;

// How long a read may wait: stop() waits for it when no data arrive
static const int32_t READ_TIMEOUT_MS = 20;
static const uint32_t DEFAULT_RX_PORT = 30432;  // of iqnet_config
static const std::chrono::milliseconds STATUS_INTERVAL(250);
static const std::chrono::milliseconds SILENCE(1500);

struct Closer
{
    void operator()(iqnet_device *const device) const
    {
        iqnet_close(device);
    }
};

static std::string error_text(const int error)
{
    const char *const text = iqnet_last_error();
    return *text != 0 ? text : iqnet_strerror(error);
}

static void check(const int result)
{
    if (result < 0)
        throw std::runtime_error(error_text(result));
}

// Set what differs. A setting that failed becomes "unknown" in have and so is tried again
// together with the next change. Returns the text of the first error.
static std::string adjust(iqnet_device *const device, const int channel, const RadioSettings &want,
                          RadioSettings &have)
{
    std::string error;
    const auto done = [&error](const int result) {
        if (result < 0 && error.empty())
            error = error_text(result);
        return result >= 0;
    };
    if (want.frequency != have.frequency && !std::isnan(want.frequency))
    {
        double min = 0.0;
        double max = 0.0;
        have.frequency = UNKNOWN;
        if (!done(iqnet_get_range(device, IQNET_RX, IQNET_RANGE_FREQUENCY, &min, &max)))
            return error;
        if (want.frequency < min || want.frequency > max)
            error = "The radio tunes from " + std::to_string(int(min / 1e6)) + " to " +
                    std::to_string(int(max / 1e6)) + " MHz";
        else if (done(iqnet_set_frequency(device, IQNET_RX, want.frequency)))
            have.frequency = want.frequency;
    }
    if (want.bandwidth != have.bandwidth && !std::isnan(want.bandwidth))
        have.bandwidth =
            done(iqnet_set_bandwidth(device, IQNET_RX, want.bandwidth)) ? want.bandwidth : UNKNOWN;
    if (want.agc != have.agc && want.agc >= 0)
    {
        have.agc = done(iqnet_set_agc(device, channel, want.agc)) ? want.agc : -1;
        have.gain = UNKNOWN;  // the gain control has changed it
    }
    if (have.agc == IQNET_AGC_OFF && want.gain != have.gain && !std::isnan(want.gain))
        have.gain =
            done(iqnet_set_gain(device, IQNET_RX, channel, want.gain)) ? want.gain : UNKNOWN;
    return error;
}

static const char *wire_name(const uint32_t wire)
{
    switch (wire)
    {
        case IQNET_WIRE_CS16:
            return "CS16";
        case IQNET_WIRE_CS12:
            return "CS12";
        case IQNET_WIRE_AD8:
            return "AD8-B32";
        case IQNET_WIRE_AD6:
            return "AD6-B32";
        default:
            return "CS8";
    }
}

static uint64_t lost_samples(const iqnet_rx_stats &stats)
{
    // bytes of 16 samples
    const uint64_t bytes = stats.wire == IQNET_WIRE_CS16   ? 64
                           : stats.wire == IQNET_WIRE_CS12 ? 48
                           : stats.wire == IQNET_WIRE_AD8  ? 33
                           : stats.wire == IQNET_WIRE_AD6  ? 25
                                                           : 32;
    return stats.lost_bytes * 16 / bytes;
}

// ------------------------------------------------------------------ called by SDR++

void Receiver::start(const StreamSettings &settings, SampleStream &stream)
{
    std::lock_guard<std::mutex> lock(mutex);
    if (quit || wanted != 0)
        return;
    if (!stream_thread.joinable())
        stream_thread = std::thread(&Receiver::stream_main, this);
    if (!control_thread.joinable())
        control_thread = std::thread(&Receiver::control_main, this);
    wanted_settings = settings;
    sample_stream = &stream;
    wanted = ++last_id;
    state = "Connecting to " + settings.host + " ...";
    radio_error.clear();
    stream_wake.notify_one();
}

void Receiver::stop()
{
    std::unique_lock<std::mutex> lock(mutex);
    wanted = 0;
    state.clear();
    radio_error.clear();
    if (writing)
    {
        sample_stream->stopWriter();
        released.wait(lock, [this] { return !writing; });
        sample_stream->clearWriteStop();
    }
}

void Receiver::tune(const RadioSettings &settings)
{
    std::lock_guard<std::mutex> lock(mutex);
    wanted_radio = settings;
    radio_changed = true;
    control_wake.notify_one();
}

std::string Receiver::status() const
{
    std::lock_guard<std::mutex> lock(mutex);
    return radio_error.empty() ? state : state + "\n" + radio_error;
}

void Receiver::shut_down()
{
    stop();
    {
        std::lock_guard<std::mutex> lock(mutex);
        quit = true;
    }
    stream_wake.notify_one();
    if (stream_thread.joinable())
        stream_thread.join();
    control_wake.notify_one();
    if (control_thread.joinable())
        control_thread.join();
}

// ------------------------------------------------------------------ stream thread

bool Receiver::is_wanted(const uint64_t id) const
{
    std::lock_guard<std::mutex> lock(mutex);
    return wanted == id;
}

void Receiver::set_status(const uint64_t id, const std::string &text)
{
    std::lock_guard<std::mutex> lock(mutex);
    if (wanted == id)
        state = text;
}

void Receiver::stream_main()
{
    uint64_t served = 0;
    std::unique_lock<std::mutex> lock(mutex);
    while (true)
    {
        stream_wake.wait(lock, [&] { return quit || (wanted != 0 && wanted != served); });
        if (quit)
            return;
        served = wanted;
        const StreamSettings settings = wanted_settings;
        lock.unlock();
        try
        {
            receive(served, settings);
        }
        catch (const std::exception &e)
        {
            // nobody is interested in why a start that was given up did not work
            if (is_wanted(served))
                flog::error("pluto-direct: {0}", e.what());
            set_status(served, e.what());
        }
        lock.lock();
    }
}

void Receiver::receive(const uint64_t id, const StreamSettings &settings)
{
    iqnet_config config = {};
    config.struct_size = sizeof(config);
    config.host = settings.host.c_str();
    config.ctrl_port = settings.ctrl_port;
    config.rx_port = settings.rx_port;
    config.payload = settings.payload;
    iqnet_device *opened = nullptr;
    check(iqnet_open(&config, &opened));
    const std::unique_ptr<iqnet_device, Closer> owner(opened);
    if (!is_wanted(id))
        return;

    if (settings.decimation == 0)
    {
        check(iqnet_set_rate_auto(opened, IQNET_RX, settings.rate));
    }
    else
    {
        check(iqnet_set_factor(opened, IQNET_RX, settings.decimation));
        check(iqnet_set_rate(opened, IQNET_RX, settings.rate));
    }

    RadioSettings want;
    {
        std::lock_guard<std::mutex> lock(mutex);
        want = wanted_radio;
    }
    RadioSettings have;
    adjust(opened, settings.channel, want, have);  // what fails is tried and reported again below

    if (!is_wanted(id))
        return;
    iqnet_stream_config stream = {};
    stream.struct_size = sizeof(stream);
    stream.format = IQNET_FORMAT_CF32;
    stream.wire = settings.wire;
    stream.channels = settings.channel == 0 ? IQNET_CHANNEL_A : IQNET_CHANNEL_B;
    check(iqnet_rx_start(opened, &stream));

    adopt(id, opened, settings.channel, have);
    std::string error;
    try
    {
        read_samples(id, settings, opened);
    }
    catch (const std::exception &e)
    {
        error = e.what();
    }
    abandon();
    if (!error.empty())
        throw std::runtime_error(error);
}

// The control thread takes over the radio
void Receiver::adopt(const uint64_t id, iqnet_device *const new_device, const int new_channel,
                     const RadioSettings &applied)
{
    std::lock_guard<std::mutex> lock(mutex);
    device = new_device;
    device_id = id;
    channel = new_channel;
    applied_radio = applied;
    radio_changed = true;
    control_wake.notify_one();
}

// After it the device may be closed
void Receiver::abandon()
{
    std::unique_lock<std::mutex> lock(mutex);
    device = nullptr;
    released.wait(lock, [this] { return !adjusting; });
}

// The right to write into the stream of SDR++; stop() waits until it is given back
struct Receiver::StreamUse
{
    Receiver &receiver;
    SampleStream *stream = nullptr;

    StreamUse(Receiver &owner, const uint64_t id) : receiver(owner)
    {
        std::lock_guard<std::mutex> lock(receiver.mutex);
        if (receiver.wanted != id)
            return;
        stream = receiver.sample_stream;
        receiver.writing = true;
    }
    ~StreamUse()
    {
        std::lock_guard<std::mutex> lock(receiver.mutex);
        receiver.writing = false;
        receiver.released.notify_all();
    }
    StreamUse(const StreamUse &) = delete;
    StreamUse &operator=(const StreamUse &) = delete;
};

void Receiver::read_samples(const uint64_t id, const StreamSettings &settings,
                            iqnet_device *const opened)
{
    double rate = 0.0;
    uint32_t factor = 1;
    check(iqnet_get_rate(opened, IQNET_RX, &rate));
    check(iqnet_get_factor(opened, IQNET_RX, &factor));
    iqnet_rx_stats stats = {};
    stats.struct_size = sizeof(stats);
    check(iqnet_rx_get_stats(opened, &stats));
    const std::string format = wire_name(stats.wire);
    flog::info("pluto-direct: {0} S/s from {1}, {2}, decimation {3}", rate, settings.host, format,
               int(factor));
    if (std::fabs(rate - settings.rate) > 1.0)
        flog::warn("pluto-direct: the sample rate is {0} instead of {1}", rate, settings.rate);

    const uint32_t rx_port = settings.rx_port != 0 ? settings.rx_port : DEFAULT_RX_PORT;

    // 5 ms, in whole transfers of the library
    const uint32_t unit = uint32_t(std::max(iqnet_get_block(opened, IQNET_RX), 1));
    const uint32_t wish = std::max(uint32_t(rate / 200.0), 1024u);
    const uint32_t block = std::min((wish + unit - 1) / unit * unit, uint32_t(STREAM_BUFFER_SIZE));

    const StreamUse use(*this, id);
    if (use.stream == nullptr)
        return;
    int result = 0;
    auto last_data = Clock::now();
    auto next_status = last_data;
    while (is_wanted(id))
    {
        void *const buffer = use.stream->writeBuf;  // another one after every swap
        result = iqnet_rx_read(opened, &buffer, block, block, READ_TIMEOUT_MS);
        const auto now = Clock::now();
        if (result > 0)
        {
            last_data = now;
            if (!use.stream->swap(result))
                break;
        }
        else if (result != IQNET_ERR_OVERFLOW && result != IQNET_ERR_TIMEOUT)
        {
            check(result);
        }
        if (now >= next_status && iqnet_rx_get_stats(opened, &stats) >= 0)
        {
            next_status = now + STATUS_INTERVAL;
            const uint64_t lost = lost_samples(stats);
            if (now - last_data < SILENCE)
                set_status(id, "Receiving " + format + ", lost samples: " + std::to_string(lost));
            else
                set_status(id, "Connected, but no data arrive. Does a firewall block UDP port " +
                                   std::to_string(rx_port) + "?");
        }
    }
    if (iqnet_rx_get_stats(opened, &stats) >= 0)
        flog::info("pluto-direct: stopped, lost samples: {0} in {1} gaps", lost_samples(stats),
                   stats.gaps);
}

// ------------------------------------------------------------------ control thread

void Receiver::control_main()
{
    std::unique_lock<std::mutex> lock(mutex);
    while (true)
    {
        control_wake.wait(lock, [this] { return quit || (device != nullptr && radio_changed); });
        if (quit)
            return;
        radio_changed = false;
        adjusting = true;
        iqnet_device *const used = device;
        const int used_channel = channel;
        const RadioSettings want = wanted_radio;
        RadioSettings have = applied_radio;
        lock.unlock();

        const std::string error = adjust(used, used_channel, want, have);
        if (!error.empty())
            flog::warn("pluto-direct: {0}", error);

        lock.lock();
        adjusting = false;
        applied_radio = have;
        if (wanted == device_id)
            radio_error = error;
        released.notify_all();
    }
}

}  // namespace pluto_direct
