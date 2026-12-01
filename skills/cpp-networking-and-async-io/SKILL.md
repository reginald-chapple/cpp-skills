---
name: cpp-networking-and-async-io
description: >-
  Guides asynchronous networking, HTTP/1.1 & WebSocket servers, TLS clients, and
  low-latency POSIX event loops in C++20/23: Boost.Asio / standalone Asio C++20
  coroutines (asio::awaitable, co_spawn, as_tuple(use_awaitable)), coroutine frame
  value-parameter lifetimes, lock-free per-session strands, serialized async_write
  channels, scatter-gather buffers, structured timeouts (asio::cancel_after,
  experimental::parallel_group), Boost.Beast RFC 9110/9112/9931/6455 hardening,
  TLS SNI + ssl::host_name_verification, and RAII UniqueFd kqueue/epoll loops.
  Use when writing C++ TCP/UDP services, HTTP/WebSocket servers, or async I/O daemons.
---

# C++20/23 Async Networking, `Boost.Asio` Coroutines, `Beast` & Low-Latency I/O

Modern C++20/23 network systems architecture synthesized from **Boost.Asio / Standalone Asio (Boost 1.92)**, **Boost.Beast**, **RFC 9110 / 9112 / 9931 (HTTP/1.1 & Upgrade Security)**, **RFC 6455 (WebSockets)**, **RFC 6125 (TLS Identity)**, and **POSIX `kqueue`/`epoll`** idioms.

> **Scope Distinction:** Use **`cpp-networking-and-async-io`** for socket I/O, `Asio` coroutines/strands/timeouts, `Boost.Beast` HTTP/WebSockets, TLS handshakes, and `kqueue`/`epoll` servers. See **`cpp-concurrency-atomics-and-coroutines`** for general C++20 coroutine promises/atomics, **`cpp-secure-coding-and-hardening`** for application-wide security hardening, and **`cpp-raii-move-semantics-and-smart-pointers`** for general ownership patterns.

## Core Async Networking & Protocol Rules

### 1. `Asio` C++20 Coroutines (`asio::awaitable<T>`) & Coroutine Lifetimes
- **Replace `enable_shared_from_this` callback pyramids with `co_spawn`:** Spawn linear, stackless C++20 coroutines (`asio::co_spawn(ex, listener(std::move(acc)), asio::detached)`) and use **`asio::as_tuple(asio::use_awaitable)`** (`auto [ec, n] = co_await ...`) on hot network paths so routine `eof` / `connection_reset` disconnects return error codes without throwing exceptions!
- **Pass coroutine entry arguments BY VALUE:** In `co_spawn(ex, send_msg(sv), detached)`, the coroutine suspends before running; if `sv` is a `std::string_view`, `std::span`, or reference to a caller temporary, it **dangles immediately**! Take owning parameters by value (`tcp::socket sock`, `std::string msg`) so they live safely inside the heap-allocated coroutine frame.
- **Never capture `[this]` or `[&]` in coroutine lambdas passed to `co_spawn`!** In `co_spawn(ex, [&]() -> awaitable<void> { ... }, detached)`, the lambda object itself is destroyed as soon as `co_spawn` initiates, leaving captured references dangling on first `co_await`! Use plain coroutine functions taking values.

### 2. Concurrency Without Locks (`strand`), Write Queues & Scatter-Gather Buffers
- **Never hold a `std::mutex` across `co_await`:** Suspending while holding a mutex deadlocks worker threads or violates thread-affinity on resume. Bind per-session sockets and timers to **`asio::make_strand(io_ctx)`** so handlers execute sequentially without locks across a multi-threaded `io_context` pool.
- **Never overlap two concurrent `async_write` calls on one TCP socket:** `asio::async_write` is a *composed* operation of multiple `async_write_some` calls; two simultaneous `async_write`s interleave chunks on the wire! Funnel outbound frames through a per-session `concurrent_channel` or `std::deque` drained by a single write-pump coroutine.
- **Scatter-gather buffer lifetime rule:** `asio::buffer(span)` and `std::array<asio::const_buffer, 2>` are **non-owning `(ptr, len)` views**—the underlying `std::vector`/`std::string` must remain alive and unmodified until `co_await asio::async_write` returns!

### 3. Structured Timeouts, Cancellation & Graceful Drain (`cancel_after` & `parallel_group`)
- **Bound every network read/write/handshake with a deadline:** Wrap completion tokens in **`asio::cancel_after(5s, asio::as_tuple(asio::use_awaitable))`**—note that `cancel_after` spawns a parallel `async_wait`, so the I/O object **must** belong to an explicit `strand` (or single-threaded `io_context{1}`)!
- **Race heterogeneous operations cleanly:** Combine socket I/O with application stop signals or heartbeat timers via `asio::experimental::make_parallel_group(...).async_wait(wait_for_one(), use_awaitable)` using `asio::deferred` child ops.
- **Graceful `SIGTERM`/`SIGINT` drain:** Stop the `tcp::acceptor` via `asio::signal_set`, signal active sessions to finish in-flight responses under a hard drain deadline (e.g., `5s`), and perform `shutdown(tcp::socket::shutdown_send)` before closing.

### 4. `Boost.Beast` HTTP/WebSocket Hardening, TLS SNI & RAII POSIX I/O
- **Enforce `Beast` parser & WebSocket caps before reading:** Set `beast::tcp_stream::expires_after(10s)`, `request_parser::header_limit(8192)`, `request_parser::body_limit(1048576)` (stops Slowloris/OOM DoS), and `ws.read_message_max(65536)` on WebSockets.
- **Anti-smuggling & RFC 9931 upgrade hygiene:** Reject HTTP/1.1 requests with duplicate/missing `Host` or simultaneous `Transfer-Encoding` + `Content-Length` (RFC 9112 §6.3); honor `Upgrade` only on body-free `GET` and **always close the TCP socket** after rejecting `CONNECT` (RFC 9931 §8).
- **Mandatory TLS client checks:** Always set **SNI** (`SSL_set_tlsext_host_name`), `ssl::verify_peer`, and **`ssl::host_name_verification(host)`**—`verify_peer` alone trusts *any* valid CA-signed certificate for `evil.com`!
- **Zero-dependency POSIX loops:** Wrap descriptors in a move-only `UniqueFd` (never retry `::close()` on `EINTR`!), set `O_NONBLOCK | FD_CLOEXEC`, and arm `EPOLLOUT` / `EVFILT_WRITE` **only** while unsent bytes remain.

## Build & Verification Commands

```sh
# macOS (Homebrew Boost 1.92 + OpenSSL) with ASan & UBSan
clang++ -std=c++23 -O2 -Wall -Wextra -Wpedantic -fsanitize=address,undefined -g \
  -I/opt/homebrew/include -I/opt/homebrew/opt/openssl/include net_server.cpp \
  -L/opt/homebrew/lib -L/opt/homebrew/opt/openssl/lib -lssl -lcrypto -pthread -o net_server

# Linux standalone Asio / Boost.Beast with ThreadSanitizer for strand race checking
# clang++ -std=c++23 -O2 -Wall -Wextra -fsanitize=thread -g net_server.cpp \
#   -lssl -lcrypto -pthread -o net_server
```

## References
- [`Asio` C++20 Coroutines, `strand` Concurrency, Write Channels & Cancellation](./references/asio-coroutines-strands-and-lifetimes.md) — Coroutine lifetime traps, per-session `strand` + `concurrent_channel` write pump, scatter-gather framing, `cancel_after`, and `parallel_group`.
- [`Boost.Beast` HTTP/1.1 & WebSocket Hardening, TLS Verification & POSIX `UniqueFd`](./references/beast-http-websocket-and-posix-io.md) — Slowloris/smuggling-hardened `Beast` server, RFC 6455/9931 upgrades, TLS SNI + hostname checks, and non-blocking `kqueue`/`epoll` loops.
