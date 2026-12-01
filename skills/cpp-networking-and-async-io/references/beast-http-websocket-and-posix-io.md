# `Boost.Beast` HTTP/1.1 & WebSocket Hardening, TLS Verification & POSIX `UniqueFd`

## 1. HTTP/1.1, WebSocket & TLS Hardening Checklist (RFC 9110 / 9112 / 9931 / 6455)

| Threat / Vulnerability | Protocol Rule | Concrete `Boost.Beast` / `Asio` Defense |
| :--- | :--- | :--- |
| **Slowloris header/body drip DoS** | Bounded read time | `beast::tcp_stream::expires_after(10s)` reset per request |
| **OOM header / giant-body DoS** | RFC 9110 `413` / `431` | `parser.header_limit(8192)` + `parser.body_limit(1024 * 1024)` *before* `async_read` |
| **HTTP Request Smuggling (`CL.TE`)** | RFC 9112 §6.3 & §3.2 | Beast parser rejects `TE` + `CL`; explicitly verify `req.count(http::field::host) == 1` on HTTP/1.1 |
| **Optimistic `CONNECT` / `Upgrade` smuggling** | RFC 9931 §7.1 & §8 | Honor `Upgrade` **only** on body-free `GET`; **always close TCP socket** after rejecting `CONNECT`! |
| **WebSocket multi-GB frame OOM** | RFC 6455 §10.4 | `ws.read_message_max(64 * 1024)` + `websocket::stream_base::timeout::suggested(role_type::server)` |
| **TLS MITM / CDN virtual-host failure** | RFC 6066 SNI & RFC 6125 | `SSL_set_tlsext_host_name` + `ssl::verify_peer` + **`ssl::host_name_verification(host)`** |

---

## 2. Hardened `Boost.Beast` HTTP/1.1 + WebSocket Coroutine Session

```cpp
#include <boost/asio.hpp>
#include <boost/asio/ssl.hpp>
#include <boost/beast/core.hpp>
#include <boost/beast/http.hpp>
#include <boost/beast/websocket.hpp>

#include <chrono>
#include <iterator>
#include <string>
#include <utility>

namespace asio      = boost::asio;
namespace beast     = boost::beast;
namespace http      = beast::http;
namespace websocket = beast::websocket;
using tcp           = asio::ip::tcp;
using namespace std::chrono_literals;

asio::awaitable<void> hardened_http_session(tcp::socket raw_sock) {
    beast::tcp_stream stream{std::move(raw_sock)};
    beast::flat_buffer buffer{16384}; // Cap raw read buffer at 16 KiB!

    for (;;) {
        stream.expires_after(10s); // Slowloris defense: must finish request within 10s

        // Construct a fresh parser per keep-alive request with strict header/body limits!
        http::request_parser<http::string_body> parser;
        parser.header_limit(8192);      // 8 KiB max HTTP headers
        parser.body_limit(1024 * 1024); // 1 MiB max HTTP body

        auto [ec, n] = co_await http::async_read(
            stream, buffer, parser, asio::as_tuple(asio::use_awaitable));
        (void)n;
        if (ec) break; // Includes http::error::end_of_stream, body_limit, beast::error::timeout

        auto req = parser.release();

        // RFC 9112 §3.2: HTTP/1.1 requests MUST contain exactly one Host header field
        const auto [h_first, h_last] = req.equal_range(http::field::host);
        if (req.version() == 11 && std::distance(h_first, h_last) != 1) {
            break; // Protocol violation -> drop TCP connection immediately
        }

        // RFC 9931 §8: Failed HTTP/1.1 CONNECT MUST close the socket (never read a 2nd request!)
        if (req.method() == http::verb::connect) {
            http::response<http::empty_body> bad{http::status::method_not_allowed, req.version()};
            bad.keep_alive(false);
            co_await http::async_write(stream, bad, asio::as_tuple(asio::use_awaitable));
            break;
        }

        // RFC 6455 & RFC 9931 §7.1: Safe WebSocket Upgrade (strictly content-free GET!)
        if (websocket::is_upgrade(req)) {
            if (req.method() != http::verb::get || !req.body().empty() ||
                req[http::field::content_length] != "") {
                break; // Smuggling attempt on Upgrade -> close immediately!
            }
            // Validate `req[http::field::origin]` here for browser endpoints to block CSWSH!
            stream.expires_never(); // Disable tcp_stream timer before websocket::stream takes over
            websocket::stream<beast::tcp_stream> ws{std::move(stream)};
            ws.set_option(websocket::stream_base::timeout::suggested(beast::role_type::server));
            ws.read_message_max(64 * 1024); // Hard 64 KiB message cap

            auto [acc_ec] = co_await ws.async_accept(req, asio::as_tuple(asio::use_awaitable));
            if (acc_ec) co_return;

            beast::flat_buffer ws_buf;
            for (;;) {
                ws_buf.clear();
                auto [rec, bytes] = co_await ws.async_read(ws_buf, asio::as_tuple(asio::use_awaitable));
                (void)bytes;
                if (rec) break;
                ws.text(ws.got_text());
                auto [wec, wbytes] = co_await ws.async_write(ws_buf.data(), asio::as_tuple(asio::use_awaitable));
                (void)wbytes;
                if (wec) break;
            }
            co_return;
        }

        http::response<http::string_body> res{http::status::ok, req.version()};
        res.set(http::field::content_type, "application/json");
        res.keep_alive(req.keep_alive());
        res.body() = R"({"status":"ok"})";
        res.prepare_payload();

        auto [wec, wn] = co_await http::async_write(stream, res, asio::as_tuple(asio::use_awaitable));
        (void)wn;
        if (wec || !res.keep_alive()) break;
    }
    beast::error_code shut_ec;
    stream.socket().shutdown(tcp::socket::shutdown_send, shut_ec);
}
```

---

## 3. Outbound TLS Client Security (SNI + RFC 6125 Hostname Verification)

Calling `tls_sock.set_verify_mode(asio::ssl::verify_peer)` **without** a hostname callback only checks that *some* public CA signed the peer's certificate—an attacker presenting a valid Let's Encrypt certificate for `attacker.example` passes `verify_peer`! Always configure **both** SNI and `ssl::host_name_verification`:

```cpp
[[nodiscard]] inline bool configure_tls_client(
    asio::ssl::context& ctx,
    asio::ssl::stream<tcp::socket>& tls_sock,
    const std::string& host) {
    ctx.set_default_verify_paths(); // Load OS / OpenSSL root CA bundle
    // 1. Send TLS Server Name Indication (SNI) extension during ClientHello
    if (!SSL_set_tlsext_host_name(tls_sock.native_handle(), host.c_str())) {
        return false;
    }
    // 2. Verify certificate chain AND match SAN / CN against `host` (RFC 6125)
    tls_sock.set_verify_mode(asio::ssl::verify_peer);
    tls_sock.set_verify_callback(asio::ssl::host_name_verification(host));
    return true;
}
```

---

## 4. Zero-Dependency Low-Latency POSIX I/O (`UniqueFd` & `kqueue` / `epoll`)

When building minimal systems daemons without Boost:
1. **Never retry `::close(fd)` on `EINTR`:** POSIX.1-2024 and Linux/XNU deallocate the file descriptor table entry *before* returning `EINTR`; retrying `close(fd)` in a multi-threaded process closes a newly opened socket belonging to another thread!
2. **Set `O_NONBLOCK` and `FD_CLOEXEC` immediately** (`accept4(..., SOCK_NONBLOCK | SOCK_CLOEXEC)` on Linux, `fcntl` on macOS/BSD).
3. **Arm write readiness (`EPOLLOUT` / `EVFILT_WRITE`) ONLY while unsent bytes remain:** Leaving write notifications enabled on an idle socket triggers a 100% CPU busy-spin because kernel send space is almost always available!

```cpp
#include <cerrno>
#include <fcntl.h>
#include <unistd.h>
#include <utility>

class UniqueFd {
    int fd_{-1};
public:
    UniqueFd() noexcept = default;
    explicit UniqueFd(int fd) noexcept : fd_(fd) {}
    UniqueFd(const UniqueFd&) = delete;
    UniqueFd& operator=(const UniqueFd&) = delete;
    UniqueFd(UniqueFd&& other) noexcept : fd_(std::exchange(other.fd_, -1)) {}
    UniqueFd& operator=(UniqueFd&& other) noexcept {
        if (this != &other) reset(std::exchange(other.fd_, -1));
        return *this;
    }
    ~UniqueFd() noexcept { reset(); }

    void reset(int new_fd = -1) noexcept {
        if (fd_ >= 0) (void)::close(fd_); // Single call: NEVER loop on EINTR!
        fd_ = new_fd;
    }
    [[nodiscard]] int get() const noexcept { return fd_; }
    [[nodiscard]] explicit operator bool() const noexcept { return fd_ >= 0; }
};

[[nodiscard]] inline bool set_nonblocking_cloexec(int fd) noexcept {
    const int flags = ::fcntl(fd, F_GETFL, 0);
    if (flags < 0 || ::fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) return false;
    const int fd_flags = ::fcntl(fd, F_GETFD, 0);
    return fd_flags >= 0 && ::fcntl(fd, F_SETFD, fd_flags | FD_CLOEXEC) == 0;
}
```
