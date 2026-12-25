// SPDX-License-Identifier: BSD-2-Clause
// Source module of SDR++ for pluto-direct: menu, settings and the entry points. The stream and
// the radio are in receiver.cpp, the network protocol is in the iqnet library.
//
// The binary contains parts of the SDR++ headers and works only together with SDR++, so the
// GPL-3.0 applies to it.
#include <algorithm>  // the headers of SDR++ use it without including it

#include <config.h>
#include <core.h>
#include <gui/smgui.h>
#include <module.h>
#include <signal_path/source.h>
#include <utils/flog.h>
#include <utils/optionlist.h>

#include <iqnet.h>

#include <cstdio>
#include <cstring>
#include <string>

#include "receiver.hpp"

// The only thing needed from signal_path.h, which needs FFTW and the waterfall
namespace sigpath
{
SDRPP_EXPORT SourceManager sourceManager;
}

SDRPP_MOD_INFO{
    /* name */ "pluto_direct_source",
    /* description */ "pluto-direct source module for SDR++",
    /* author */ "pluto-direct",
    /* version */ 1,
    0,
    0,
    /* instances */ 1,
};

namespace
{

using pluto_direct::RadioSettings;
using pluto_direct::Receiver;
using pluto_direct::SampleStream;
using pluto_direct::StreamSettings;

const char SOURCE_NAME[] = "pluto-direct";
const double DEFAULT_FREQUENCY = 100e6;
const int DEFAULT_RATE = 4000000;
const float MAX_GAIN = 71.0F;
// I/Q bytes per datagram: the default for an MTU of 1500, and the most for one of 9000
const uint32_t STD_PAYLOAD = 1440;
const uint32_t JUMBO_PAYLOAD = 8952;
const size_t STATUS_COLUMNS = 38;  // what fits into the menu at its usual width

ConfigManager config;

// Lives as long as the module and not as the instance, so deleting the instance need not wait for
// a connection that is still being opened. Never freed: on Windows its threads may have been
// killed when the static objects are destroyed.
Receiver &receiver()
{
    static Receiver *const r = new Receiver;
    return *r;
}

template <typename T> T load(const char *const key, const T &fallback)
{
    try
    {
        return config.conf.value(key, fallback);
    }
    catch (const json::exception &)
    {
        return fallback;  // edited by hand
    }
}

template <typename T> void save(const char *const key, const T &value)
{
    config.acquire();
    config.conf[key] = value;
    config.release(true);
}

// The index of a key, or of the fallback if the key is not in the list
template <class K, class T> int find(const OptionList<K, T> &list, const K &key, const K &fallback)
{
    return list.keyId(list.keyExists(key) ? key : fallback);
}

// Without blanks from copy and paste, and without bytes the JSON library refuses to save
std::string clean_address(const char *const typed)
{
    std::string out;
    for (const char *c = typed; *c != 0; c++)
    {
        if (*c > ' ' && *c < 0x7f)
            out += *c;
    }
    return out;
}

// SDR++ does not wrap text
std::string wrap(const std::string &text)
{
    std::string out;
    size_t column = 0;
    size_t pos = 0;
    while (pos < text.size())
    {
        const size_t end = std::min(text.find_first_of(" \n", pos), text.size());
        const size_t length = end - pos;
        if (column > 0 && column + 1 + length > STATUS_COLUMNS)
        {
            out += '\n';
            column = 0;
        }
        if (column > 0)
        {
            out += ' ';
            column++;
        }
        out.append(text, pos, length);
        column += length;
        if (end < text.size() && text[end] == '\n')
        {
            out += '\n';
            column = 0;
        }
        pos = end + 1;
    }
    return out;
}

void label(const char *const text)
{
    SmGui::LeftLabel(text);
    SmGui::FillWidth();
}

class PlutoDirectSource : public ModuleManager::Instance
{
public:
    PlutoDirectSource()
    {
        define_options();
        load_settings();

        handler.ctx = this;
        handler.stream = &stream;
        handler.selectHandler = [](void *ctx) { core::setInputSampleRate(self(ctx).rate()); };
        handler.deselectHandler = [](void *ctx) { self(ctx).stop(); };
        handler.menuHandler = [](void *ctx) { self(ctx).menu(); };
        handler.startHandler = [](void *ctx) { self(ctx).start(); };
        handler.stopHandler = [](void *ctx) { self(ctx).stop(); };
        handler.tuneHandler = [](double hz, void *ctx) { self(ctx).tune(hz); };
        sigpath::sourceManager.registerSource(SOURCE_NAME, &handler);  // may select it at once
    }
    ~PlutoDirectSource() override
    {
        stop();
        sigpath::sourceManager.unregisterSource(SOURCE_NAME);
    }
    void postInit() override
    {
    }
    void enable() override
    {
        enabled = true;
    }
    void disable() override
    {
        enabled = false;
    }
    bool isEnabled() override
    {
        return enabled;
    }

private:
    static PlutoDirectSource &self(void *const ctx)
    {
        return *static_cast<PlutoDirectSource *>(ctx);
    }
    double rate() const
    {
        return rates.value(rate_id);
    }

    void define_options()
    {
        for (const int khz :
             {250,   500,   1000,  2000,  2400,  4000,  5000,  8000,  10000, 15000,
              20000, 25000, 29000, 30000, 35000, 39000, 50000, 56000, 58000, 61440})
            rates.define(khz * 1000, megahertz(khz), khz * 1e3);
        wires.define("auto", "Auto", IQNET_WIRE_AUTO);
        wires.define("cs16", "CS16 (12 bit)", IQNET_WIRE_CS16);
        wires.define("cs12", "CS12 (12 bit)", IQNET_WIRE_CS12);
        wires.define("cs8", "CS8 (8 bit)", IQNET_WIRE_CS8);
        wires.define("ad8-b32", "AD8-B32 (compressed)", IQNET_WIRE_AD8);
        wires.define("ad6-b32", "AD6-B32 (compressed)", IQNET_WIRE_AD6);
        decimations.define(0, "Auto", 0);
        for (const uint32_t factor : {1U, 2U, 4U, 8U})
            decimations.define(int(factor), std::to_string(factor), factor);
        channels.define("A", "A (RX1)", 0);
        channels.define("B", "B (RX2)", 1);
        bandwidths.define(0, "Auto", 0.0);
        for (const int khz :
             {200, 500, 1000, 2000, 3000, 5000, 8000, 10000, 15000, 20000, 28000, 40000, 56000})
            bandwidths.define(khz * 1000, megahertz(khz), khz * 1e3);
        gain_modes.define("manual", "Manual", IQNET_AGC_OFF);
        gain_modes.define("slow", "AGC slow", IQNET_AGC_SLOW);
        gain_modes.define("fast", "AGC fast", IQNET_AGC_FAST);
        gain_modes.define("hybrid", "AGC hybrid", IQNET_AGC_HYBRID);
    }
    static std::string megahertz(const int khz)
    {
        char text[32];
        snprintf(text, sizeof(text), "%g MHz", khz / 1e3);
        return text;
    }

    void load_settings()
    {
        config.acquire();
        snprintf(address, sizeof(address), "%s", load("host", std::string()).c_str());
        rate_id = find(rates, load("samplerate", DEFAULT_RATE), DEFAULT_RATE);
        wire_id = find(wires, load("format", std::string()), std::string("auto"));
        decimation_id = find(decimations, load("decimation", 0), 0);
        channel_id = find(channels, load("channel", std::string()), std::string("A"));
        bandwidth_id = find(bandwidths, load("bandwidth", 0), 0);
        gain_mode_id = find(gain_modes, load("gainMode", std::string()), std::string("slow"));
        gain = std::clamp(load("gain", 40.0F), 0.0F, MAX_GAIN);
        // not in the menu
        ctrl_port = uint32_t(std::clamp(load("controlPort", 0), 0, 65535));
        rx_port = uint32_t(std::clamp(load("rxPort", 0), 0, 65535));
        payload = uint32_t(std::clamp(load("payload", 0), 0, int(JUMBO_PAYLOAD)));
        config.release();
    }

    void start()
    {
        if (running)
            return;
        running = true;
        StreamSettings settings;
        settings.host = clean_address(address);
        settings.ctrl_port = ctrl_port;
        settings.rx_port = rx_port;
        settings.payload = payload;
        settings.rate = rate();
        settings.decimation = decimations.value(decimation_id);
        settings.wire = wires.value(wire_id);
        settings.channel = channels.value(channel_id);
        hint =
            settings.host.empty() ? "Enter the address of the board, then press Play again" : "";
        if (!hint.empty())
            return;
        tune_receiver();
        receiver().start(settings, stream);
    }
    void stop()
    {
        receiver().stop();
        running = false;
        hint.clear();
    }
    void tune(const double hz)
    {
        frequency = hz;
        tune_receiver();
    }
    void tune_receiver()
    {
        RadioSettings radio;
        radio.frequency = frequency;
        radio.bandwidth = bandwidths.value(bandwidth_id);
        radio.agc = gain_modes.value(gain_mode_id);
        radio.gain = double(gain);
        receiver().tune(radio);
    }

    // SmGui and not ImGui: it also works through the server of SDR++
    void menu()
    {
        if (running)
            SmGui::BeginDisabled();
        label("Address");
        // the server copies up to buf_size characters and a zero
        if (SmGui::InputText("##pluto_direct_host", address, sizeof(address) - 1))
            save("host", clean_address(address));
        label("Samplerate");
        if (SmGui::Combo("##pluto_direct_rate", &rate_id, rates.txt))
        {
            core::setInputSampleRate(rate());
            save("samplerate", rates.key(rate_id));
        }
        label("Network Format");
        if (SmGui::Combo("##pluto_direct_format", &wire_id, wires.txt))
            save("format", wires.key(wire_id));
        label("Decimation");
        if (SmGui::Combo("##pluto_direct_decimation", &decimation_id, decimations.txt))
            save("decimation", decimations.key(decimation_id));
        label("Channel");
        if (SmGui::Combo("##pluto_direct_channel", &channel_id, channels.txt))
            save("channel", channels.key(channel_id));
        // needs an MTU of 9000 here and on every switch; any payload above 1440 counts as on
        bool jumbo = payload > STD_PAYLOAD;
        if (SmGui::Checkbox("Jumbo frames##pluto_direct_jumbo", &jumbo))
        {
            payload = jumbo ? JUMBO_PAYLOAD : 0;
            save("payload", int(payload));
        }
        if (running)
            SmGui::EndDisabled();

        label("Bandwidth");
        if (SmGui::Combo("##pluto_direct_bandwidth", &bandwidth_id, bandwidths.txt))
        {
            save("bandwidth", bandwidths.key(bandwidth_id));
            tune_receiver();
        }
        label("Gain Mode");
        SmGui::ForceSync();  // it enables the next widget
        if (SmGui::Combo("##pluto_direct_gain_mode", &gain_mode_id, gain_modes.txt))
        {
            save("gainMode", gain_modes.key(gain_mode_id));
            tune_receiver();
        }
        const bool manual = gain_modes.value(gain_mode_id) == IQNET_AGC_OFF;
        if (!manual)
            SmGui::BeginDisabled();
        label("Gain");
        if (SmGui::SliderFloatWithSteps("##pluto_direct_gain", &gain, 0.0F, MAX_GAIN, 1.0F,
                                        SmGui::FMT_STR_FLOAT_DB_NO_DECIMAL))
        {
            save("gain", gain);
            tune_receiver();
        }
        if (!manual)
            SmGui::EndDisabled();

        // SDR++ has no way to learn that a start has failed, so this line has to say it
        const std::string status = wrap(hint.empty() ? receiver().status() : hint);
        if (!status.empty())
            SmGui::Text(status.c_str());
    }

    // everything here belongs to the thread that calls the handlers
    bool enabled = true;
    bool running = false;  // as SDR++ sees it, also if the connection has failed
    std::string hint;
    SampleStream stream;
    SourceManager::SourceHandler handler{};

    char address[256] = "";
    uint32_t ctrl_port = 0;
    uint32_t rx_port = 0;
    uint32_t payload = 0;
    int rate_id = 0;
    int wire_id = 0;
    int decimation_id = 0;
    int channel_id = 0;
    int bandwidth_id = 0;
    int gain_mode_id = 0;
    float gain = 0.0F;
    double frequency = DEFAULT_FREQUENCY;

    OptionList<int, double> rates;
    OptionList<std::string, uint32_t> wires;
    OptionList<int, uint32_t> decimations;
    OptionList<std::string, int> channels;
    OptionList<int, double> bandwidths;
    OptionList<std::string, int> gain_modes;
};

void IQNET_CALL log_line(const int level, const char *const text, void *)
{
    if (level <= IQNET_LOG_ERROR)
        flog::error("{0}", text);
    else if (level <= IQNET_LOG_WARNING)
        flog::warn("{0}", text);
    else
        flog::info("{0}", text);
}

void end()
{
    receiver().shut_down();
    iqnet_set_log(0, nullptr, nullptr);
    config.disableAutoSave();
    config.save();
}

}  // namespace

MOD_EXPORT void _INIT_()
{
    config.setPath(core::args["root"].s() + "/pluto_direct_source_config.json");
    config.load(json::object());
    if (!config.conf.is_object())
        config.conf = json::object();
    config.enableAutoSave();
    iqnet_set_log(IQNET_LOG_INFO, log_line, nullptr);
#ifndef _WIN32
    // The server mode of SDR++ exits without calling _END_. This runs before all other static
    // objects are destroyed. On Windows all threads are dead by then.
    static const struct AtExit
    {
        ~AtExit()
        {
            end();
        }
    } at_exit;
#endif
}

MOD_EXPORT ModuleManager::Instance *_CREATE_INSTANCE_(std::string)
{
    return new PlutoDirectSource;
}

MOD_EXPORT void _DELETE_INSTANCE_(ModuleManager::Instance *instance)
{
    delete instance;
}

// SDR++ calls it on exit, without stopping the source or deleting the instance
MOD_EXPORT void _END_()
{
    end();
}
