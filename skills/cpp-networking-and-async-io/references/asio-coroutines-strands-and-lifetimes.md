# `Asio` C++20 Coroutines, `strand` Concurrency, Write Channels & Cancellation

## 1. The 5 Classic `Asio` C++20 Coroutine Lifetime & Concurrency Bugs

| Anti-Pattern | What Breaks at Runtime | Modern C++20/23 Fix |
| :--- | :--- | :--- |
| `co_spawn(ex, send(std::string_view{tmp}), detached)` | `tmp` dies before coroutine starts; `string_view` reads freed stack/heap! | Take coroutine arguments **by value** (`std::string msg`, `tcp::socket sock`) |
| `co_spawn(ex, [this]() -> awaitable<void> { ... }, detached)` | Lambda object itself is destroyed when `co_spawn` returns; captures dangle at first `co_await`! | Call a free/static coroutine function taking `std::shared_ptr<Session>` or values **by value** |
| Two coroutines calling `asio::async_write(sock, ...)` concurrently | Composed `async_write_some` chunks interleave on the TCP stream, corrupting framing! | Serialize all writes through a per-session `concurrent_channel` or `std::deque` write pump |
| `std::lock_guard lk(mtx); co_await sock.async_read_some(...);` | Worker thread suspends holding OS mutex -> thread-pool deadlock or UB unlock on another thread! | Bind session objects to **`asio::make_strand(io_ctx)`** (lock-free sequential execution) |
| Using `asio::cancel_after(5s, ...)` on a raw multi-threaded `io_context` socket | Parallel internal timer races socket cancellation without synchronization (UB per `cancel_after.hpp`)! | Construct socket on **`asio::make_strand(io_ctx)`** (or run `io_context{1}` single-threaded) |

---

## 2. Production `Asio` Listener, Per-Session `strand` & Serialized Scatter-Gather Write Pump

Using `asio::as_tuple(asio::use_awaitable)` avoids throwing `boost::system::system_error` on normal client disconnects (`asio::error::eof`, `connection_reset`) while `awaitable_operators::operator&&` ties reader and writer lifecycles together cleanly:

```cpp
#include <boost/asio.hpp>
#include <boost/asio/cancel_after.hpp>
#include <boost/asio/experimental/awaitable_operators.hpp>
#include <boost/asio/experimental/concurrent_channel.hpp>

#include <arpa/inet.h>
#include <array>
#include <chrono>
#include <cstddef>
#include <cstdint>
#include <utility>
#include <vector>

namespace asio = boost::asio;
using tcp = asio::ip::tcp;
using namespace std::chrono_literals;

using SessionStrand = asio::strand<asio::any_io_executor>;
using WriteChannel  = asio::experimental::concurrent_channel<
    SessionStrand, void(boost::system::error_code, std::vector<std::byte>)>;

// Single writer coroutine per socket: guarantees `async_write` calls NEVER overlap!
asio::awaitable<void> session_write_pump(tcp::socket& sock, WriteChannel& outbox) {
    for (;;) {
        auto [ec, payload] = co_await outbox.async_receive(asio::as_tuple(asio::use_awaitable));
        if (ec) {
            break; // Channel closed by reader or session shutdown
        }
        // Zero-copy scatter-gather: 4-byte network-order length header + payload body.
        // BOTH `len_be` (coroutine frame local) and `payload` stay alive across `co_await`!
        const std::uint32_t len_be = htonl(static_cast<std::uint32_t>(payload.size()));
        const std::array<asio::const_buffer, 2> frame{
            asio::buffer(&len_be, sizeof(len_be)),
            asio::buffer(payload.data(), payload.size()),
        };

        auto [wec, written] = co_await asio::async_write(
            sock, frame, asio::cancel_after(5s, asio::as_tuple(asio::use_awaitable)));
        (void)written;
        if (wec) {
            boost::system::error_code ignored;
            sock.close(ignored);
            break;
        }
    }
}

// Entry takes `tcp::socket` BY VALUE so the coroutine frame owns the socket!
asio::awaitable<void> handle_session(tcp::socket sock) {
    sock.set_option(tcp::no_delay{true}); // Disable Nagle for low-latency RPC/messaging
    WriteChannel outbox{SessionStrand{sock.get_executor()}, 64}; // Bounded backpressure!
    std::array<std::byte, 4096> rx_buf{};

    auto reader = [&]() -> asio::awaitable<void> {
        for (;;) {
            auto [ec, n] = co_await sock.async_read_some(
                asio::buffer(rx_buf),
                asio::cancel_after(30s, asio::as_tuple(asio::use_awaitable)));
            if (ec || n == 0) {
                outbox.close();
                break;
            }
            std::vector<std::byte> reply(rx_buf.data(), rx_buf.data() + n);
            // Suspends reader if 64 outbound frames are queued -> automatic TCP backpressure!
            auto [send_ec] = co_await outbox.async_send(
                boost::system::error_code{}, std::move(reply),
                asio::as_tuple(asio::use_awaitable));
            if (send_ec) break;
        }
    };

    using namespace asio::experimental::awaitable_operators;
    co_await (reader() && session_write_pump(sock, outbox));
}

asio::awaitable<void> tcp_listener(asio::io_context& io_ctx, std::uint16_t port) {
    tcp::acceptor acceptor{io_ctx, {tcp::v4(), port}};
    for (;;) {
        // Bind each accepted socket to its own explicit strand from birth!
        tcp::socket client{asio::make_strand(io_ctx)};
        auto [ec] = co_await acceptor.async_accept(client, asio::as_tuple(asio::use_awaitable));
        if (ec) {
            if (ec == asio::error::operation_aborted) break;
            continue; // Transient accept error (EMFILE/ECONNABORTED): keep listening
        }
        asio::co_spawn(client.get_executor(), handle_session(std::move(client)), asio::detached);
    }
}
```

---

## 3. Racing Operations & Structured Cancellation (`make_parallel_group`)

When a single operation deadline fits `asio::cancel_after`, prefer `cancel_after` (reusing a `steady_timer` via `asio::cancel_after(timer, 5s, token)` on ultra-hot paths to avoid creating a timer per read). When racing two heterogeneous operations—such as a socket read against an application stop signal or heartbeat timer—use **`asio::experimental::make_parallel_group`** with `asio::deferred`:

```cpp
#include <boost/asio.hpp>
#include <boost/asio/experimental/parallel_group.hpp>
#include <chrono>

namespace asio = boost::asio;

// Races a socket read against a steady_timer; cancels the loser automatically!
asio::awaitable<std::size_t> read_with_explicit_race(
    asio::ip::tcp::socket& strand_sock,
    asio::mutable_buffer buf,
    std::chrono::milliseconds timeout) {
    asio::steady_timer deadline{strand_sock.get_executor(), timeout};

    auto [completion_order, read_ec, bytes_read, timer_ec] =
        co_await asio::experimental::make_parallel_group(
            strand_sock.async_read_some(buf, asio::deferred), // Op 0
            deadline.async_wait(asio::deferred)               // Op 1
        ).async_wait(
            asio::experimental::wait_for_one(),
            asio::use_awaitable
        );
    (void)timer_ec;

    if (completion_order[0] == 1 || read_ec) {
        co_return 0; // Timed out (Op 1 finished first) or socket closed/errored
    }
    co_return bytes_read;
}
```

### Graceful Server Shutdown Checklist
1. Register `asio::signal_set signals(io_ctx, SIGINT, SIGTERM);` to close the `tcp::acceptor` and broadcast cancellation via a `cancellation_signal` or closing active `beast::tcp_stream` / `tcp::socket` handles on their respective strands.
2. Drain in-flight responses bounded by a hard shutdown timer (e.g., `5s`) before stopping `io_ctx`, preventing truncated HTTP/RPC responses during rolling deployments.
