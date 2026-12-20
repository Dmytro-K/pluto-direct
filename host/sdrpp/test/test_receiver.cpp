// SPDX-License-Identifier: BSD-2-Clause
// Tests of Receiver without SDR++, for the sanitizers too. Runs under fake_board_server, see
// CMakeLists.txt.
#include "receiver.hpp"

#include <iqnet.h>
#include <volk/volk.h>

#include <arpa/inet.h>
#include <sys/socket.h>
#include <unistd.h>

#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <functional>
#include <memory>
#include <string>
#include <thread>

// SDR++ has these from VOLK
void *volk_malloc(const size_t size, const size_t alignment)
{
    return aligned_alloc(alignment, (size + alignment - 1) / alignment * alignment);
}
void volk_free(void *const memory)
{
    free(memory);
}
size_t volk_get_alignment(void)
{
    return 64;
}

using namespace pluto_direct;
using Clock = std::chrono::steady_clock;

static int failures = 0;

#define CHECK(condition)                                                                          \
    do                                                                                            \
    {                                                                                             \
        if (!(condition))                                                                         \
        {                                                                                         \
            printf("%s:%d: failed: %s\n", __FILE__, __LINE__, #condition);                        \
            failures++;                                                                           \
        }                                                                                         \
    } while (0)

static double seconds(const std::function<void()> &f)
{
    const auto begin = Clock::now();
    f();
    return std::chrono::duration<double>(Clock::now() - begin).count();
}

static bool status_has(const Receiver &receiver, const char *const text, const double timeout)
{
    const auto end = Clock::now() + std::chrono::duration<double>(timeout);
    while (Clock::now() < end)
    {
        if (receiver.status().find(text) != std::string::npos)
            return true;
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
    printf("status is '%s'\n", receiver.status().c_str());
    return false;
}

// The DSP of SDR++: takes every block and checks that the samples are in order
class Reader
{
public:
    explicit Reader(SampleStream &stream_) : stream(stream_), thread(&Reader::run, this)
    {
    }
    ~Reader()
    {
        stream.stopReader();
        thread.join();
        stream.clearReadStop();
    }
    std::atomic<uint64_t> samples{0};
    std::atomic<uint64_t> jumps{0};

private:
    void run()
    {
        float last = NAN;
        while (true)
        {
            const int n = stream.read();
            if (n < 0)
                return;
            for (int i = 0; i < n; i++)
            {
                const float next = stream.readBuf[i].re;  // sawtooth of the fake board
                if (std::fabs(next - last) != 1.0F / 2048.0F && next != -1.0F)
                    jumps++;
                last = next;
            }
            samples += uint64_t(n);
            stream.flush();
        }
    }
    SampleStream &stream;
    std::thread thread;
};

// Takes the connection and never answers
class SilentBoard
{
public:
    SilentBoard() : fd(socket(AF_INET, SOCK_STREAM, 0))
    {
        sockaddr_in address = {};
        address.sin_family = AF_INET;
        address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        socklen_t length = sizeof(address);
        CHECK(bind(fd, reinterpret_cast<sockaddr *>(&address), length) == 0);
        CHECK(listen(fd, 8) == 0);
        CHECK(getsockname(fd, reinterpret_cast<sockaddr *>(&address), &length) == 0);
        port = ntohs(address.sin_port);
    }
    ~SilentBoard()
    {
        close(fd);
    }
    uint32_t port = 0;

private:
    int fd;
};

static StreamSettings settings(const uint32_t port)
{
    StreamSettings s;
    s.host = "127.0.0.1";
    s.ctrl_port = port;
    s.rx_port = 20000 + uint32_t(getpid()) % 10000;  // outside of the range the system gives out
    s.rate = 8e6;
    s.wire = IQNET_WIRE_AUTO;
    return s;
}

static RadioSettings radio(const double frequency)
{
    RadioSettings r;
    r.frequency = frequency;
    r.bandwidth = 0.0;
    r.agc = IQNET_AGC_OFF;
    r.gain = 30.0;
    return r;
}

static void test_receive(const uint32_t port)
{
    SampleStream stream;
    Receiver receiver;
    receiver.tune(radio(100e6));
    for (int round = 0; round < 3; round++)
    {
        Reader reader(stream);
        receiver.start(settings(port), stream);
        std::atomic<bool> done{false};
        std::thread tuner([&] {
            for (int n = 0; !done; n++)
                receiver.tune(radio(100e6 + n));
        });
        CHECK(status_has(receiver, "Receiving CS16, lost samples: 0", 10));
        std::this_thread::sleep_for(std::chrono::milliseconds(500));
        done = true;
        tuner.join();
        CHECK(seconds([&] { receiver.stop(); }) < 0.5);
        CHECK(receiver.status().empty());
        const uint64_t samples = reader.samples;
        CHECK(samples > 1000000);
        CHECK(reader.jumps <= 1);  // the first one
        std::this_thread::sleep_for(std::chrono::milliseconds(50));
        CHECK(reader.samples - samples <= 40000);  // one block may have been waiting
    }
    receiver.shut_down();
    receiver.start(settings(port), stream);
    CHECK(receiver.status().empty());
}

static void test_stuck_reader(const uint32_t port)
{
    SampleStream stream;  // nobody reads it
    Receiver receiver;
    receiver.start(settings(port), stream);
    CHECK(status_has(receiver, "Receiving", 10));
    std::this_thread::sleep_for(std::chrono::milliseconds(200));
    CHECK(seconds([&] { receiver.stop(); }) < 0.5);
    receiver.shut_down();
}

static void test_no_answer(const uint32_t port)
{
    const SilentBoard silent;
    Receiver receiver;
    {
        // may be destroyed as soon as stop() has returned, although the board is still asked
        const std::unique_ptr<SampleStream> stream(new SampleStream);
        CHECK(seconds([&] { receiver.start(settings(silent.port), *stream); }) < 0.1);
        std::this_thread::sleep_for(std::chrono::milliseconds(200));
        CHECK(status_has(receiver, "Connecting", 1));
        CHECK(seconds([&] { receiver.tune(radio(1e9)); }) < 0.1);
        CHECK(seconds([&] { receiver.stop(); }) < 0.1);
    }
    SampleStream stream;
    CHECK(seconds([&] { receiver.start(settings(port), stream); }) < 0.1);
    CHECK(status_has(receiver, "Receiving", 10));
    CHECK(seconds([&] { receiver.stop(); }) < 0.5);

    receiver.start(settings(silent.port), stream);
    CHECK(status_has(receiver, "127.0.0.1", 1));
    const auto connecting = [&] { return receiver.status().compare(0, 10, "Connecting") == 0; };
    CHECK(seconds([&] {
              while (connecting())
                  std::this_thread::sleep_for(std::chrono::milliseconds(10));
          }) < 8);
    CHECK(!receiver.status().empty());
    receiver.stop();

    receiver.start(settings(silent.port), stream);
    std::this_thread::sleep_for(std::chrono::milliseconds(100));
    CHECK(seconds([&] { receiver.shut_down(); }) < 8);
}

int main()
{
    const char *const port = getenv("IQNET_TEST_PORT");
    if (port == nullptr)
    {
        printf("run it with fake_board_server\n");
        return 77;
    }
    test_receive(uint32_t(atoi(port)));
    test_stuck_reader(uint32_t(atoi(port)));
    test_no_answer(uint32_t(atoi(port)));
    printf("%d failures\n", failures);
    return failures == 0 ? EXIT_SUCCESS : EXIT_FAILURE;
}
